import Testing
import Foundation
import CadenceCore
import CadenceLibrary
@testable import CadenceServer

private func track(_ title: String, album: String = "Sound of the Slow Hours") -> Track {
    Track(url: URL(fileURLWithPath: "/music/\(album)/\(title).flac"),
          title: title, artist: "Vera Lindqvist", albumTitle: album, year: 2023, duration: 200)
}

private func wire(_ prefix: String, _ id: UUID) -> String { prefix + id.uuidString.lowercased() }

/// The changes the server reported, in order.
private final class Changes: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(LibraryChange, PairedDevice.ID)] = []
    var all: [(LibraryChange, PairedDevice.ID)] { lock.withLock { stored } }
    func append(_ change: LibraryChange, _ device: PairedDevice.ID) {
        lock.withLock { stored.append((change, device)) }
    }
}

/// Three songs, a playlist holding two of them, and a server whose one
/// device may edit unless the test says otherwise.
private struct Fixture {
    let library: TestLibrary
    let server: LibraryServer
    let device = UUID()
    let tracks: [Track]
    let evening: Playlist
    let changes = Changes()

    init(canEdit: Bool = true) async throws {
        tracks = [track("Morning Static"), track("Slow Hours"), track("First Light", album: "Early Works")]
        library = try await TestLibrary(tracks)
        evening = try await library.store.createPlaylist(named: "Evening")
        try await library.store.addTracks([tracks[0].id, tracks[1].id], to: evening.id)
        let changes = changes
        server = LibraryServer(
            configuration: .init(serverVersion: "9.8.7"),
            authenticator: FixedKeyAuthenticator(key: TestLibrary.key, deviceID: device, canEdit: canEdit),
            library: library.store, artwork: library.artwork,
            onChange: { change, device in changes.append(change, device) })
    }

    var store: SQLiteLibraryStore { library.store }

    func song(_ index: Int) -> String { wire("tr-", tracks[index].id) }

    /// The playlist's version, as `getPlaylist` would send it.
    func version(_ id: Playlist.ID) async throws -> Int {
        let playlist = try #require(try await store.playlists().first { $0.id == id })
        return Int(EditVersion.of(playlist.updatedAt))
    }

    func post(_ body: Data, path: String = "/rest/applyCadenceEdits",
              contentType: String = "application/json", key: String? = TestLibrary.key) async -> HTTPResponse {
        await server.respond(to: HTTPRequest(
            method: .post, path: path,
            query: key.map { [(name: "apiKey", value: $0)] } ?? [],
            headers: ["content-type": contentType], body: body))
    }

    /// Sends edits, each given an id unless it has one, and returns the
    /// answers in order.
    @discardableResult
    func send(_ edits: [[String: Any]]) async throws -> [[String: Any]] {
        let withIDs = edits.map { edit -> [String: Any] in
            var edit = edit
            if edit["id"] == nil { edit["id"] = UUID().uuidString.lowercased() }
            return edit
        }
        let response = await post(try JSONSerialization.data(withJSONObject: ["edits": withIDs]))
        #expect(response.isOK, "\(response.text)")
        return response.object("cadenceEdits")["edit"] as? [[String: Any]] ?? []
    }

    func get(_ endpoint: String, _ query: [(String, String)] = []) async -> HTTPResponse {
        await server.respond(to: HTTPRequest(
            method: .get, path: "/rest/\(endpoint)",
            query: (query + [("apiKey", TestLibrary.key)]).map { (name: $0.0, value: $0.1) }))
    }
}

private func status(_ answer: [String: Any]?) -> String? { answer?["status"] as? String }

@Suite("Edits from paired devices")
struct EditEndpointTests {

    // MARK: - Who and how

    @Test("A device not allowed to edit is refused, and nothing changes")
    func notAllowed() async throws {
        let fixture = try await Fixture(canEdit: false)
        let body = try JSONSerialization.data(withJSONObject: ["edits": [[
            "id": UUID().uuidString.lowercased(), "kind": "setLiked",
            "songs": [fixture.song(0)], "liked": true,
        ]]])
        let response = await fixture.post(body)
        #expect(response.errorCode == 50)
        #expect(try await fixture.store.likedTrackIDs().isEmpty)
        #expect(fixture.changes.all.isEmpty)
    }

    @Test("ping tells a device whether this Mac takes its edits")
    func pingSaysWhetherEditsAreAllowed() async throws {
        let allowed = try await Fixture().get("ping")
        #expect(allowed.isOK)
        #expect(allowed.envelope["cadenceCanEdit"] as? Bool == true)
        #expect(allowed.envelope["cadenceLibraryRevision"] != nil)

        let refused = try await Fixture(canEdit: false).get("ping")
        #expect(refused.envelope["cadenceCanEdit"] as? Bool == false)
    }

    @Test("Without a key, nothing is looked at")
    func noKey() async throws {
        let fixture = try await Fixture()
        let response = await fixture.post(Data("{}".utf8), key: nil)
        #expect(response.errorCode == 44)
    }

    @Test("Edits are POST, JSON, to that path only")
    func methodAndType() async throws {
        let fixture = try await Fixture()
        #expect(await fixture.get("applyCadenceEdits").status == .methodNotAllowed)
        #expect(await fixture.get("applyCadenceEdits.view").status == .methodNotAllowed)
        #expect(await fixture.post(Data("{}".utf8), contentType: "text/plain").status == .unsupportedMediaType)
        #expect(await fixture.post(Data("{}".utf8), contentType: "application/x-www-form-urlencoded")
                .status == .unsupportedMediaType)
        // A POST to any read endpoint is still refused.
        #expect(await fixture.post(Data("{}".utf8), path: "/rest/getPlaylists").status == .methodNotAllowed)
        #expect(await fixture.post(Data("{}".utf8), path: "/rest/applyCadenceEdits.view")
                .status == .methodNotAllowed)
    }

    @Test("A body that is not a batch of edits with ids is refused whole", arguments: [
        "", "[]", "{}", "{\"edits\": []}", "{\"edits\": {}}", "{\"edits\": [1]}",
        "{\"edits\": [{\"kind\": \"setLiked\"}]}",
        "{\"edits\": [{\"id\": \"not-a-uuid\", \"kind\": \"setLiked\"}]}",
        "{\"edits\": [{\"id\": \"5F0B6A44-3E58-4C1B-9A0E-2A7F4F6D1C11\", \"kind\": \"setLiked\"}]}",
        "{\"edits\": [], \"more\": 1}",
    ])
    func malformed(body: String) async throws {
        let fixture = try await Fixture()
        let response = await fixture.post(Data(body.utf8))
        #expect(response.errorCode == 10)
    }

    @Test("Two edits with one id, or more than a batch holds, are refused whole")
    func batchShape() async throws {
        let fixture = try await Fixture()
        let id = UUID().uuidString.lowercased()
        let twice = try JSONSerialization.data(withJSONObject: ["edits": [
            ["id": id, "kind": "setLiked", "songs": [fixture.song(0)], "liked": true],
            ["id": id, "kind": "setLiked", "songs": [fixture.song(1)], "liked": true],
        ]])
        #expect(await fixture.post(twice).errorCode == 10)

        let many = (0...LibraryEditor.maximumEdits).map { _ in
            ["id": UUID().uuidString.lowercased(), "kind": "setLiked",
             "songs": [fixture.song(0)], "liked": true] as [String: Any]
        }
        #expect(await fixture.post(try JSONSerialization.data(withJSONObject: ["edits": many])).errorCode == 10)
        #expect(try await fixture.store.likedTrackIDs().isEmpty)
    }

    @Test("An unknown kind or field is refused for that edit, and the rest go ahead")
    func refusedEditDoesNotStopTheBatch() async throws {
        let fixture = try await Fixture()
        let answers = try await fixture.send([
            ["kind": "setLiked", "songs": [fixture.song(0)], "liked": true],
            ["kind": "dropDatabase"],
            ["kind": "setLiked", "songs": [fixture.song(1)], "liked": true, "extra": 1],
            ["kind": "setLiked", "songs": [fixture.song(2)], "liked": true],
        ])
        #expect(answers.map(status) == ["applied", "invalid", "invalid", "applied"])
        #expect(Set(try await fixture.store.likedTrackIDs())
                == [fixture.tracks[0].id, fixture.tracks[2].id])
    }

    // MARK: - Each edit once

    @Test("An edit sent again gets the same answer and is not made twice")
    func replay() async throws {
        let fixture = try await Fixture()
        let edit: [String: Any] = ["id": UUID().uuidString.lowercased(), "kind": "addSongs",
                                   "playlist": wire("pl-", fixture.evening.id), "songs": [fixture.song(2)]]
        let first = try await fixture.send([edit])
        let again = try await fixture.send([edit])
        #expect(status(first.first) == "applied")
        #expect(again.first?["status"] as? String == "applied")
        #expect(again.first?["version"] as? Int == first.first?["version"] as? Int)
        let playlist = try #require(try await fixture.store.playlists().first { $0.id == fixture.evening.id })
        #expect(playlist.trackIDs == [fixture.tracks[0].id, fixture.tracks[1].id, fixture.tracks[2].id])
        // The replay changed nothing, so the window hears of one change.
        #expect(fixture.changes.all.count == 1)
    }

    @Test("Another device's edit with the same id is its own")
    func idsArePerDevice() async throws {
        let library = try await TestLibrary([track("Morning Static")])
        let id = UUID()
        try await library.store.recordAppliedEdit(device: UUID(), id: id, answer: "{}", at: Date())
        #expect(try await library.store.appliedEditAnswer(device: UUID(), id: id) == nil)
    }

    // MARK: - Playlists

    @Test("A playlist made on a device keeps the device's id, and later edits can name it")
    func createThenAdd() async throws {
        let fixture = try await Fixture()
        let id = UUID()
        let folder = UUID()
        let answers = try await fixture.send([
            ["kind": "createFolder", "folder": wire("pf-", folder), "name": "Drives"],
            ["kind": "createPlaylist", "playlist": wire("pl-", id), "name": "Late night",
             "folder": wire("pf-", folder)],
            ["kind": "addSongs", "playlist": wire("pl-", id), "songs": [fixture.song(2), fixture.song(0)]],
        ])
        #expect(answers.map(status) == ["applied", "applied", "applied"])
        let made = try #require(try await fixture.store.playlists().first { $0.id == id })
        #expect(made.name == "Late night")
        #expect(made.folderID == folder)
        #expect(made.trackIDs == [fixture.tracks[2].id, fixture.tracks[0].id])
        #expect(answers.last?["version"] as? Int == Int(EditVersion.of(made.updatedAt)))

        // One notice for the batch, with every part it touched.
        let change = try #require(fixture.changes.all.first)
        #expect(fixture.changes.all.count == 1)
        #expect(change.0.parts == [.playlists, .folders])
        #expect(change.0.summary == "Made 3 changes")
        #expect(change.1 == fixture.device)
    }

    @Test("A playlist whose folder was deleted meanwhile is made at the top level")
    func createInMissingFolder() async throws {
        let fixture = try await Fixture()
        let id = UUID()
        let answers = try await fixture.send([
            ["kind": "createPlaylist", "playlist": wire("pl-", id), "name": "Late night",
             "folder": wire("pf-", UUID())],
        ])
        #expect(status(answers.first) == "applied")
        #expect(try await fixture.store.playlists().first { $0.id == id }?.folderID == nil)
    }

    @Test("An id already in use cannot be used to make a playlist")
    func createTaken() async throws {
        let fixture = try await Fixture()
        let answers = try await fixture.send([
            ["kind": "createPlaylist", "playlist": wire("pl-", fixture.evening.id), "name": "Again"],
        ])
        #expect(status(answers.first) == "invalid")
        #expect(try await fixture.store.playlists().count == 1)
    }

    @Test("Removing and moving songs need the version the device saw")
    func positionsNeedVersion() async throws {
        let fixture = try await Fixture()
        let playlist = wire("pl-", fixture.evening.id)
        let version = try await fixture.version(fixture.evening.id)

        let missing = try await fixture.send([["kind": "removeSongs", "playlist": playlist, "positions": [0]]])
        #expect(status(missing.first) == "invalid")

        let moved = try await fixture.send([
            ["kind": "moveSongs", "playlist": playlist, "positions": [1], "to": 0, "base": version],
        ])
        #expect(status(moved.first) == "applied")
        let after = try #require(moved.first?["version"] as? Int)
        #expect(try await fixture.store.playlists()[0].trackIDs == [fixture.tracks[1].id, fixture.tracks[0].id])

        // Against the version before the move: the positions mean something
        // else now, so the edit is refused and the current version sent.
        let stale = try await fixture.send([
            ["kind": "removeSongs", "playlist": playlist, "positions": [0], "base": version],
        ])
        #expect(status(stale.first) == "stale")
        #expect(stale.first?["version"] as? Int == after)
        #expect(try await fixture.store.playlists()[0].trackIDs.count == 2)

        let removed = try await fixture.send([
            ["kind": "removeSongs", "playlist": playlist, "positions": [0], "base": after],
        ])
        #expect(status(removed.first) == "applied")
        #expect(try await fixture.store.playlists()[0].trackIDs == [fixture.tracks[0].id])
    }

    @Test("A position the playlist doesn't have is refused")
    func badPosition() async throws {
        let fixture = try await Fixture()
        let answers = try await fixture.send([
            ["kind": "removeSongs", "playlist": wire("pl-", fixture.evening.id), "positions": [5],
             "base": try await fixture.version(fixture.evening.id)],
        ])
        #expect(status(answers.first) == "invalid")
    }

    @Test("Rename and delete are refused when stale, and made when not")
    func renameAndDelete() async throws {
        let fixture = try await Fixture()
        let playlist = wire("pl-", fixture.evening.id)
        let version = try await fixture.version(fixture.evening.id)
        try await Task.sleep(for: .milliseconds(5))
        try await fixture.store.addTracks([fixture.tracks[2].id], to: fixture.evening.id)

        let stale = try await fixture.send([
            ["kind": "renamePlaylist", "playlist": playlist, "name": "Dusk", "base": version],
            ["kind": "deletePlaylist", "playlist": playlist, "base": version],
        ])
        #expect(stale.map(status) == ["stale", "stale"])
        #expect(try await fixture.store.playlists()[0].name == "Evening")

        let current = try await fixture.version(fixture.evening.id)
        let renamed = try await fixture.send([
            ["kind": "renamePlaylist", "playlist": playlist, "name": "Dusk", "base": current],
        ])
        #expect(status(renamed.first) == "applied")
        #expect(try await fixture.store.playlists()[0].name == "Dusk")

        let deleted = try await fixture.send([
            ["kind": "deletePlaylist", "playlist": playlist,
             "base": try #require(renamed.first?["version"] as? Int)],
        ])
        #expect(status(deleted.first) == "applied")
        #expect(try await fixture.store.playlists().isEmpty)

        let gone = try await fixture.send([
            ["kind": "addSongs", "playlist": playlist, "songs": [fixture.song(0)]],
        ])
        #expect(status(gone.first) == "notFound")
    }

    @Test("Names follow the same rules as an agent's")
    func names() async throws {
        let fixture = try await Fixture()
        let answers = try await fixture.send([
            ["kind": "createPlaylist", "playlist": wire("pl-", UUID()), "name": "   "],
            ["kind": "createPlaylist", "playlist": wire("pl-", UUID()), "name": String(repeating: "n", count: 201)],
            ["kind": "createPlaylist", "playlist": wire("pl-", UUID()), "name": "Tab\tbed"],
        ])
        #expect(answers.map(status) == ["invalid", "invalid", "applied"])
        #expect(try await fixture.store.playlists().map(\.name).contains("Tabbed"))
    }

    @Test("Ids of the wrong kind are refused, not looked up")
    func wrongKindOfID() async throws {
        let fixture = try await Fixture()
        let answers = try await fixture.send([
            ["kind": "addSongs", "playlist": wire("ca-", fixture.evening.id), "songs": [fixture.song(0)]],
            ["kind": "addSongs", "playlist": wire("pl-", fixture.evening.id), "songs": ["pl-nope"]],
            ["kind": "addSongs", "playlist": "PL-" + fixture.evening.id.uuidString, "songs": [fixture.song(0)]],
        ])
        #expect(answers.map(status) == ["invalid", "invalid", "invalid"])
    }

    @Test("Folders: rename, file a playlist, delete")
    func folders() async throws {
        let fixture = try await Fixture()
        let folder = UUID()
        let answers = try await fixture.send([
            ["kind": "createFolder", "folder": wire("pf-", folder), "name": "Drives"],
            ["kind": "renameFolder", "folder": wire("pf-", folder), "name": "Long drives"],
            ["kind": "movePlaylist", "playlist": wire("pl-", fixture.evening.id), "folder": wire("pf-", folder)],
        ])
        #expect(answers.map(status) == ["applied", "applied", "applied"])
        #expect(try await fixture.store.playlistFolders().map(\.name) == ["Long drives"])
        #expect(try await fixture.store.playlists()[0].folderID == folder)

        let out = try await fixture.send([
            ["kind": "movePlaylist", "playlist": wire("pl-", fixture.evening.id)],
            ["kind": "deleteFolder", "folder": wire("pf-", folder)],
            ["kind": "renameFolder", "folder": wire("pf-", folder), "name": "Again"],
        ])
        #expect(out.map(status) == ["applied", "applied", "notFound"])
        #expect(try await fixture.store.playlists()[0].folderID == nil)
        #expect(try await fixture.store.playlistFolders().isEmpty)
    }

    // MARK: - Likes

    @Test("Liking and unliking, with songs that left the library skipped")
    func likes() async throws {
        let fixture = try await Fixture()
        let answers = try await fixture.send([
            ["kind": "setLiked", "songs": [fixture.song(0), wire("tr-", UUID())], "liked": true],
        ])
        #expect(status(answers.first) == "applied")
        #expect(try await fixture.store.likedTrackIDs() == [fixture.tracks[0].id])
        #expect(fixture.changes.all.first?.0.parts == [.likes])
        #expect(fixture.changes.all.first?.0.summary == "Liked 2 tracks")

        try await fixture.send([["kind": "setLiked", "songs": [fixture.song(0)], "liked": false]])
        #expect(try await fixture.store.likedTrackIDs().isEmpty)

        let missing = try await fixture.send([["kind": "setLiked", "songs": [fixture.song(0)]]])
        #expect(status(missing.first) == "invalid")
    }

    // MARK: - Memories

    @Test("Memories: made on an album or a song, changed against a version, deleted")
    func memories() async throws {
        let fixture = try await Fixture()
        let onAlbum = UUID()
        let onSong = UUID()
        let made = try await fixture.send([
            ["kind": "saveMemory", "memory": wire("me-", onAlbum), "text": "Bought in Oslo",
             "album": fixture.tracks[0].albumKey.stableID],
            ["kind": "saveMemory", "memory": wire("me-", onSong), "text": "  Rain on the roof  ",
             "song": fixture.song(2)],
        ])
        #expect(made.map(status) == ["applied", "applied"])
        let stored = try await fixture.store.memories()
        #expect(Set(stored.map(\.id)) == [onAlbum, onSong])
        #expect(stored.first { $0.id == onSong }?.text == "Rain on the roof")
        #expect(stored.first { $0.id == onSong }?.subject == .init(track: fixture.tracks[2]))

        // They are shared now.
        let listed = await fixture.get("getCadenceMemories")
        let items = listed.object("cadenceMemories")["memory"] as? [[String: Any]] ?? []
        #expect(Set(items.compactMap { $0["id"] as? String })
                == [wire("me-", onAlbum), wire("me-", onSong)])
        let song = try #require(items.first { $0["id"] as? String == wire("me-", onSong) })
        #expect(song["songTitle"] as? String == "First Light")
        #expect(song["albumId"] as? String == fixture.tracks[2].albumKey.stableID)
        #expect(song["cadenceVersion"] as? Int == made[1]["version"] as? Int)

        let version = try #require(made[0]["version"] as? Int)
        let changed = try await fixture.send([
            ["kind": "saveMemory", "memory": wire("me-", onAlbum), "text": "Bought in Bergen", "base": version],
        ])
        #expect(status(changed.first) == "applied")
        let stale = try await fixture.send([
            ["kind": "saveMemory", "memory": wire("me-", onAlbum), "text": "Bought in Oslo", "base": version],
            ["kind": "deleteMemory", "memory": wire("me-", onAlbum), "base": version],
        ])
        #expect(stale.map(status) == ["stale", "stale"])
        #expect(try await fixture.store.memories().first { $0.id == onAlbum }?.text == "Bought in Bergen")

        let deleted = try await fixture.send([
            ["kind": "deleteMemory", "memory": wire("me-", onAlbum),
             "base": try #require(changed.first?["version"] as? Int)],
        ])
        #expect(status(deleted.first) == "applied")
        #expect(try await fixture.store.memories().map(\.id) == [onSong])
    }

    @Test("A memory's text and subject follow the rules")
    func memoryRules() async throws {
        let fixture = try await Fixture()
        let answers = try await fixture.send([
            ["kind": "saveMemory", "memory": wire("me-", UUID()), "text": String(repeating: "a", count: 501),
             "album": fixture.tracks[0].albumKey.stableID],
            ["kind": "saveMemory", "memory": wire("me-", UUID()), "text": "Both",
             "album": fixture.tracks[0].albumKey.stableID, "song": fixture.song(0)],
            ["kind": "saveMemory", "memory": wire("me-", UUID()), "text": "Neither"],
            ["kind": "saveMemory", "memory": wire("me-", UUID()), "text": "Gone", "album": "no-such-album"],
            ["kind": "saveMemory", "memory": wire("me-", UUID()), "text": "Changed", "base": 1],
        ])
        #expect(answers.map(status) == ["invalid", "invalid", "invalid", "notFound", "notFound"])
        #expect(try await fixture.store.memories().isEmpty)
    }

    // MARK: - Catalogs

    @Test("Catalogs: made with a playlist rule by wire id, read back with their rules, changed, deleted")
    func catalogs() async throws {
        let fixture = try await Fixture()
        let id = UUID()
        let rules: [String: Any] = [
            "match": "any", "sort": "yearNewest",
            "rules": [
                ["field": "playlist", "op": "is", "text": wire("pl-", fixture.evening.id)],
                ["field": "year", "op": "after", "number": 2020],
            ],
        ]
        let made = try await fixture.send([
            ["kind": "saveCatalog", "catalog": wire("ca-", id), "name": "Evenings", "rules": rules],
        ])
        #expect(status(made.first) == "applied")
        let catalog = try #require(try await fixture.store.catalogs().first)
        #expect(catalog.id == id)
        #expect(catalog.definition.match == .any)
        #expect(catalog.definition.rules.first?.playlistID == fixture.evening.id)

        // The rules come back as they were sent, with the playlist by wire id.
        let read = await fixture.get("getCadenceCatalog", [("id", wire("ca-", id))])
        let item = read.object("cadenceCatalog")
        #expect(item["cadenceVersion"] as? Int == made.first?["version"] as? Int)
        let sent = try #require(item["cadenceRules"] as? [String: Any])
        #expect(sent["match"] as? String == "any")
        #expect(sent["sort"] as? String == "yearNewest")
        let sentRules = try #require(sent["rules"] as? [[String: Any]])
        #expect(sentRules.first?["text"] as? String == wire("pl-", fixture.evening.id))
        #expect(sentRules.last?["number"] as? Int == 2020)
        // Not in the list, which has no use for them.
        let list = await fixture.get("getCadenceCatalogs")
        #expect((list.object("cadenceCatalogs")["catalog"] as? [[String: Any]])?.first?["cadenceRules"] == nil)

        let version = try #require(made.first?["version"] as? Int)
        let again = try await fixture.send([
            ["kind": "saveCatalog", "catalog": wire("ca-", id), "name": "Twice", "rules": rules],
        ])
        // Made already: the device didn't know, so it hears the version now.
        #expect(status(again.first) == "stale")

        let changed = try await fixture.send([
            ["kind": "saveCatalog", "catalog": wire("ca-", id), "name": "Late evenings", "rules": rules,
             "base": version],
        ])
        #expect(status(changed.first) == "applied")
        #expect(try await fixture.store.catalogs().first?.name == "Late evenings")
        #expect(try await fixture.store.catalogs().first?.createdAt == catalog.createdAt)

        let deleted = try await fixture.send([
            ["kind": "deleteCatalog", "catalog": wire("ca-", id), "base": version],
            ["kind": "deleteCatalog", "catalog": wire("ca-", id),
             "base": try #require(changed.first?["version"] as? Int)],
        ])
        #expect(deleted.map(status) == ["stale", "applied"])
        #expect(try await fixture.store.catalogs().isEmpty)
    }

    @Test("Catalog rules are checked as an agent's are")
    func catalogRules() async throws {
        let fixture = try await Fixture()
        func save(_ rules: Any) async throws -> String? {
            status(try await fixture.send([
                ["kind": "saveCatalog", "catalog": wire("ca-", UUID()), "name": "C", "rules": rules],
            ]).first)
        }
        #expect(try await save(["rules": []]) == "invalid")
        #expect(try await save(["rules": [["field": "colour", "op": "is", "text": "red"]]]) == "invalid")
        #expect(try await save(["rules": [["field": "year", "op": "after"]]]) == "invalid")
        #expect(try await save(["rules": [["field": "playlist", "op": "is",
                                           "text": fixture.evening.id.uuidString]]]) == "invalid")
        #expect(try await save(["rules": [["field": "playlist", "op": "is",
                                           "text": wire("pl-", UUID())]]]) == "invalid")
        #expect(try await save(["rules": [["field": "label", "op": "is", "text": "ECM"]]]) == "applied")
    }

    // MARK: - Versions on the wire

    @Test("Playlists carry the version an edit is made against")
    func playlistVersions() async throws {
        let fixture = try await Fixture()
        let version = try await fixture.version(fixture.evening.id)
        let list = await fixture.get("getPlaylists")
        let item = (list.object("playlists")["playlist"] as? [[String: Any]])?.first
        #expect(item?["cadenceVersion"] as? Int == version)
        let one = await fixture.get("getPlaylist", [("id", wire("pl-", fixture.evening.id))])
        #expect(one.object("playlist")["cadenceVersion"] as? Int == version)
    }

    // MARK: - Fuzz

    /// The edit route reads JSON from the network, so mutated bodies must
    /// always get an envelope back, never a crash or a 500.
    @Test("Mutated edit bodies always get an answer")
    func fuzzBodies() async throws {
        let fixture = try await Fixture()
        let seed = try JSONSerialization.data(withJSONObject: ["edits": [
            ["id": UUID().uuidString.lowercased(), "kind": "moveSongs",
             "playlist": wire("pl-", fixture.evening.id), "positions": [1, 0], "to": 0, "base": 1],
            ["id": UUID().uuidString.lowercased(), "kind": "saveCatalog", "catalog": wire("ca-", UUID()),
             "name": "C", "rules": ["rules": [["field": "year", "op": "between", "number": 1, "upperNumber": 2]]]],
        ]], options: [.sortedKeys])
        let interesting: [UInt8] = [0, 34, 44, 45, 48, 57, 58, 91, 93, 123, 125, 255]
        var generator = SeededGenerator(seed: 0xED17_5EED)
        for _ in 0..<600 {
            var bytes = [UInt8](seed)
            for _ in 0..<Int.random(in: 1...4, using: &generator) {
                let index = Int.random(in: 0..<bytes.count, using: &generator)
                switch Int.random(in: 0..<3, using: &generator) {
                case 0: bytes[index] = interesting.randomElement(using: &generator)!
                case 1: bytes.remove(at: index)
                default: bytes.insert(interesting.randomElement(using: &generator)!, at: index)
                }
            }
            let response = await fixture.post(Data(bytes))
            #expect(response.status == .ok)
            #expect(response.envelope["status"] != nil)
        }
    }
}
