import Testing
import Foundation
import CadenceCore
import CadenceLibrary
@testable import CadenceServer
@testable import CadenceRemote

/// A device the Mac lets edit, with a store that queues its edits.
private struct Editor {
    let client: RemoteLibraryClient
    let store: RemoteLibraryStore
    let queue: RemoteEditQueue
    let outcomes = Outcomes()

    /// - Parameters:
    ///   - allowed: Whether the Mac's Can Edit switch is on for the device.
    ///   - client: An existing pairing, to share a queue across stores.
    init(_ server: LiveServer, allowed: Bool = true, client: RemoteLibraryClient? = nil,
         queue: RemoteEditQueue = RemoteEditQueue(file: nil)) async throws {
        let paired: RemoteLibraryClient
        if let client { paired = client } else { paired = try await server.pair() }
        let client = paired
        let device = try #require(UUID(uuidString: client.credentials.deviceID))
        try await server.devices.setCanEdit(allowed, for: device)
        self.client = client
        self.queue = queue
        store = RemoteLibraryStore(client: client, edits: queue)
        await store.setEditsAllowed(true)
        let outcomes = outcomes
        await store.onEditsSent { outcomes.append($0) }
        // What the app reads first, and edits are made against.
        _ = try await store.allTracks()
        _ = try await store.playlists()
    }

    /// Sends what is waiting and returns once the Mac has answered.
    func send() async { await store.sendPendingEdits() }
}

private final class Outcomes: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [RemoteLibraryStore.EditOutcome] = []

    func append(_ outcome: RemoteLibraryStore.EditOutcome) {
        lock.withLock { stored.append(outcome) }
    }

    var reports: [RemoteEditQueue.Report] {
        lock.withLock { stored.compactMap { if case .sent(let report) = $0 { report } else { nil } } }
    }

    var failures: [RemoteError] {
        lock.withLock { stored.compactMap { if case .failed(let error) = $0 { error } else { nil } } }
    }
}

/// A client for the paired Mac at an address nothing answers at, as when
/// the Mac is asleep.
private func unreachable(_ client: RemoteLibraryClient) -> RemoteLibraryClient {
    var credentials = client.credentials
    credentials.server.port = 1
    return RemoteLibraryClient(credentials: credentials, timeout: 2)
}

@Suite("Edits from a paired device, end to end", .serialized)
struct RemoteEditTests {

    // MARK: - Whether the Mac takes edits

    @Test("ping says whether the Mac takes this device's edits")
    func status() async throws {
        try await withServer { server in
            let client = try await server.pair()
            #expect(try await client.status().canEdit == false)
            let device = try #require(UUID(uuidString: client.credentials.deviceID))
            try await server.devices.setCanEdit(true, for: device)
            #expect(try await client.status().canEdit == true)
        }
    }

    @Test("A store not told edits are taken refuses them without asking")
    func refusedUntilAllowed() async throws {
        try await withServer { server in
            let store = RemoteLibraryStore(client: try await server.pair(), edits: RemoteEditQueue(file: nil))
            await expectError(.readOnly) { _ = try await store.createPlaylist(named: "New") }
            #expect(await store.canEdit == false)
            #expect(await store.edits?.count == 0)
        }
    }

    @Test("A Mac that turned edits off keeps the edits waiting and says so")
    func notAllowed() async throws {
        try await withServer { server in
            let editor = try await Editor(server, allowed: false)
            let song = try await server.store.allTracks()[0].id
            try await editor.store.setLiked(true, trackIDs: [song])
            await editor.send()
            #expect(editor.outcomes.failures.contains(.editsNotAllowed))
            #expect(await editor.queue.count == 1)
            #expect(await editor.store.canEdit == false)
            #expect(try await server.store.likedTrackIDs().isEmpty)
        }
    }

    // MARK: - Playlists

    @Test("A playlist made, filled and renamed here is made on the Mac, in one go")
    func createFillRename() async throws {
        try await withServer { server in
            let editor = try await Editor(server)
            let songs = try await server.store.allTracks().map(\.id)
            let made = try await editor.store.createPlaylist(named: "Dusk")
            try await editor.store.addTracks(songs, to: made.id)
            try await editor.store.renamePlaylist(made.id, to: "Late Dusk")
            try await editor.store.removeTracks(atOffsets: [0], from: made.id)
            await editor.send()

            let mac = try #require(try await server.store.playlists().first { $0.id == made.id })
            #expect(mac.name == "Late Dusk")
            #expect(mac.trackIDs == [songs[1]])
            #expect(await editor.queue.count == 0)
            #expect(editor.outcomes.reports.flatMap(\.refused).isEmpty)
            // Read back, with nothing waiting, it is the Mac's own.
            let shown = try #require(try await editor.store.playlists().first { $0.id == made.id })
            #expect(shown.name == "Late Dusk")
            #expect(shown.trackIDs == [songs[1]])
        }
    }

    @Test("Edits show at once while the Mac is away, wait on disk, and go when it is back")
    func queuedWhileAway() async throws {
        try await withServer { server in
            let file = server.directory.appendingPathComponent("edits.json")
            let client = try await server.pair()
            let device = try #require(UUID(uuidString: client.credentials.deviceID))
            try await server.devices.setCanEdit(true, for: device)
            let evening = try await server.store.createPlaylist(named: "Evening")
            let songs = try await server.store.allTracks().map(\.id)
            try await server.store.addTracks([songs[0]], to: evening.id)

            // Read while the Mac answered, into the cache; then the Mac goes.
            let cache = RemoteMetadataCache(directory: server.directory.appendingPathComponent("cache"))
            let online = RemoteLibraryClient(credentials: client.credentials, cache: cache)
            _ = try await RemoteLibraryStore(client: online).playlists()
            _ = try await RemoteLibraryStore(client: online).allTracks()
            _ = try await RemoteLibraryStore(client: online).likedTrackIDs()
            var away = client.credentials
            away.server.port = 1
            let offline = RemoteLibraryClient(credentials: away, cache: cache, timeout: 2)
            let store = RemoteLibraryStore(client: offline, edits: RemoteEditQueue(file: file))
            await store.setEditsAllowed(true)
            _ = try await store.allTracks()
            _ = try await store.playlists()

            try await store.addTracks([songs[1]], to: evening.id)
            try await store.renamePlaylist(evening.id, to: "Night")
            try await store.setLiked(true, trackIDs: [songs[1]])
            await store.sendPendingEdits()

            let shown = try #require(try await store.playlists().first { $0.id == evening.id })
            #expect(shown.name == "Night")
            #expect(shown.trackIDs == [songs[0], songs[1]])
            #expect(try await store.likedTrackIDs() == [songs[1]])
            #expect(try await server.store.playlists().first?.name == "Evening")

            // A relaunch, with the Mac back.
            let queue = RemoteEditQueue(file: file)
            #expect(await queue.count == 3)
            let back = try await Editor(server, client: client, queue: queue)
            await back.send()
            let mac = try #require(try await server.store.playlists().first { $0.id == evening.id })
            #expect(mac.name == "Night")
            #expect(mac.trackIDs == [songs[0], songs[1]])
            #expect(try await server.store.likedTrackIDs() == [songs[1]])
            #expect(await queue.count == 0)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test("An edit made against an older playlist is refused, and the Mac's version shows")
    func stale() async throws {
        try await withServer { server in
            let songs = try await server.store.allTracks().map(\.id)
            let evening = try await server.store.createPlaylist(named: "Evening")
            try await server.store.addTracks(songs, to: evening.id)
            let editor = try await Editor(server)

            // Changed on the Mac after the device read it.
            try await Task.sleep(for: .milliseconds(5))
            try await server.store.renamePlaylist(evening.id, to: "Mac's Evening")
            try await editor.store.removeTracks(atOffsets: [0], from: evening.id)
            await editor.send()

            let refused = editor.outcomes.reports.flatMap(\.refused)
            #expect(refused.map(\.answer.status) == [.stale])
            #expect(try await server.store.playlists().first?.trackIDs == songs)
            let shown = try #require(try await editor.store.playlists().first)
            #expect(shown.name == "Mac's Evening")
            #expect(shown.trackIDs == songs)
        }
    }

    @Test("Several edits to one playlist wait together without the later ones going stale")
    func chained() async throws {
        try await withServer { server in
            let songs = try await server.store.allTracks().map(\.id)
            let evening = try await server.store.createPlaylist(named: "Evening")
            try await server.store.addTracks(songs, to: evening.id)
            let editor = try await Editor(server)

            try await editor.store.renamePlaylist(evening.id, to: "Night")
            try await editor.store.moveTracks(fromOffsets: [1], toOffset: 0, in: evening.id)
            try await editor.store.addTracks([songs[0]], to: evening.id)
            try await editor.store.removeTracks(atOffsets: [1], from: evening.id)
            await editor.send()

            #expect(editor.outcomes.reports.flatMap(\.refused).isEmpty)
            let mac = try #require(try await server.store.playlists().first)
            #expect(mac.name == "Night")
            #expect(mac.trackIDs == [songs[1], songs[0]])
        }
    }

    @Test("An edit the Mac applied is not laid on twice while its answer is on the way")
    func notTwice() async throws {
        try await withServer { server in
            let songs = try await server.store.allTracks().map(\.id)
            let evening = try await server.store.createPlaylist(named: "Evening")
            let editor = try await Editor(server)
            // Queued, but kept from sending: the Mac takes it straight from
            // the client, as if the answer had been lost on the way back.
            await editor.store.setEditsAllowed(true)
            let edit = RemoteEdit(.addSongs(playlist: RemoteIDs.playlist(evening.id),
                                            songs: [RemoteIDs.track(songs[0])]))
            let version = try #require(try await editor.client.playlist(id: RemoteIDs.playlist(evening.id)).cadenceVersion)
            await editor.queue.enqueue(edit, seen: version)
            _ = try await editor.client.applyEdits([edit])

            #expect(try await editor.store.playlists().first?.trackIDs == [songs[0]])
            // Sent again: the Mac answers as before and adds nothing.
            await editor.send()
            #expect(try await server.store.playlists().first?.trackIDs == [songs[0]])
            #expect(await editor.queue.count == 0)
        }
    }

    @Test("Folders: made, filed into, renamed and deleted")
    func folders() async throws {
        try await withServer { server in
            let evening = try await server.store.createPlaylist(named: "Evening")
            let editor = try await Editor(server)
            let folder = try await editor.store.createPlaylistFolder(named: "Moods")
            try await editor.store.movePlaylist(evening.id, toFolder: folder.id)
            try await editor.store.renamePlaylistFolder(folder.id, to: "Feelings")
            #expect(try await editor.store.playlistFolders().map(\.name) == ["Feelings"])
            await editor.send()
            #expect(try await server.store.playlistFolders().map(\.name) == ["Feelings"])
            #expect(try await server.store.playlists().first?.folderID == folder.id)

            try await editor.store.deletePlaylistFolder(folder.id)
            #expect(try await editor.store.playlists().first?.folderID == nil)
            await editor.send()
            #expect(try await server.store.playlistFolders().isEmpty)
            #expect(try await server.store.playlists().map(\.id) == [evening.id])
        }
    }

    // MARK: - Likes, catalogs, memories

    @Test("Likes and unlikes")
    func likes() async throws {
        try await withServer { server in
            let songs = try await server.store.allTracks().map(\.id)
            let editor = try await Editor(server)
            try await editor.store.setLiked(true, trackIDs: songs)
            try await editor.store.setLiked(false, trackIDs: [songs[0]])
            #expect(try await editor.store.likedTrackIDs() == [songs[1]])
            await editor.send()
            #expect(try await server.store.likedTrackIDs() == [songs[1]])
        }
    }

    @Test("Catalogs: made with rules, read back with them, changed and deleted")
    func catalogs() async throws {
        try await withServer { server in
            let evening = try await server.store.createPlaylist(named: "Evening")
            let editor = try await Editor(server)
            let catalog = Catalog(name: "Ambient", definition: .init(match: .any, rules: [
                CatalogRule(field: .genre, op: .is, text: "Ambient"),
                CatalogRule(field: .playlist, op: .is, text: evening.id.uuidString),
            ], sort: .yearNewest))
            try await editor.store.saveCatalog(catalog)
            #expect(try await editor.store.sharedCatalogs()?.map(\.catalog.name) == ["Ambient"])
            await editor.send()

            let mac = try #require(try await server.store.catalogs().first)
            #expect(mac.id == catalog.id)
            #expect(mac.definition.match == .any)
            #expect(mac.definition.sort == .yearNewest)
            #expect(mac.definition.rules.map(\.field) == [.genre, .playlist])
            #expect(mac.definition.rules.last?.playlistID == evening.id)

            // Read back from the Mac, rules included, and changed.
            let shared = try #require(try await editor.store.sharedCatalogs()?.first)
            #expect(shared.catalog.definition.rules.map(\.text) == ["Ambient", evening.id.uuidString])
            #expect(shared.albumKeys.count == 1)
            var changed = shared.catalog
            changed.name = "Quiet"
            try await editor.store.saveCatalog(changed)
            await editor.send()
            #expect(try await server.store.catalogs().first?.name == "Quiet")

            _ = try await editor.store.sharedCatalogs()
            try await editor.store.deleteCatalog(catalog.id)
            #expect(try await editor.store.sharedCatalogs()?.isEmpty == true)
            await editor.send()
            #expect(try await server.store.catalogs().isEmpty)
            #expect(editor.outcomes.reports.flatMap(\.refused).isEmpty)
        }
    }

    @Test("Memories: about an album and a song, changed and deleted")
    func memories() async throws {
        try await withServer { server in
            let tracks = try await server.store.allTracks()
            let editor = try await Editor(server)
            let album = Memory(subject: .album(tracks[0].albumKey), text: "Bought in Bergen")
            let song = Memory(subject: Memory.Subject(track: tracks[1]), text: "First dance")
            try await editor.store.saveMemory(album)
            try await editor.store.saveMemory(song)
            #expect(Set(try await editor.store.memories().map(\.text)) == ["Bought in Bergen", "First dance"])
            await editor.send()

            let mac = try await server.store.memories()
            #expect(Set(mac.map(\.id)) == [album.id, song.id])
            #expect(mac.first { $0.id == song.id }?.subject == song.subject)
            #expect(mac.first { $0.id == album.id }?.subject == album.subject)

            let read = try await editor.store.memories()
            #expect(Set(read.map(\.subject)) == [album.subject, song.subject])
            var edited = try #require(read.first { $0.id == album.id })
            edited.text = "Bought in Oslo"
            try await editor.store.saveMemory(edited)
            try await editor.store.deleteMemory(song.id)
            await editor.send()
            #expect(try await server.store.memories().map(\.text) == ["Bought in Oslo"])
            #expect(editor.outcomes.reports.flatMap(\.refused).isEmpty)
        }
    }

    // MARK: - The queue

    @Test("The queue says how many edits wait, now and as it changes")
    func counts() async {
        let queue = RemoteEditQueue(file: nil)
        var counts = await queue.counts().makeAsyncIterator()
        #expect(await counts.next() == 0)
        await queue.enqueue(RemoteEdit(.setLiked(songs: ["tr-a"], liked: true)), seen: nil)
        #expect(await counts.next() == 1)
        await queue.enqueue(RemoteEdit(.setLiked(songs: ["tr-b"], liked: true)), seen: nil)
        #expect(await counts.next() == 2)
        await queue.discardAll()
        #expect(await counts.next() == 0)
    }

    @Test("The queue survives being read back from its file, edit for edit")
    func queueFile() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-edits-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let edits: [RemoteEdit] = [
            RemoteEdit(.setLiked(songs: ["tr-a"], liked: true)),
            RemoteEdit(.createPlaylist(playlist: "pl-a", name: "A", folder: "pf-a")),
            RemoteEdit(.renamePlaylist(playlist: "pl-a", name: "B", base: 3)),
            RemoteEdit(.deletePlaylist(playlist: "pl-a", base: 3)),
            RemoteEdit(.movePlaylist(playlist: "pl-a", folder: nil)),
            RemoteEdit(.addSongs(playlist: "pl-a", songs: ["tr-a"])),
            RemoteEdit(.removeSongs(playlist: "pl-a", positions: [0, 2], base: 4)),
            RemoteEdit(.moveSongs(playlist: "pl-a", positions: [1], to: 0, base: 5)),
            RemoteEdit(.createFolder(folder: "pf-a", name: "F")),
            RemoteEdit(.renameFolder(folder: "pf-a", name: "G")),
            RemoteEdit(.deleteFolder(folder: "pf-a")),
            RemoteEdit(.saveCatalog(catalog: "ca-a", name: "C", rules: RemoteCatalogRules(
                match: "all", sort: "artist", rules: [.init(field: "year", op: "between", number: 1970, upperNumber: 1979)]),
                base: nil)),
            RemoteEdit(.deleteCatalog(catalog: "ca-a", base: 6)),
            RemoteEdit(.saveMemory(memory: "me-a", text: "T", album: "al-a", song: nil, base: nil)),
            RemoteEdit(.saveMemory(memory: "me-a", text: "U", album: nil, song: nil, base: 7)),
            RemoteEdit(.deleteMemory(memory: "me-a", base: 8)),
        ]
        let queue = RemoteEditQueue(file: file)
        for edit in edits { await queue.enqueue(edit, seen: edit.base) }
        let reread = await RemoteEditQueue(file: file).pending
        #expect(reread.map(\.edit) == edits)
        #expect(reread.map(\.seen) == edits.map(\.base))
        await queue.discardAll()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
