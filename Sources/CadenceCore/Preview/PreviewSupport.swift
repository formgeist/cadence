import Foundation

// MARK: - In-memory settings

/// A `SettingsStore` that remembers nothing past the process. Previews,
/// design review, and most tests want playback state without a dependency on
/// the user's real defaults — see `UserDefaultsSettingsStore` in
/// `CadenceLibrary` for the one that actually persists.
@MainActor
public final class InMemorySettingsStore: SettingsStore {
    private var doubles: [SettingsKey: Double] = [:]
    private var bools: [SettingsKey: Bool] = [:]
    private var strings: [SettingsKey: String] = [:]

    public init() {}

    public func double(forKey key: SettingsKey) -> Double? { doubles[key] }
    public func set(_ value: Double?, forKey key: SettingsKey) { doubles[key] = value }
    public func bool(forKey key: SettingsKey) -> Bool? { bools[key] }
    public func set(_ value: Bool?, forKey key: SettingsKey) { bools[key] = value }
    public func string(forKey key: SettingsKey) -> String? { strings[key] }
    public func set(_ value: String?, forKey key: SettingsKey) { strings[key] = value }
}

// MARK: - In-memory keychain

/// A `KeychainStore` that keeps secrets in a dictionary — previews and tests,
/// same role `InMemorySettingsStore` plays. Never touches the real keychain.
public final class InMemoryKeychainStore: KeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String] = [:]

    public init(secrets: [String: String] = [:]) { self.secrets = secrets }

    public func string(forAccount account: String) -> String? {
        lock.withLock { secrets[account] }
    }

    public func set(_ value: String?, forAccount account: String) {
        lock.withLock { secrets[account] = value }
    }
}

// MARK: - Mock scrobbler

/// Records what the controller asked it to do, and can be told to fail. Drives
/// `ScrobbleControllerTests` without a network. An `actor` so the recorded
/// calls are safe to read from a test while the controller writes them.
public actor MockScrobbler: Scrobbler {
    public nonisolated let serviceName: String
    public nonisolated var isConfigured: Bool { configuredBox.value }

    /// `nonisolated` needs a synchronous store; a tiny locked box gives one.
    private nonisolated let configuredBox: LockedBox<Bool>

    public private(set) var nowPlaying: [ScrobblePlay] = []
    public private(set) var submitted: [ScrobblePlay] = []
    public private(set) var submitCallCount = 0

    /// Set to throw from the next `submit` / `updateNowPlaying`. Cleared after
    /// it fires once unless `stickyFailure` is true.
    public var nextError: ScrobbleError?
    public var stickyFailure = false

    /// The session the fake auth flow hands back once approved. `nil` means
    /// every `completeAuthorization` reports the token as still unapproved.
    public var pendingApproval: ScrobbleSession?

    public init(serviceName: String = "Mock", configured: Bool = true) {
        self.serviceName = serviceName
        self.configuredBox = LockedBox(configured)
    }

    public func setConfigured(_ value: Bool) { configuredBox.value = value }
    public func setNextError(_ error: ScrobbleError?, sticky: Bool = false) {
        nextError = error
        stickyFailure = sticky
    }
    public func approve(_ session: ScrobbleSession) { pendingApproval = session }

    public func beginAuthorization() async throws -> (url: URL, token: String) {
        guard isConfigured else { throw ScrobbleError.notConfigured }
        return (URL(string: "https://example.com/auth?token=tok")!, "tok")
    }

    public func completeAuthorization(token: String) async throws -> ScrobbleSession {
        guard let pendingApproval else { throw ScrobbleError.authorizationPending }
        return pendingApproval
    }

    public func updateNowPlaying(_ play: ScrobblePlay, session: ScrobbleSession) async throws {
        try failIfAsked()
        nowPlaying.append(play)
    }

    public func submit(_ plays: [ScrobblePlay], session: ScrobbleSession) async throws {
        submitCallCount += 1
        try failIfAsked()
        submitted.append(contentsOf: plays)
    }

    private func failIfAsked() throws {
        guard let error = nextError else { return }
        if !stickyFailure { nextError = nil }
        throw error
    }
}

/// A synchronous, `Sendable` one-value box. Just enough for the couple of
/// fields `MockScrobbler` and `InMemoryKeychainStore` need to touch without
/// actor hops.
public final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    public init(_ value: Value) { stored = value }
    public var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

// MARK: - Mock engine

/// Advances a clock instead of decoding anything. Everything in the interface
/// can be built and demoed against this with no audio code compiled at all —
/// see PLAN.md §1.
///
/// It also fakes the gapless handshake: when a prepared track exists and the
/// clock runs out, it reports `advancedToNext` rather than `finished`, so the
/// controller's gapless path is exercised in the app you can actually click.
@MainActor
public final class MockPlayerEngine: PlayerEngine {

    public let events: AsyncStream<EngineEvent>
    public let positions: AsyncStream<TimeInterval>

    private let eventSink: AsyncStream<EngineEvent>.Continuation
    private let positionSink: AsyncStream<TimeInterval>.Continuation

    public var volume: Double = 1.0
    public private(set) var currentTime: TimeInterval = 0

    /// Wall-clock seconds per second. Raise it to watch a 59-minute track
    /// reach its end without waiting 59 minutes.
    public var rate: Double

    private var currentDuration: TimeInterval = 0
    private var nextUp: (url: URL, duration: TimeInterval)?
    private var isRunning = false
    private var ticker: Task<Void, Never>?

    private static let tick = Swift.Duration.milliseconds(100)

    public init(rate: Double = 1.0) {
        self.rate = rate
        (events, eventSink) = AsyncStream.makeStream()
        (positions, positionSink) = AsyncStream.makeStream()
    }

    deinit {
        // The ticker holds self weakly and exits on the next tick. Finishing
        // the streams releases whoever is iterating them.
        eventSink.finish()
        positionSink.finish()
    }

    public func play(url: URL, duration: TimeInterval, gain: Double) throws {
        currentTime = 0
        currentDuration = duration
        nextUp = nil
        isRunning = true
        eventSink.yield(.started(url))
        eventSink.yield(.wantsNextTrack)
        startTicking()
    }

    public func prepareNext(url: URL, duration: TimeInterval, gain: Double) throws {
        nextUp = (url, duration)
    }

    public func clearNext() { nextUp = nil }

    public func pause() {
        guard isRunning else { return }
        isRunning = false
        ticker?.cancel()
        ticker = nil
        eventSink.yield(.paused)
    }

    public func resume() {
        guard !isRunning, currentDuration > 0 else { return }
        isRunning = true
        eventSink.yield(.resumed)
        startTicking()
    }

    public func stop() {
        isRunning = false
        ticker?.cancel()
        ticker = nil
        currentTime = 0
        currentDuration = 0
        nextUp = nil
    }

    public func seek(to time: TimeInterval) {
        currentTime = min(max(0, time), currentDuration)
        positionSink.yield(currentTime)
    }

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: MockPlayerEngine.tick)
                guard let self, self.isRunning else { return }
                self.advanceClock()
            }
        }
    }

    private func advanceClock() {
        currentTime += 0.1 * rate
        guard currentTime < currentDuration else {
            reachEnd()
            return
        }
        positionSink.yield(currentTime)
    }

    private func reachEnd() {
        if let nextUp {
            // The gapless path: the engine moves on by itself and tells the
            // controller after the fact.
            currentTime = 0
            currentDuration = nextUp.duration
            let url = nextUp.url
            self.nextUp = nil
            eventSink.yield(.advancedToNext(url))
            eventSink.yield(.wantsNextTrack)
        } else {
            isRunning = false
            ticker?.cancel()
            ticker = nil
            currentTime = currentDuration
            eventSink.yield(.finished)
        }
    }
}

// MARK: - In-memory library

/// A `LibraryStore` over an array, so the app runs end to end before GRDB
/// exists. Search is a naive substring match — the real store uses FTS5.
public actor InMemoryLibraryStore: LibraryStore {
    private let tracks: [Track]
    private var storedPlaylists: [Playlist]
    private var storedFolders: [PlaylistFolder]
    private var storedCatalogs: [Catalog]
    /// Newest first, as `likedTrackIDs()` returns them.
    private var liked: [Track.ID]

    public init(tracks: [Track], playlists: [Playlist] = [], folders: [PlaylistFolder] = [],
                catalogs: [Catalog] = [], liked: [Track.ID] = []) {
        self.tracks = tracks
        self.storedPlaylists = playlists
        self.storedFolders = folders
        self.storedCatalogs = catalogs
        self.liked = liked
    }

    public func likedTrackIDs() async throws -> [Track.ID] { liked }

    /// Mirrors the real store: a new batch goes in front in the order given,
    /// a track already liked keeps its place, and unknown ids are skipped.
    public func setLiked(_ isLiked: Bool, trackIDs: [Track.ID]) async throws {
        if isLiked {
            let known = Set(tracks.map(\.id))
            var seen = Set(liked)
            let fresh = trackIDs.filter { known.contains($0) && seen.insert($0).inserted }
            liked.insert(contentsOf: fresh, at: 0)
        } else {
            let doomed = Set(trackIDs)
            liked.removeAll { doomed.contains($0) }
        }
    }

    public func catalogs() async throws -> [Catalog] { storedCatalogs }

    public func saveCatalog(_ catalog: Catalog) async throws {
        if let index = storedCatalogs.firstIndex(where: { $0.id == catalog.id }) {
            storedCatalogs[index] = catalog
        } else {
            storedCatalogs.append(catalog)
        }
    }

    public func deleteCatalog(_ id: Catalog.ID) async throws {
        storedCatalogs.removeAll { $0.id == id }
    }

    public func allTracks() async throws -> [Track] { tracks }

    public func albums() async throws -> [Album] {
        Album.grouped(from: tracks)
    }

    public func album(for key: Album.Key) async throws -> Album? {
        let matching = tracks.filter { $0.albumKey == key }
        return matching.isEmpty ? nil : Album(key: key, tracks: matching)
    }

    public func artists() async throws -> [Artist] {
        Dictionary(grouping: tracks, by: \.albumArtist)
            .map { name, tracks in
                Artist(
                    name: name,
                    albumCount: Set(tracks.map(\.albumKey)).count,
                    trackCount: tracks.count,
                    formats: Array(Set(tracks.map(\.format.codec.name))).sorted()
                )
            }
            .sorted {
                Artist.stripArticle($0.name)
                    .localizedStandardCompare(Artist.stripArticle($1.name)) == .orderedAscending
            }
    }

    public func albums(byArtist name: String) async throws -> [Album] {
        try await albums().filter { $0.albumArtist == name }
    }

    public func playlists() async throws -> [Playlist] { storedPlaylists }

    @discardableResult
    public func createPlaylist(named name: String) async throws -> Playlist {
        let playlist = Playlist(name: name, trackIDs: [], duration: 0, updatedAt: Date())
        storedPlaylists.append(playlist)
        return playlist
    }

    public func addTracks(_ trackIDs: [Track.ID], to playlistID: Playlist.ID) async throws {
        let known = Set(tracks.map(\.id))
        edit(playlistID) { $0.append(contentsOf: trackIDs.filter(known.contains)) }
    }

    public func removeTracks(
        atOffsets offsets: IndexSet, from playlistID: Playlist.ID
    ) async throws {
        edit(playlistID) { ids in
            for offset in offsets.sorted(by: >) where ids.indices.contains(offset) {
                ids.remove(at: offset)
            }
        }
    }

    public func moveTracks(
        fromOffsets source: IndexSet, toOffset destination: Int, in playlistID: Playlist.ID
    ) async throws {
        edit(playlistID) { Ordering.move(&$0, fromOffsets: source, toOffset: destination) }
    }

    public func renamePlaylist(_ id: Playlist.ID, to name: String) async throws {
        guard let index = storedPlaylists.firstIndex(where: { $0.id == id }) else { return }
        storedPlaylists[index].name = name
        storedPlaylists[index].updatedAt = Date()
    }

    public func setPlaylistImage(_ id: Artwork.ID?, forPlaylist playlistID: Playlist.ID) async throws {
        guard let index = storedPlaylists.firstIndex(where: { $0.id == playlistID }) else { return }
        storedPlaylists[index].artworkID = id
        storedPlaylists[index].updatedAt = Date()
    }

    public func deletePlaylist(_ id: Playlist.ID) async throws {
        storedPlaylists.removeAll { $0.id == id }
    }

    public func playlistFolders() async throws -> [PlaylistFolder] { storedFolders }

    @discardableResult
    public func createPlaylistFolder(named name: String) async throws -> PlaylistFolder {
        let folder = PlaylistFolder(name: name)
        storedFolders.append(folder)
        return folder
    }

    public func renamePlaylistFolder(_ id: PlaylistFolder.ID, to name: String) async throws {
        guard let index = storedFolders.firstIndex(where: { $0.id == id }) else { return }
        storedFolders[index].name = name
    }

    /// Clears the folder from its playlists by hand — the job the real
    /// store's `ON DELETE SET NULL` does — so they return to the top level.
    public func deletePlaylistFolder(_ id: PlaylistFolder.ID) async throws {
        storedFolders.removeAll { $0.id == id }
        for index in storedPlaylists.indices where storedPlaylists[index].folderID == id {
            storedPlaylists[index].folderID = nil
        }
    }

    /// A folder that does not exist is ignored, the way the real store's
    /// foreign key would refuse it, rather than filing the playlist under
    /// nothing.
    public func movePlaylist(
        _ id: Playlist.ID, toFolder folderID: PlaylistFolder.ID?
    ) async throws {
        if let folderID, !storedFolders.contains(where: { $0.id == folderID }) { return }
        guard let index = storedPlaylists.firstIndex(where: { $0.id == id }) else { return }
        storedPlaylists[index].folderID = folderID
    }

    public func setPlaylistOrder(_ ids: [Playlist.ID]) async throws {
        let rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let original = Dictionary(uniqueKeysWithValues:
            storedPlaylists.enumerated().map { ($1.id, $0) })
        storedPlaylists.sort {
            let a = rank[$0.id].map { (0, $0) } ?? (1, original[$0.id] ?? 0)
            let b = rank[$1.id].map { (0, $0) } ?? (1, original[$1.id] ?? 0)
            return a < b
        }
    }

    /// Rewrites one playlist's contents and the duration that follows from
    /// them. The real store recomputes the total with a `SUM`; here it has to
    /// be kept in step by hand, or the sidebar would go on quoting the length
    /// the playlist had before the edit.
    private func edit(_ id: Playlist.ID, _ change: (inout [Track.ID]) -> Void) {
        guard let index = storedPlaylists.firstIndex(where: { $0.id == id }) else { return }
        var ids = storedPlaylists[index].trackIDs
        change(&ids)
        let durations = Dictionary(tracks.map { ($0.id, $0.duration) }) { first, _ in first }
        storedPlaylists[index].trackIDs = ids
        storedPlaylists[index].duration = ids.reduce(0) { $0 + (durations[$1] ?? 0) }
        storedPlaylists[index].updatedAt = Date()
    }

    public func tracks(matching query: String) async throws -> [Track] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        return tracks.filter {
            $0.title.lowercased().contains(needle)
                || $0.artist.lowercased().contains(needle)
                || $0.albumTitle.lowercased().contains(needle)
                || ($0.composer?.lowercased().contains(needle) ?? false)
        }
    }

    public func upsert(_ tracks: [Track]) async throws {
        // The preview store is read-only; the real store writes here.
    }

    public func remove(trackIDs: [Track.ID]) async throws {
        // The preview store is read-only; the real store writes here.
    }

    private var artistImages: [String: Artwork.ID] = [:]

    public func customArtistImages() async throws -> [String: Artwork.ID] { artistImages }

    public func setCustomArtistImage(_ id: Artwork.ID?, forArtist name: String) async throws {
        artistImages[name] = id
    }

    public func librarySize() async throws -> Int64 {
        // Roughly what lossless costs: ~1.1 MB per second of 24/96 stereo,
        // ~0.5 MB for 16/44.1. Enough to make the sidebar figure plausible.
        tracks.reduce(Int64(0)) { total, track in
            let perSecond = (track.format.bitDepth ?? 16) >= 24 ? 1_100_000.0 : 500_000.0
            return total + Int64(track.duration * perSecond)
        }
    }
}

/// An `ArtworkStore` that keeps bytes in a dictionary — for tests and previews
/// that need to store an image without touching the disk cache. Thumbnails are
/// the stored bytes verbatim: nothing here decodes them.
public actor InMemoryArtworkStore: ArtworkStore {
    private var blobs: [Artwork.ID: Data] = [:]

    public init() {}

    @discardableResult
    public func store(_ data: Data) async throws -> Artwork.ID {
        let id = data.reduce(into: 5381) { $0 = ($0 &* 33) &+ Int($1) }.description
        blobs[id] = data
        return id
    }

    public func thumbnail(for id: Artwork.ID, maxPixelSize: Int) async throws -> Data? {
        blobs[id]
    }

    public func full(for id: Artwork.ID) async throws -> Data? { blobs[id] }

    public func has(_ id: Artwork.ID) -> Bool { blobs[id] != nil }
}

// MARK: - Preview data

/// A deliberately awkward sample library. Mocks drawn against tidy metadata
/// fall apart on first contact with a real collection, so this one contains
/// the content that breaks naive layouts — see PLAN.md §6, phase 4.
public enum PreviewData {

    // MARK: Building blocks

    private static func url(_ name: String) -> URL {
        URL(fileURLWithPath: "/Users/preview/Music/\(name).flac")
    }

    private static func track(
        _ title: String,
        artist: String,
        album: String,
        albumArtist: String? = nil,
        seconds: TimeInterval,
        number: Int,
        of total: Int? = nil,
        disc: Int? = nil,
        discs: Int? = nil,
        year: Int? = nil,
        composer: String? = nil,
        credits: [Credit] = [],
        genre: String? = nil,
        format: AudioFormat = .hiRes,
        artwork: Artwork.ID? = "art-placeholder",
        compilation: Bool = false,
        gain: Double? = -6.4
    ) -> Track {
        Track(
            url: url("\(album)-\(number)-\(title)"),
            title: title,
            artist: artist,
            albumArtist: albumArtist ?? artist,
            albumTitle: album,
            composer: composer,
            credits: credits,
            genre: genre,
            year: year,
            trackNumber: number,
            trackCount: total,
            discNumber: disc,
            discCount: discs,
            duration: seconds,
            format: format,
            artworkID: artwork,
            replayGain: gain.map { ReplayGain(trackGain: $0, albumGain: $0 + 0.3) },
            isCompilation: compilation
        )
    }

    // MARK: The album the design was drawn against

    public static let slowHours: [Track] = {
        let songs: [(String, TimeInterval)] = [
            ("Morning Static", 252), ("Slow Hours", 338), ("Anhedonia", 234),
            ("Cassette Sunlight", 362), ("Undertow", 287), ("Ninth Ward", 201),
            ("Paper Radio", 311), ("Hollow Season", 273), ("Sound of the Slow Hours", 302),
        ]
        return songs.enumerated().map { index, song in
            track(
                song.0,
                artist: "Vera Lindqvist",
                album: "Sound of the Slow Hours",
                seconds: song.1,
                number: index + 1,
                of: songs.count,
                year: 2023,
                genre: "Ambient",
                // One CD-rate track on a hi-res album, so the quality column
                // has something to say.
                format: index % 3 == 1 ? .hiRes : .cd
            )
        }
    }()

    // MARK: The cases that break layouts

    /// One track, 59 minutes. Breaks progress bars that assume a scale of
    /// minutes and track lists that assume many rows.
    public static let longformDrone: [Track] = [
        track(
            "Nocturne for a Long Night",
            artist: "Halvard Ås",
            album: "Nocturne for a Long Night",
            seconds: 3552,
            number: 1,
            of: 1,
            year: 2019,
            genre: "Drone",
            artwork: nil
        )
    ]

    /// A title long enough to wrap three lines at display size.
    public static let longTitle: [Track] = (1...4).map { index in
        track(
            ["Terminal Approach", "Shipping Forecast (Dogger, Fisher)",
             "Departures Board", "Night Mail"][index - 1],
            artist: "Beacon Field",
            album: "Music for Airports, Shipping Forecasts and Other Ambient Transmissions Recorded Between 1978 and 1983",
            seconds: [421, 512, 388, 604][index - 1],
            number: index,
            of: 4,
            year: 1983,
            genre: "Ambient",
            format: .cd
        )
    }

    /// Three discs. Anything that renders a flat track list gets this wrong.
    public static let boxSet: [Track] = {
        var result: [Track] = []
        let discTitles = [
            ["Overture", "Sea Interlude I", "Sea Interlude II", "Storm"],
            ["Aria", "Chorus of the Borough", "Passacaglia"],
            ["Rehearsal Fragment", "Interview, 1962", "Final Performance"],
        ]
        for (discIndex, titles) in discTitles.enumerated() {
            for (trackIndex, title) in titles.enumerated() {
                result.append(track(
                    title,
                    artist: "Cyrille Marchand",
                    album: "The Complete Aldeburgh Recordings",
                    albumArtist: "Cyrille Marchand",
                    seconds: TimeInterval(180 + trackIndex * 97 + discIndex * 41),
                    number: trackIndex + 1,
                    of: titles.count,
                    disc: discIndex + 1,
                    discs: 3,
                    year: 1976,
                    // Composer matters more than performer here.
                    composer: ["Benjamin Britten", "Benjamin Britten", "Peter Grimes (arr.)"][discIndex],
                    // Enough of a sleeve to fill the credits sheet: some names
                    // on every track, some on one disc only.
                    credits: [Credit(role: .conductor, name: "Cyrille Marchand"),
                              Credit(role: .ensemble, name: "Aldeburgh Festival Orchestra"),
                              Credit(role: .producer, name: "Ida Berg")]
                        + (discIndex == 2 ? [Credit(role: .engineer, name: "Karl Holm")] : []),
                    genre: "Classical",
                    format: .cd
                ))
            }
        }
        return result
    }()

    /// Various Artists. Every row needs its own artist line, which the
    /// single-artist album layout suppresses.
    public static let compilation: [Track] = {
        let entries: [(String, String, TimeInterval)] = [
            ("Glacier Mouth", "Delta Sleep Choir", 294),
            ("Hydrofoil", "Ansel Vaughn", 336),
            ("Bells of Osaka", "Bells of Osaka", 401),
            ("Static Garden", "Alva Noto Ensemble", 268),
            ("Paper Radio (Reprise)", "Colm Bregha", 189),
        ]
        return entries.enumerated().map { index, entry in
            track(
                entry.0,
                artist: entry.1,
                album: "Nordic Ambient, Vol. 4",
                albumArtist: "Various Artists",
                seconds: entry.2,
                number: index + 1,
                of: entries.count,
                year: 2024,
                genre: "Ambient",
                format: index == 2 ? AudioFormat(codec: .alac, sampleRate: 44100, bitDepth: 16) : .hiRes,
                compilation: true
            )
        }
    }()

    /// A remaster that must not merge with the original — same artist, same
    /// title, different year. See `Album.Key`.
    public static let remaster: [Track] = slowHours.prefix(5).enumerated().map { index, source in
        track(
            source.title,
            artist: "Vera Lindqvist",
            album: "Sound of the Slow Hours",
            seconds: source.duration + 1,
            number: index + 1,
            of: 5,
            year: 2025,
            genre: "Ambient"
        )
    }

    /// No artwork anywhere, to exercise the placeholder path in the grid.
    public static let noArtwork: [Track] = (1...6).map { index in
        track(
            ["Undertow, Pt. I", "Undertow, Pt. II", "Undertow, Pt. III",
             "Low Water", "Spring Tide", "Undertow (Coda)"][index - 1],
            artist: "Delta Sleep Choir",
            album: "Undertow, Vol. II",
            seconds: TimeInterval(220 + index * 33),
            number: index,
            of: 6,
            year: 2021,
            genre: "Ambient",
            artwork: nil
        )
    }

    /// Ordinary records, so the library isn't all edge cases.
    public static let ordinary: [Track] = {
        let albums: [(String, String, Int, Int)] = [
            ("Northerly", "Beacon Field", 2022, 7),
            ("Halo Pressing", "Ansel Vaughn", 2020, 6),
            ("Quiet Machines", "Cyrille Marchand", 2018, 8),
            ("Static Garden", "Alva Noto Ensemble", 2024, 5),
            ("Paper Radio", "Colm Bregha", 2017, 6),
        ]
        return albums.flatMap { title, artist, year, count in
            (1...count).map { index in
                track(
                    "\(title) \(["I", "II", "III", "IV", "V", "VI", "VII", "VIII"][index - 1])",
                    artist: artist,
                    album: title,
                    seconds: TimeInterval(190 + index * 44),
                    number: index,
                    of: count,
                    year: year,
                    genre: "Ambient",
                    format: index.isMultiple(of: 2) ? .hiRes : .cd
                )
            }
        }
    }()

    // MARK: Assembled library

    public static let tracks: [Track] =
        slowHours + longformDrone + longTitle + boxSet
        + compilation + remaster + noArtwork + ordinary

    public static let playlists: [Playlist] = [
        Playlist(name: "Late Desk", trackIDs: Array(tracks.prefix(42).map(\.id)), duration: 11_400),
        Playlist(name: "Reference Tracks", trackIDs: Array(tracks.prefix(18).map(\.id)), duration: 4_920),
        Playlist(name: "Sunday Vinyl Rips", trackIDs: tracks.map(\.id), duration: 17_280),
        Playlist(name: "Headphones Only", trackIDs: Array(tracks.prefix(27).map(\.id)), duration: 7_440),
        Playlist(name: "24/96 Showcase", trackIDs: Array(tracks.prefix(12).map(\.id)), duration: 3_480),
    ]

    /// A fortnight of listening that leans on the first few tracks, so the Home
    /// screen has a believable top list — and leaves the rest of the library
    /// untouched, for the album of the day to find.
    public static func playHistory(now: Date = Date()) -> [PlayRecord] {
        // One track per artist, so the top lists have several names.
        var seen = Set<String>()
        let favourites = tracks.filter { seen.insert($0.artist).inserted }.prefix(6).map { $0 }
        return (0..<48).map { i in
            // Triangular weighting: earlier tracks come up more often.
            let track = favourites[Int((Double(i % 21)).squareRoot() * 1.3) % favourites.count]
            return PlayRecord(track: track,
                              playedAt: now.addingTimeInterval(-Double(i) * 6 * 3_600 - 1_800))
        }.reversed()
    }

    /// A handful of liked tracks across several records, newest first, so
    /// Liked Songs and the hearts on an album page have something to show.
    public static let likedTrackIDs: [Track.ID] =
        [slowHours[2], ordinary[0], compilation[1], slowHours[5], boxSet[0]].map(\.id)

    public static func store(playlists: [Playlist] = PreviewData.playlists,
                             liked: [Track.ID] = PreviewData.likedTrackIDs)
        -> InMemoryLibraryStore {
        InMemoryLibraryStore(tracks: tracks, playlists: playlists, liked: liked)
    }

    /// Timed lyrics for the song every snapshot plays, so the now-playing
    /// pane has words to show. Invented: no real song's lyrics belong here.
    public static func lyrics() -> [Track.ID: Lyrics] {
        let verses = [
            "The kettle ticks, the window fogs",
            "A slow hour turns without a sound",
            "Your coat still hangs behind the door",
            "And morning finds me on the ground",
            "",
            "Hold the light a little longer",
            "Let the static fill the room",
            "Nothing here is ever faster",
            "Than the way the dark comes through",
            "",
            "The kettle ticks, the window fogs",
            "A slow hour turns without a sound",
        ]
        return [slowHours[2].id: Lyrics(lines: verses.enumerated().map { index, text in
            Lyrics.Line(start: TimeInterval(index) * 7.5, text: text)
        })]
    }

    /// A few notes across the preview library — on whole records and on
    /// single songs, some old enough for Home to bring back — so the album
    /// page, Home and the album of the day all have one to show.
    public static func memories(now: Date = Date()) -> [Memory] {
        let day: TimeInterval = 86_400
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * day) }
        var notes: [Memory] = [
            Memory(subject: .album(slowHours[0].albumKey),
                   text: "Bought this at the shop on #Skånegatan the week it came out. Played it every night that first winter in the new flat with #Ingrid.",
                   createdAt: ago(240)),
            Memory(subject: Memory.Subject(track: slowHours[2]),
                   text: "The song that was on when #Ingrid called to say she got the job.",
                   createdAt: ago(95)),
            Memory(subject: .album(compilation[0].albumKey),
                   text: "Road trip to #Lofoten, 2022. Three of us, one car, this on repeat.",
                   createdAt: ago(400)),
            Memory(subject: Memory.Subject(track: ordinary[0]),
                   text: "First dance at Sam and Noor's wedding.",
                   createdAt: ago(30)),
        ]
        // Every remaining record gets one too, so whichever the album of the
        // day picks has a note to show in the preview.
        let noted = Set(notes.map(\.subject.albumKey))
        for album in Album.grouped(from: tracks) where !noted.contains(album.key) {
            notes.append(Memory(subject: .album(album.key),
                                text: "Found this one digging through a friend's shelves.",
                                createdAt: ago(60)))
        }
        return notes
    }

    /// A history for one record, shaped like the ones the `album-history`
    /// skill writes, so the album page's History section has something real
    /// to lay out: front matter, an overview long enough to need "Read
    /// more", headings, a list and inline styling. The story is made up.
    public static func albumHistories() -> [Album.Key: AlbumHistory] {
        let text = """
            ---
            artist: Vera Lindqvist
            album: Sound of the Slow Hours
            year: 2023
            generated: 2026-12-18
            sources:
              - https://example.org/slow-hours
            ---

            ## Overview

            Vera Lindqvist's second album, written over one winter in a borrowed \
            house on the coast north of Gothenburg. It trades the drum machines of \
            her debut for a piano, a cello and long stretches of near silence, and \
            became the record that found her an audience outside Sweden.

            ## Background

            After a year of touring her first album, Lindqvist cancelled the last \
            dates and moved into a friend's summer house for the off season. She \
            has said she wanted songs that *sounded like the time of day they were \
            written*, which gave the album its name.

            ## Recording

            - Recorded live in the house's front room over **nine days** in March.
            - Producer Ola Berg set up two microphones and left them running.
            - The cello parts were added later in Stockholm, in a single afternoon.

            ## Release

            It came out in October 2023 and reached the Swedish top ten. A \
            [short film](https://example.org/slow-hours) shot in the house went \
            with it.

            ## Personnel

            - **Vera Lindqvist**: vocals, piano
            - **Ola Berg**: producer, percussion
            - **Malin Ek**: cello

            ## Sources

            - [Example source](https://example.org/slow-hours)
            """
        return [slowHours[0].albumKey: AlbumHistory(
            text: text, updatedAt: Date(timeIntervalSince1970: 1_766_016_000))]
    }

    /// A few catalogs over the preview library, one of which matches nothing.
    public static let catalogs: [Catalog] = [
        Catalog(name: "Hi-Res Shelf", definition: .init(rules: [
            CatalogRule(field: .format, text: CatalogRule.FormatChoice.hiRes),
        ], sort: .yearNewest)),
        Catalog(name: "The Twenties", definition: .init(rules: [
            CatalogRule(field: .decade, number: 2020),
        ])),
        Catalog(name: "Before 1990", definition: .init(match: .any, rules: [
            CatalogRule(field: .year, op: .before, number: 1990),
            CatalogRule(field: .genre, op: .contains, text: "classical"),
        ], sort: .yearOldest)),
        Catalog(name: "ECM", definition: .init(rules: [
            CatalogRule(field: .label, text: "ECM"),
        ])),
    ]

    public static func storeWithCatalogs() -> InMemoryLibraryStore {
        InMemoryLibraryStore(tracks: tracks, playlists: playlists, catalogs: catalogs)
    }

    /// A library with nothing in it — what a fresh install shows.
    public static func emptyStore() -> InMemoryLibraryStore {
        InMemoryLibraryStore(tracks: [], playlists: [])
    }

    public static func album(_ title: String) -> Album? {
        let matching = tracks.filter { $0.albumTitle == title }
        guard let first = matching.first else { return nil }
        return Album(key: first.albumKey, tracks: matching)
    }

    /// A controller mid-playback, three tracks into the design's album — the
    /// state every now-playing mock is drawn in.
    @MainActor
    public static func controller(rate: Double = 1.0) -> PlaybackController {
        let controller = PlaybackController(engine: MockPlayerEngine(rate: rate))
        if slowHours.indices.contains(2) {
            controller.play(slowHours[2], in: slowHours)
            controller.seek(to: 88)
        }
        return controller
    }
}
