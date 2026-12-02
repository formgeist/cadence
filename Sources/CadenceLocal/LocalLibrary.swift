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
        /// Every folder's scan added together; failures from all of them.
        public var summary: LibraryScanner.Summary
        /// Music files left out because the phone cannot play them.
        public var unplayable: Int
        /// iCloud files not on the phone yet. Their download has been
        /// started; the next scan reads them.
        public var waitingForDownload: Int
        /// Linked folders that could not be reached, and so were not scanned.
        /// Their tracks stay.
        public var unavailableFolders: Int
    }

    public enum LinkError: Error, Equatable {
        /// The folder is, contains or sits inside one the library already
        /// reads.
        case overlaps(URL)
        /// The folder could not be read or remembered.
        case unreadable
    }

    public let musicFolder: URL
    public let store: SQLiteLibraryStore
    public let artwork: DiskArtworkStore
    public let client: RemoteLibraryClient
    public let tracks: LibraryTrackSource
    private let scanner: LibraryScanner
    private let linked: LinkedFolders

    /// Opens the library, creating it on first use. Re-points tracks if the
    /// music folder or a linked folder has moved since it was last opened,
    /// and opens access to every linked folder that can be reached.
    ///
    /// - Parameters:
    ///   - musicFolder: The app's own folder, always scanned.
    ///   - dataFolder: Where the store, covers and linked folders are kept.
    ///     Not inside `musicFolder`.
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
        linked = LinkedFolders(file: dataFolder.appendingPathComponent("linked-folders.json"))

        try await Self.followMove(of: self.musicFolder, store: store,
                                  marker: dataFolder.appendingPathComponent("music-folder"))
        for move in await linked.load() {
            try await Self.relocate(from: move.from.path, to: move.to, store: store)
        }
        await linked.persist()
    }

    // MARK: - Linked folders

    public func linkedFolders() async -> [LinkedFolder] {
        await linked.folders
    }

    /// Adds a folder from the folder picker to the library. Scan afterwards
    /// to read it.
    @discardableResult
    public func link(_ folder: URL) async throws -> LinkedFolder {
        do {
            return try await linked.link(folder, others: [musicFolder])
        } catch LinkedFolders.LinkError.overlaps(let root) {
            throw LinkError.overlaps(root)
        } catch {
            throw LinkError.unreadable
        }
    }

    /// Takes a linked folder out of the library, with every track in it.
    /// The files are not touched.
    public func unlink(_ id: LinkedFolder.ID) async throws {
        guard let folder = await linked.unlink(id) else { return }
        let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        let gone = try await store.allTracks().map(\.url).filter { $0.path.hasPrefix(prefix) }
        try await store.remove(urls: gone)
    }

    // MARK: - Scanning

    /// Reads the music folder and every linked folder that can be reached.
    /// Unchanged files are skipped by their size and date, so a scan of a
    /// library that has not changed is cheap: the app runs one at launch and
    /// on each return to the foreground. Files that have gone are removed,
    /// and files that moved within a folder keep their ids. A file iCloud has
    /// swapped for a placeholder is kept, and its download started.
    public func scan(force: Bool = false,
                     onProgress: (@Sendable (LibraryScanner.Progress) -> Void)? = nil)
    async throws -> ScanResult {
        let folders = await linked.folders
        let roots = [musicFolder] + folders.filter(\.isAvailable).map(\.url)
        var result = ScanResult(
            summary: LibraryScanner.Summary(imported: 0, skipped: 0, failed: 0, removed: 0,
                                            moved: 0, failures: []),
            unplayable: 0, waitingForDownload: 0,
            unavailableFolders: folders.filter { !$0.isAvailable }.count)
        for root in roots {
            let placeholders = Self.placeholders(in: root)
            result.waitingForDownload += placeholders.count
            let summary = try await scanner.scan(
                folder: root, force: force,
                keepingMissing: placeholders,
                onProgress: onProgress)
            result.summary.imported += summary.imported
            result.summary.skipped += summary.skipped
            result.summary.failed += summary.failed
            result.summary.removed += summary.removed
            result.summary.moved += summary.moved
            result.summary.failures += summary.failures
            result.unplayable += Self.countUnplayable(in: root)
        }
        return result
    }

    /// The files under `folder` that iCloud keeps only as a placeholder
    /// (`.Name.ext.icloud`), by the path the file will have once downloaded.
    /// The download of each is started on the way.
    static func placeholders(in folder: URL) -> Set<URL> {
        guard let files = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants])
        else { return [] }
        let playable = router.supportedExtensions
        var found: Set<URL> = []
        for case let url as URL in files {
            guard let real = realFile(forPlaceholder: url),
                  playable.contains(real.pathExtension.lowercased()) else { continue }
            try? FileManager.default.startDownloadingUbiquitousItem(at: real)
            // The real file isn't there, and symlinks are only resolved in
            // paths that exist: resolve its folder, then add the name.
            found.insert(LibraryScanner.normalize(real.deletingLastPathComponent())
                .appendingPathComponent(real.lastPathComponent))
        }
        return found
    }

    /// `…/.Song.mp3.icloud` is the placeholder for `…/Song.mp3`.
    static func realFile(forPlaceholder url: URL) -> URL? {
        let name = url.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > ".x.icloud".count - 1
        else { return nil }
        let real = String(name.dropFirst().dropLast(".icloud".count))
        guard !real.isEmpty else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent(real)
    }

    /// Where iCloud's placeholder for `file` would be.
    static func placeholder(for file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".icloud")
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
        try await relocate(from: previous, to: folder, store: store)
        try record()
    }

    /// Every track under `previous` re-pointed at the same place under
    /// `folder`, keeping its id.
    static func relocate(from previous: String, to folder: URL, store: SQLiteLibraryStore) async throws {
        let prefix = previous.hasSuffix("/") ? previous : previous + "/"
        let moves: [(from: URL, to: URL)] = try await store.allTracks().compactMap { track in
            let path = track.url.path
            guard path.hasPrefix(prefix) else { return nil }
            let rest = String(path.dropFirst(prefix.count))
            return (track.url, folder.appendingPathComponent(rest))
        }
        try await store.relocate(moves)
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
        let manager = FileManager.default
        let onPhone = manager.fileExists(atPath: file.path)
        if onPhone, !Self.isWaitingForDownload(file) { return file }
        // In iCloud but not on the phone: a placeholder in its place, or the
        // file under its own name with no contents yet.
        guard onPhone || manager.fileExists(atPath: LocalLibrary.placeholder(for: file).path) else {
            throw PlaybackError.fileMissing(file)
        }
        try await Self.download(file)
        guard manager.fileExists(atPath: file.path) else { throw PlaybackError.fileMissing(file) }
        return file
    }

    /// An iCloud file whose contents are not on the phone.
    static func isWaitingForDownload(_ file: URL) -> Bool {
        guard let values = try? file.resourceValues(
            forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true,
              let status = values.ubiquitousItemDownloadingStatus else { return false }
        return status != .current
    }

    /// Starts the download and waits for it. A coordinated read of an iCloud
    /// file returns once the file is on the phone; the explicit start is
    /// because, since iOS 18.4, a download has been seen not to begin
    /// without it.
    static func download(_ file: URL) async throws {
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var failure: NSError?
                NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &failure) { _ in }
                if failure != nil {
                    continuation.resume(throwing: PlaybackError.fileMissing(file))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    /// `tr-` and a lowercase UUID, as the server issues them.
    static func trackID(fromSongID songID: String) -> Track.ID? {
        guard songID.hasPrefix("tr-") else { return nil }
        let body = songID.dropFirst(3)
        guard body == body.lowercased() else { return nil }
        return UUID(uuidString: String(body))
    }
}
