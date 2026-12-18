import Foundation
import CadenceCore

/// Another Mac's library, as the `LibraryStore` the Mac app is built on.
///
/// The Mac app loads its whole library at once and works on it in memory:
/// albums, artists and genres are all worked out from `allTracks()`. So
/// rather than teach every screen to page through a server, this store reads
/// every song once, a page at a time through an empty `search3`, and answers
/// the rest from that.
///
/// **Edits** go to the Mac through a `RemoteEditQueue`, and only once the
/// Mac has said it takes this device's edits (`setEditsAllowed(_:)`).
/// Otherwise, and with no queue, every write throws `RemoteError.readOnly`
/// without asking the Mac: the app hides the controls that would make one,
/// and this is the backstop. A write returns as soon as the edit is queued.
/// Reads lay the edits still waiting on top of what the Mac sent (see
/// `RemoteEditOverlay`), so a change shows at once, and still shows while
/// the Mac is away. Playlist images, artist images and the library's songs
/// themselves can't be changed from here, and the Mac's sidebar order is
/// its own.
///
/// **Offline.** Each read goes to the network first. When the Mac is asleep
/// or the network is down, the read is answered from the client's metadata
/// cache instead, so the app still opens on the library it last saw. Any
/// other failure, such as a revoked key, is thrown: an old answer would hide
/// something only the user can fix. With nothing cached, the network error
/// is thrown, since that is what the user needs to hear.
///
/// **Catalogs** come from `sharedCatalogs()`, with the albums the Mac picked
/// out, since the rules test data (labels, the Mac's own playlists) the
/// listing doesn't carry. The rules come too, for editing. `catalogs()`
/// stays empty.
///
/// **Memories** come from the Mac too: this store is the app's
/// `MemoryStore` for the paired library.
///
/// **What is not shared.** Custom artist images are kept on the Mac and are
/// not part of what this store reads, so they come back empty, as they do
/// from a store that keeps none. Library size is not shared either and reads
/// as zero.
public actor RemoteLibraryStore: LibraryStore, MemoryStore {

    /// The server's largest page.
    public static let pageSize = 500

    private let client: RemoteLibraryClient
    private let pageSize: Int
    /// The last full listing, for the reads that are worked out from it.
    private var snapshot: [Track]?
    private var byID: [Track.ID: Track] = [:]
    /// The listing being fetched now. The app asks for tracks and artists at
    /// the same moment, and both need the listing: they share one fetch.
    private var listingTask: Task<[Track], Error>?

    /// Where edits wait for the Mac. Nil for a store that never edits.
    public nonisolated let edits: RemoteEditQueue?
    private var editsAllowed = false
    /// Each item's version as last read, for the edits made against it.
    private var playlistVersions: [Playlist.ID: Int64] = [:]
    private var catalogVersions: [Catalog.ID: Int64] = [:]
    private var memoryVersions: [Memory.ID: Int64] = [:]
    private var editsSent: (@Sendable (EditOutcome) async -> Void)?
    private let now: @Sendable () -> Date

    /// What sending the waiting edits came to.
    public enum EditOutcome: Sendable {
        /// The Mac answered some or all of them. The rest wait.
        case sent(RemoteEditQueue.Report)
        /// The Mac refused or couldn't take them, and they wait: it doesn't
        /// allow this device's edits, it is too old, or it failed.
        case failed(RemoteError)
    }

    /// - Parameters:
    ///   - pageSize: Songs per request. Smaller only in tests, so a small
    ///     library can span several pages.
    ///   - edits: Where edits wait. Nil makes every write `readOnly`.
    public init(client: RemoteLibraryClient, pageSize: Int = RemoteLibraryStore.pageSize,
                edits: RemoteEditQueue? = nil, now: @escaping @Sendable () -> Date = Date.init) {
        self.client = client
        self.pageSize = max(1, pageSize)
        self.edits = edits
        self.now = now
    }

    // MARK: - Whether edits are taken

    /// Whether the Mac takes this device's edits, as `ping` last said.
    /// Writes are refused until it does.
    public func setEditsAllowed(_ allowed: Bool) {
        editsAllowed = allowed
    }

    public var canEdit: Bool { edits != nil && editsAllowed }

    /// Called after each attempt to send waiting edits that got an answer or
    /// a refusal: not when the Mac simply isn't there.
    public func onEditsSent(_ handler: @escaping @Sendable (EditOutcome) async -> Void) {
        editsSent = handler
    }

    // MARK: - Tracks

    public func allTracks() async throws -> [Track] {
        if let running = listingTask { return try await running.value }
        let task = Task {
            try await Self.fallingBack { source in try await self.listing(from: source) }
        }
        listingTask = task
        defer { listingTask = nil }
        let tracks = try await task.value
        snapshot = tracks
        byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return tracks
    }

    private func listing(from source: RemoteReadSource) async throws -> [Track] {
        var tracks: [Track] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page = try await client.search("", artistCount: 0, albumCount: 0,
                                               songCount: pageSize, songOffset: offset,
                                               source: source).song
            tracks += page.compactMap { Track(remote: $0) }
            // A short page is the last one. Counting raw songs, not mapped
            // tracks, so a song with an id this client skips cannot end the
            // listing early.
            guard page.count == pageSize else { return tracks }
            offset += page.count
        }
    }

    /// The listing, read once and reused. A fetch under way is newer than
    /// what was kept, so it is waited for.
    private func tracks() async throws -> [Track] {
        if let running = listingTask { return try await running.value }
        if let snapshot { return snapshot }
        return try await allTracks()
    }

    public func tracks(matching query: String) async throws -> [Track] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let songs = try await client.search(query, artistCount: 0, albumCount: 0,
                                            songCount: Self.pageSize).song
        // The listing's copy where there is one: it is the same track, and
        // keeping one copy keeps selection and the queue consistent.
        return songs.compactMap { song in
            RemoteIDs.uuid(song.id, prefix: "tr-").flatMap { byID[$0] } ?? Track(remote: song)
        }
    }

    // MARK: - Albums and artists

    public func albums() async throws -> [Album] {
        Album.grouped(from: try await tracks())
    }

    public func album(for key: Album.Key) async throws -> Album? {
        let tracks = try await tracks().filter { $0.albumKey == key }
        return Album.grouped(from: tracks).first
    }

    public func albums(byArtist name: String) async throws -> [Album] {
        Album.grouped(from: try await tracks().filter { $0.albumArtist == name })
            .sorted { ($0.year ?? 0) < ($1.year ?? 0) }
    }

    /// Worked out the way the Mac's own store works them out: one artist per
    /// album artist, with distinct albums, track count and codecs.
    public func artists() async throws -> [Artist] {
        let groups = Dictionary(grouping: try await tracks(), by: \.albumArtist)
        return groups.map { name, tracks in
            Artist(name: name,
                   albumCount: Set(tracks.map { AlbumIdentity(title: $0.albumTitle, year: $0.year) }).count,
                   trackCount: tracks.count,
                   formats: Set(tracks.map(\.format.codec.name)).sorted())
        }
        .sorted {
            Artist.stripArticle($0.name)
                .localizedStandardCompare(Artist.stripArticle($1.name)) == .orderedAscending
        }
    }

    private struct AlbumIdentity: Hashable {
        var title: String
        var year: Int?
    }

    // MARK: - Playlists and likes

    /// Every playlist with its tracks. The list answer carries no songs, so
    /// each playlist is fetched in turn: one at a time, so a large sidebar
    /// does not open dozens of connections to the Mac at once.
    public func playlists() async throws -> [Playlist] {
        // Taken before the Mac is asked. An edit sent while the answer is on
        // its way is then in one or the other or both, never neither, and
        // both does no harm: see `RemoteEditOverlay`.
        let pending = await pendingEdits()
        let (fetched, versions) = try await Self.fallingBack { source in
            var playlists: [Playlist] = []
            var versions: [Playlist.ID: Int64] = [:]
            for summary in try await self.client.playlists(source: source) {
                try Task.checkCancellation()
                // Deleted since the list was read: left out.
                guard var full = try await Self.skippingDeleted({
                    try await self.client.playlist(id: summary.id, source: source)
                }) else { continue }
                // The list's folder, which the Mac has checked against the
                // folders it lists.
                full.cadenceFolderId = summary.cadenceFolderId
                if let playlist = Playlist(remote: full) {
                    playlists.append(playlist)
                    versions[playlist.id] = full.cadenceVersion ?? 0
                }
            }
            return (playlists, versions)
        }
        let durations = byID
        let (shown, shownVersions) = RemoteEditOverlay.playlists(
            fetched, versions: versions, pending: pending,
            duration: { durations[$0]?.duration ?? 0 })
        playlistVersions = shownVersions
        return shown
    }

    public func likedTrackIDs() async throws -> [Track.ID] {
        let pending = await pendingEdits()
        let liked = try await Self.fallingBack { source in
            try await self.client.starred(source: source).song
                .compactMap { RemoteIDs.uuid($0.id, prefix: "tr-") }
        }
        return RemoteEditOverlay.liked(liked, pending: pending)
    }

    /// The Mac's sidebar folders, in its order. None from a Mac too old to
    /// share them.
    public func playlistFolders() async throws -> [PlaylistFolder] {
        let pending = await pendingEdits()
        let folders = try await Self.fallingBack { source in
            try await self.client.playlistList(source: source).folders.compactMap(PlaylistFolder.init(remote:))
        }
        return RemoteEditOverlay.folders(folders, pending: pending)
    }

    private func pendingEdits() async -> [RemoteEditQueue.Pending] {
        await edits?.pending ?? []
    }

    public func librarySize() async throws -> Int64 { 0 }

    // MARK: - Catalogs

    /// Every catalog with its albums, as the Mac worked them out. The list
    /// carries no albums, so each catalog is fetched in turn, as playlists
    /// are. None from a Mac too old to share catalogs.
    public func sharedCatalogs() async throws -> [SharedCatalog]? {
        let pending = await pendingEdits()
        let fetched: ([SharedCatalog], [Catalog.ID: Int64])
        do {
            fetched = try await Self.fallingBack { source in
                var shared: [SharedCatalog] = []
                var versions: [Catalog.ID: Int64] = [:]
                for summary in try await self.client.catalogs(source: source) {
                    try Task.checkCancellation()
                    guard let full = try await Self.skippingDeleted({
                        try await self.client.catalog(id: summary.id, source: source)
                    }) else { continue }
                    if let catalog = SharedCatalog(remote: full) {
                        shared.append(catalog)
                        versions[catalog.catalog.id] = full.cadenceVersion ?? 0
                    }
                }
                return (shared, versions)
            }
        } catch RemoteError.newerServerNeeded {
            return []
        }
        let (shown, versions) = RemoteEditOverlay.catalogs(
            fetched.0, versions: fetched.1, pending: pending, now: now())
        catalogVersions = versions
        return shown
    }

    // MARK: - Memories

    /// Every memory on the Mac, with this device's waiting changes. None
    /// from a Mac too old to share them.
    public func memories() async throws -> [Memory] {
        let pending = await pendingEdits()
        let fetched: [RemoteMemory]
        do {
            fetched = try await Self.fallingBack { source in try await self.client.memories(source: source) }
        } catch RemoteError.newerServerNeeded {
            return []
        }
        let memories = fetched.compactMap(Memory.init(remote:))
        let versions = Dictionary(fetched.compactMap { remote in
            RemoteIDs.uuid(remote.id, prefix: "me-").map { ($0, remote.cadenceVersion) }
        }) { first, _ in first }
        let tracks = try? await self.tracks()
        let (shown, shownVersions) = RemoteEditOverlay.memories(
            memories, versions: versions, pending: pending, now: now(),
            subject: { album, song in Self.subject(album: album, song: song, in: tracks ?? []) })
        memoryVersions = shownVersions
        return shown
    }

    /// What a new memory naming `album` or `song` is about, found in the
    /// listing.
    private static func subject(album: String?, song: String?, in tracks: [Track]) -> Memory.Subject? {
        if let song, let id = RemoteIDs.uuid(song, prefix: "tr-"), let track = tracks.first(where: { $0.id == id }) {
            return Memory.Subject(track: track)
        }
        if let album, let track = tracks.first(where: { $0.albumKey.stableID == album }) {
            return .album(track.albumKey)
        }
        return nil
    }

    /// Creates the memory, or changes its text. A memory's subject can't
    /// change.
    public func saveMemory(_ memory: Memory) async throws {
        let wire = RemoteIDs.memory(memory.id)
        if let version = memoryVersions[memory.id] {
            try await enqueue(.saveMemory(memory: wire, text: memory.text, album: nil, song: nil, base: version),
                              seen: version)
            return
        }
        var album: String?
        var song: String?
        switch memory.subject {
        case .album(let key):
            album = key.stableID
        case .track:
            guard let track = try await tracks().first(where: { memory.subject.matches($0) }) else {
                throw RemoteError.notFound
            }
            song = RemoteIDs.track(track.id)
        }
        try await enqueue(.saveMemory(memory: wire, text: memory.text, album: album, song: song, base: nil),
                          seen: RemoteEditQueue.unknownVersion)
        memoryVersions[memory.id] = RemoteEditQueue.unknownVersion
    }

    public func deleteMemory(_ id: Memory.ID) async throws {
        let version = memoryVersions[id] ?? RemoteEditQueue.unknownVersion
        try await enqueue(.deleteMemory(memory: RemoteIDs.memory(id), base: version), seen: version)
    }

    // MARK: - Reading through the cache

    /// Nil for an item deleted between reading a list and reading the item.
    static func skippingDeleted<Value: Sendable>(_ read: () async throws -> Value) async throws -> Value? {
        do {
            return try await read()
        } catch RemoteError.notFound {
            return nil
        }
    }

    /// Runs `body` against the network, and again against the cache when
    /// the Mac cannot be reached.
    static func fallingBack<Value: Sendable>(
        _ body: @Sendable (RemoteReadSource) async throws -> Value
    ) async throws -> Value {
        do {
            return try await body(.network)
        } catch let error as RemoteError where error.isAbsence {
            do {
                return try await body(.cache)
            } catch RemoteError.notCached {
                throw error
            }
        }
    }

    // MARK: - Writes

    public func createPlaylist(named name: String) async throws -> Playlist {
        let playlist = Playlist(id: UUID(), name: name, trackIDs: [], duration: 0)
        try await enqueue(.createPlaylist(playlist: RemoteIDs.playlist(playlist.id), name: name, folder: nil),
                          seen: RemoteEditQueue.unknownVersion)
        playlistVersions[playlist.id] = RemoteEditQueue.unknownVersion
        return playlist
    }

    public func addTracks(_ trackIDs: [Track.ID], to playlistID: Playlist.ID) async throws {
        guard !trackIDs.isEmpty else { return }
        try await enqueue(.addSongs(playlist: RemoteIDs.playlist(playlistID), songs: trackIDs.map(RemoteIDs.track)),
                          seen: version(of: playlistID))
    }

    public func removeTracks(atOffsets offsets: IndexSet, from playlistID: Playlist.ID) async throws {
        guard !offsets.isEmpty else { return }
        let version = version(of: playlistID)
        try await enqueue(.removeSongs(playlist: RemoteIDs.playlist(playlistID), positions: Array(offsets),
                                       base: version), seen: version)
    }

    public func moveTracks(fromOffsets source: IndexSet, toOffset destination: Int,
                           in playlistID: Playlist.ID) async throws {
        guard !source.isEmpty else { return }
        let version = version(of: playlistID)
        try await enqueue(.moveSongs(playlist: RemoteIDs.playlist(playlistID), positions: Array(source),
                                     to: destination, base: version), seen: version)
    }

    public func renamePlaylist(_ id: Playlist.ID, to name: String) async throws {
        let version = version(of: id)
        try await enqueue(.renamePlaylist(playlist: RemoteIDs.playlist(id), name: name, base: version),
                          seen: version)
    }

    public func deletePlaylist(_ id: Playlist.ID) async throws {
        let version = version(of: id)
        try await enqueue(.deletePlaylist(playlist: RemoteIDs.playlist(id), base: version), seen: version)
    }

    public func setPlaylistImage(_ id: Artwork.ID?, forPlaylist playlistID: Playlist.ID) async throws {
        throw RemoteError.readOnly
    }

    public func createPlaylistFolder(named name: String) async throws -> PlaylistFolder {
        let folder = PlaylistFolder(id: UUID(), name: name)
        try await enqueue(.createFolder(folder: RemoteIDs.playlistFolder(folder.id), name: name), seen: nil)
        return folder
    }

    public func renamePlaylistFolder(_ id: PlaylistFolder.ID, to name: String) async throws {
        try await enqueue(.renameFolder(folder: RemoteIDs.playlistFolder(id), name: name), seen: nil)
    }

    public func deletePlaylistFolder(_ id: PlaylistFolder.ID) async throws {
        try await enqueue(.deleteFolder(folder: RemoteIDs.playlistFolder(id)), seen: nil)
    }

    public func movePlaylist(_ id: Playlist.ID, toFolder folderID: PlaylistFolder.ID?) async throws {
        try await enqueue(.movePlaylist(playlist: RemoteIDs.playlist(id), folder: folderID.map(RemoteIDs.playlistFolder)),
                          seen: version(of: id))
    }

    /// The Mac's sidebar order is its own: there is no edit for it.
    public func setPlaylistOrder(_ ids: [Playlist.ID]) async throws { throw RemoteError.readOnly }
    public func upsert(_ tracks: [Track]) async throws { throw RemoteError.readOnly }
    public func remove(trackIDs: [Track.ID]) async throws { throw RemoteError.readOnly }
    public func setCustomArtistImage(_ id: Artwork.ID?, forArtist name: String) async throws {
        throw RemoteError.readOnly
    }

    /// A catalog this store has read is changed; any other is created.
    public func saveCatalog(_ catalog: Catalog) async throws {
        let wire = RemoteIDs.catalog(catalog.id)
        let rules = RemoteCatalogRules(catalog.definition)
        if let version = catalogVersions[catalog.id] {
            try await enqueue(.saveCatalog(catalog: wire, name: catalog.name, rules: rules, base: version),
                              seen: version)
        } else {
            try await enqueue(.saveCatalog(catalog: wire, name: catalog.name, rules: rules, base: nil),
                              seen: RemoteEditQueue.unknownVersion)
            catalogVersions[catalog.id] = RemoteEditQueue.unknownVersion
        }
    }

    public func deleteCatalog(_ id: Catalog.ID) async throws {
        let version = catalogVersions[id] ?? RemoteEditQueue.unknownVersion
        try await enqueue(.deleteCatalog(catalog: RemoteIDs.catalog(id), base: version), seen: version)
    }

    public func setLiked(_ liked: Bool, trackIDs: [Track.ID]) async throws {
        guard !trackIDs.isEmpty else { return }
        try await enqueue(.setLiked(songs: trackIDs.map(RemoteIDs.track), liked: liked), seen: nil)
    }

    /// The playlist's version as last read. A playlist never read gets 0,
    /// which the Mac refuses as stale unless it is that old: the device
    /// then reads it again.
    private func version(of playlist: Playlist.ID) -> Int64 {
        playlistVersions[playlist] ?? 0
    }

    // MARK: - Sending edits

    private func enqueue(_ kind: RemoteEdit.Kind, seen: Int64?) async throws {
        guard let edits, editsAllowed else { throw RemoteError.readOnly }
        await edits.enqueue(RemoteEdit(kind), seen: seen)
        Task { await self.sendPendingEdits() }
    }

    /// Sends what is waiting, if the Mac takes it, and reports the outcome
    /// to `onEditsSent`. Call it when the Mac answers again after being
    /// away. Returns soon when nothing is waiting.
    public func sendPendingEdits() async {
        // One send at a time. One under way is waited for, then this one
        // goes, for an edit queued after that one had looked.
        await settled()
        let task = Task { await self.send() }
        sending = task
        let outcome = await task.value
        if sending == task { sending = nil }
        // Told once the send is over, so a handler that reads the library
        // again doesn't wait on itself.
        if let outcome { await editsSent?(outcome) }
    }

    private var sending: Task<EditOutcome?, Never>?

    private func settled() async {
        while let current = sending {
            _ = await current.value
            if sending == current { sending = nil }
        }
    }

    private func send() async -> EditOutcome? {
        guard let edits, editsAllowed, await edits.count > 0 else { return nil }
        do {
            let report = try await edits.send(using: client)
            guard !report.isEmpty else { return nil }
            for (wire, version) in report.versions {
                if let id = RemoteIDs.uuid(wire, prefix: "pl-") { playlistVersions[id] = version }
                if let id = RemoteIDs.uuid(wire, prefix: "ca-") { catalogVersions[id] = version }
                if let id = RemoteIDs.uuid(wire, prefix: "me-") { memoryVersions[id] = version }
            }
            return .sent(report)
        } catch let error as RemoteError {
            if error == .editsNotAllowed { editsAllowed = false }
            return .failed(error)
        } catch {
            // Cancellation: the edits wait for the next send.
            return nil
        }
    }
}

// MARK: - Lyrics

extension RemoteLibraryStore: LyricsStore {
    /// The lyrics kept beside the song's file on the Mac. None from a Mac too
    /// old to share lyrics.
    public func lyrics(for trackID: Track.ID) async throws -> Lyrics? {
        let remote: RemoteLyrics?
        do {
            remote = try await client.lyrics(songID: RemoteIDs.track(trackID))
        } catch RemoteError.newerServerNeeded {
            return nil
        }
        return remote?.lyrics
    }
}

extension RemoteError {
    /// The Mac is not there to ask, as opposed to answering no. These are
    /// the failures a cached answer may stand in for.
    var isAbsence: Bool {
        switch self {
        case .offline, .unreachable, .busy: true
        default: false
        }
    }
}

// MARK: - Album histories

extension RemoteLibraryStore: AlbumHistoryStore {
    /// The history kept in the album's folder on the Mac. None from a Mac
    /// too old to share histories.
    public func albumHistory(for key: Album.Key) async throws -> AlbumHistory? {
        let id = key.stableID
        let remote: RemoteAlbumHistory?
        do {
            remote = try await Self.fallingBack { source in
                try await self.client.albumHistory(id: id, source: source)
            }
        } catch RemoteError.newerServerNeeded {
            return nil
        }
        guard let remote else { return nil }
        let changed = (try? Date(remote.changed, strategy: .iso8601)) ?? .distantPast
        return AlbumHistory(text: remote.text, updatedAt: changed)
    }
}
