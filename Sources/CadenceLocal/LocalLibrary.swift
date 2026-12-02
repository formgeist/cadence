import Foundation
import CadenceCore
import CadenceLibrary
import CadenceRemote

/// A library kept on this device: one folder of music, scanned into a store
/// of its own, and read through the same client a paired Mac is read with.
///
/// Everything the iOS app needs to show and play it hangs off this:
/// `client` for the screens, `tracks` for the player. The store and the
/// covers live in `dataFolder`, apart from the music, so the music folder
/// (the app's Documents, which the Files app shows) holds only what the
/// person put there.
///
/// **The container moves.** iOS can give the app a new container path
/// after an update or a restore, and the store holds absolute paths. Before
/// anything else reads the store, a music folder found at a new path has
/// every track under the old one re-pointed at the new one, keeping its id,
/// so playlists and likes survive. A scan after that would otherwise see a
/// whole library gone and a new one arrived.
public final class LocalLibrary: Sendable {

    /// Extensions read, by reader: FLAC by Cadence's own, the rest by
    /// AVFoundation. Exactly the formats the iOS player can play.
    public static let router: MetadataRouter = {
        var readers: [String: any MetadataReader] = [:]
        for ext in AVMetadataReader.supportedExtensions { readers[ext] = AVMetadataReader() }
        readers["flac"] = FLACMetadataReader()
        return MetadataRouter(readers)
    }()

    /// Music files this library does not read because the phone cannot play
    /// them. Counted, so the app can say why they are missing.
    public static let unplayableExtensions: Set<String> = [
        "ogg", "oga", "opus", "wv", "ape", "mpc", "tta", "dsf", "dff", "wma",
    ]

    /// What a scan found, beyond the scanner's own summary.
    public struct ScanResult: Sendable, Equatable {
        public var summary: LibraryScanner.Summary
        /// Music files left out because the phone cannot play them.
        public var unplayable: Int
    }

    public let musicFolder: URL
    public let store: SQLiteLibraryStore
    public let artwork: DiskArtworkStore
    public let client: RemoteLibraryClient
    public let tracks: LibraryTrackSource
    private let scanner: LibraryScanner

    /// Opens the library, creating it on first use, and re-points tracks if
    /// the music folder has moved since it was last opened.
    ///
    /// - Parameters:
    ///   - musicFolder: The folder scanned for music.
    ///   - dataFolder: Where the store and covers are kept. Not inside
    ///     `musicFolder`.
    ///   - name: What the library is called where a Mac's name would show.
    ///   - serverVersion: Reported in answers, as a Mac reports its release.
    ///   - cache: Keeps browse answers, as for a paired Mac.
    public init(musicFolder: URL, dataFolder: URL, name: String, serverVersion: String,
                cache: RemoteMetadataCache? = nil) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: musicFolder, withIntermediateDirectories: true)
        try manager.createDirectory(at: dataFolder, withIntermediateDirectories: true)
        self.musicFolder = LibraryScanner.normalize(musicFolder)

        store = try SQLiteLibraryStore(url: dataFolder.appendingPathComponent("library.sqlite"))
        artwork = try DiskArtworkStore(root: dataFolder.appendingPathComponent("artwork", isDirectory: true))
        scanner = LibraryScanner(store: store, artwork: artwork, router: Self.router)
        tracks = LibraryTrackSource(store: store)
        client = InProcessLibrary.client(
            library: store, artwork: artwork, name: name, serverVersion: serverVersion,
            cache: cache, temporaryDirectory: manager.temporaryDirectory)

        try await Self.followMove(of: self.musicFolder, store: store,
                                  marker: dataFolder.appendingPathComponent("music-folder"))
    }

    /// Reads the music folder into the store. Unchanged files are skipped by
    /// their size and date, so a scan of a library that has not changed is
    /// cheap: the app runs one at launch and on each return to the
    /// foreground. Files that have gone are removed, and files that moved
    /// within the folder keep their ids.
    public func scan(force: Bool = false,
                     onProgress: (@Sendable (LibraryScanner.Progress) -> Void)? = nil)
    async throws -> ScanResult {
        let summary = try await scanner.scan(folder: musicFolder, force: force, onProgress: onProgress)
        return ScanResult(summary: summary, unplayable: Self.countUnplayable(in: musicFolder))
    }

    // MARK: - Moves

    /// Re-points every track under the folder's previous path at its current
    /// one, then records the current path. The first open only records it.
    static func followMove(of folder: URL, store: SQLiteLibraryStore, marker: URL) async throws {
        let current = folder.path
        // Recorded only once the tracks point at it: a move that failed
        // halfway is tried again at the next open, not forgotten.
        let record = { try Data(current.utf8).write(to: marker, options: .atomic) }
        guard let data = try? Data(contentsOf: marker),
              let previous = String(data: data, encoding: .utf8),
              !previous.isEmpty, previous != current else { return try record() }

        let prefix = previous.hasSuffix("/") ? previous : previous + "/"
        let moves: [(from: URL, to: URL)] = try await store.allTracks().compactMap { track in
            let path = track.url.path
            guard path.hasPrefix(prefix) else { return nil }
            let rest = String(path.dropFirst(prefix.count))
            return (track.url, folder.appendingPathComponent(rest))
        }
        try await store.relocate(moves)
        try record()
    }

    // MARK: - Unplayable files

    static func countUnplayable(in folder: URL) -> Int {
        guard let files = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return 0 }
        var count = 0
        for case let url as URL in files
        where unplayableExtensions.contains(url.pathExtension.lowercased()) {
            count += 1
        }
        return count
    }
}

/// Plays the library's own files where they are: the player is handed the
/// file on disk, never a copy.
///
/// The screens hand the player songs from the client, whose locations are
/// `cadence-remote://song/tr-…`; the song id names a track in the store, and
/// the track names its file.
public struct LibraryTrackSource: TrackSource {
    private let store: SQLiteLibraryStore

    public init(store: SQLiteLibraryStore) {
        self.store = store
    }

    public func fileURL(for location: URL) async throws -> URL {
        let file: URL
        if location.isFileURL {
            file = location
        } else {
            guard let (songID, _) = RemoteTrackLocation.parse(location),
                  let id = Self.trackID(fromSongID: songID),
                  let track = try await store.track(withID: id)
            else { throw PlaybackError.engine("This track is no longer in the library.") }
            file = track.url
        }
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw PlaybackError.fileMissing(file)
        }
        return file
    }

    /// `tr-` and a lowercase UUID, as the server issues them.
    static func trackID(fromSongID songID: String) -> Track.ID? {
        guard songID.hasPrefix("tr-") else { return nil }
        let body = songID.dropFirst(3)
        guard body == body.lowercased() else { return nil }
        return UUID(uuidString: String(body))
    }
}
