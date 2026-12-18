import Testing
import Foundation
@testable import CadenceLibrary
import CadenceCore

private func withStore<T>(_ body: (SQLiteLibraryStore) async throws -> T) async throws -> T {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("cadence-db-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try SQLiteLibraryStore(url: directory.appendingPathComponent("library.sqlite"))
    return try await body(store)
}

private func makeTrack(_ title: String) -> Track {
    Track(url: URL(fileURLWithPath: "/music/Slow Hours/\(title).flac"),
          title: title, artist: "Vera Lindqvist", albumTitle: "Sound of the Slow Hours",
          year: 2023, duration: 200)
}

@Suite("SQLite store — library revision")
struct LibraryRevisionTests {

    /// Runs `change` and reports whether the revision moved.
    private func moves(_ store: SQLiteLibraryStore,
                       _ change: () async throws -> Void) async throws -> Bool {
        let before = try await store.libraryRevision()
        try await change()
        return try await store.libraryRevision() != before
    }

    @Test("Songs added, retagged and removed each move the revision")
    func songs() async throws {
        try await withStore { store in
            var track = makeTrack("Morning Static")
            let moved1 = try await moves(store) { try await store.upsert([track]) }
            #expect(moved1)
            track.title = "Morning Static (Remastered)"
            let moved2 = try await moves(store) { try await store.upsert([track]) }
            #expect(moved2)
            let moved3 = try await moves(store) { try await store.remove(trackIDs: [track.id]) }
            #expect(moved3)
        }
    }

    @Test("Playlist edits move the revision")
    func playlists() async throws {
        try await withStore { store in
            let track = makeTrack("Morning Static")
            try await store.upsert([track])
            var playlist: Playlist?
            let moved4 = try await moves(store) { playlist = try await store.createPlaylist(named: "Mornings") }
            #expect(moved4)
            let id = try #require(playlist?.id)
            let moved5 = try await moves(store) { try await store.addTracks([track.id], to: id) }
            #expect(moved5)
            let moved6 = try await moves(store) { try await store.renamePlaylist(id, to: "Early") }
            #expect(moved6)
            let moved7 = try await moves(store) { try await store.removeTracks(atOffsets: [0], from: id) }
            #expect(moved7)
            let moved8 = try await moves(store) { try await store.deletePlaylist(id) }
            #expect(moved8)
        }
    }

    @Test("Folder edits move the revision, empty folders included")
    func folders() async throws {
        try await withStore { store in
            var folder: PlaylistFolder?
            let created = try await moves(store) { folder = try await store.createPlaylistFolder(named: "Moods") }
            #expect(created)
            let id = try #require(folder?.id)
            let renamed = try await moves(store) { try await store.renamePlaylistFolder(id, to: "Calm") }
            #expect(renamed)
            let playlist = try await store.createPlaylist(named: "Evening")
            let filed = try await moves(store) { try await store.movePlaylist(playlist.id, toFolder: id) }
            #expect(filed)
            let deleted = try await moves(store) { try await store.deletePlaylistFolder(id) }
            #expect(deleted)
        }
    }

    @Test("Liking and unliking move the revision")
    func likes() async throws {
        try await withStore { store in
            let track = makeTrack("Morning Static")
            try await store.upsert([track])
            let moved9 = try await moves(store) { try await store.setLiked(true, trackIDs: [track.id]) }
            #expect(moved9)
            let moved10 = try await moves(store) { try await store.setLiked(false, trackIDs: [track.id]) }
            #expect(moved10)
        }
    }

    @Test("Catalog edits move the revision")
    func catalogs() async throws {
        try await withStore { store in
            var catalog = Catalog(name: "ECM", definition: .init(rules: [
                CatalogRule(field: .label, text: "ECM"),
            ]))
            let created = try await moves(store) { try await store.saveCatalog(catalog) }
            #expect(created)
            catalog.name = "ECM Records"
            let changed = try await moves(store) { try await store.saveCatalog(catalog) }
            #expect(changed)
            let deleted = try await moves(store) { try await store.deleteCatalog(catalog.id) }
            #expect(deleted)
        }
    }

    @Test("Memory edits move the revision: memories are shared with paired devices")
    func memories() async throws {
        try await withStore { store in
            let track = makeTrack("Morning Static")
            try await store.upsert([track])
            var memory = Memory(subject: .init(track: track), text: "Rain on the roof")
            let created = try await moves(store) { try await store.saveMemory(memory) }
            #expect(created)
            memory.text = "Rain on the tin roof"
            let changed = try await moves(store) { try await store.saveMemory(memory) }
            #expect(changed)
            let deleted = try await moves(store) { try await store.deleteMemory(memory.id) }
            #expect(deleted)
        }
    }

    @Test("Lyrics changes move the revision: lyrics are shared with paired devices")
    func lyrics() async throws {
        try await withStore { store in
            let root = URL(fileURLWithPath: "/music")
            var record = SQLiteLibraryStore.LyricsRecord(
                trackURL: URL(fileURLWithPath: "/music/Slow Hours/Morning Static.flac"),
                kind: "lrc", text: "[00:01.00]Words.", fingerprint: "16-1")
            let created = try await moves(store) {
                try await store.replaceLyrics(under: root, with: [record])
            }
            #expect(created)
            let unchanged = try await moves(store) {
                try await store.replaceLyrics(under: root, with: [record])
            }
            #expect(!unchanged)
            record.text = "[00:01.00]More words."
            record.fingerprint = "21-2"
            let changed = try await moves(store) {
                try await store.replaceLyrics(under: root, with: [record])
            }
            #expect(changed)
            let deleted = try await moves(store) {
                try await store.replaceLyrics(under: root, with: [])
            }
            #expect(deleted)
        }
    }

    @Test("Album history changes move the revision: histories are shared with paired devices")
    func albumHistories() async throws {
        try await withStore { store in
            let root = URL(fileURLWithPath: "/music")
            let key = Album.Key(albumArtist: "Vera Lindqvist", title: "Sound of the Slow Hours",
                                year: 2023)
            var record = SQLiteLibraryStore.AlbumHistoryRecord(
                path: URL(fileURLWithPath: "/music/Slow Hours/history.md"), album: key,
                history: AlbumHistory(text: "Words.", updatedAt: Date(timeIntervalSince1970: 1)),
                fingerprint: "6-1")
            let created = try await moves(store) {
                try await store.replaceAlbumHistories(under: root, with: [record])
            }
            #expect(created)
            let unchanged = try await moves(store) {
                try await store.replaceAlbumHistories(under: root, with: [record])
            }
            #expect(!unchanged)
            record.history.text = "More words."
            record.fingerprint = "11-2"
            let changed = try await moves(store) {
                try await store.replaceAlbumHistories(under: root, with: [record])
            }
            #expect(changed)
            let deleted = try await moves(store) {
                try await store.replaceAlbumHistories(under: root, with: [])
            }
            #expect(deleted)
        }
    }

    @Test("Recording a paired device's edit does not move the revision")
    func appliedEdits() async throws {
        try await withStore { store in
            let moved = try await moves(store) {
                try await store.recordAppliedEdit(device: UUID(), id: UUID(), answer: "{}", at: Date())
            }
            #expect(!moved)
        }
    }

    @Test("Playing a song does not move the revision")
    func plays() async throws {
        try await withStore { store in
            let track = makeTrack("Morning Static")
            try await store.upsert([track])
            let moved = try await moves(store) {
                try await store.record(PlayRecord(track: track, playedAt: Date()))
            }
            #expect(!moved)
        }
    }

    @Test("A write through another connection to the same file is seen")
    func otherConnection() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-db-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.sqlite")
        let app = try SQLiteLibraryStore(url: url)
        let server = try SQLiteLibraryStore(url: url)
        let before = try await server.libraryRevision()
        try await app.upsert([makeTrack("Morning Static")])
        #expect(try await server.libraryRevision() != before)
    }
}
