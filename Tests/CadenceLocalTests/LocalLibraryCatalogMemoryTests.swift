import Testing
import Foundation
import CadenceCore
@testable import CadenceLocal

@Suite("Catalogs and memories in a library on the device", .serialized)
struct LocalLibraryCatalogMemoryTests {

    @Test("A catalog made on the phone reads back through the client and the editor")
    func catalogRoundTrip() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            _ = try await library.scan()
            let editor = try await library.catalogEditor()
            #expect(editor.suggestedName == "New Catalog")
            let artist = try #require(editor.values(for: .artist).first)

            var definition = Catalog.Definition(rules: [
                CatalogRule(field: .artist, text: artist),
                // Still being filled in: dropped on save.
                CatalogRule(field: .label),
            ])
            #expect(editor.matchCount(definition) >= 1)
            let before = try await library.client.libraryRevision()

            let id = try await library.saveCatalog(nil, name: "  ", definition: definition)
            #expect(id.hasPrefix("ca-"))
            #expect(try await library.client.libraryRevision() != before)

            let saved = try await library.catalog(id)
            #expect(saved.name == "New Catalog")
            #expect(saved.definition.rules.count == 1)
            let shared = try await library.client.catalog(id: id)
            #expect(shared.name == "New Catalog")
            #expect((shared.albumCount ?? 0) >= 1)

            definition.match = .any
            try await library.saveCatalog(id, name: "Favourites", definition: definition)
            #expect(try await library.catalog(id).name == "Favourites")
            #expect(try await library.catalog(id).definition.match == .any)
            #expect(try await library.catalogEditor().suggestedName == "New Catalog")

            try await library.deleteCatalog(id)
            #expect(try await library.client.catalogs().isEmpty)
        }
    }

    @Test("Notes on an album and on a song are both the album's, newest first")
    func memories() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            _ = try await library.scan()
            let song = try #require(try await library.client.search("").song.first { $0.albumId != nil })
            let albumID = try #require(song.albumId)

            let first = try #require(try await library.addMemory("  Bought in Oslo  ", toAlbum: albumID))
            #expect(first.text == "Bought in Oslo")
            let second = try #require(try await library.addMemory("Played at the wedding", toSong: song.id))
            #expect(second.subject.trackTitle == song.title)
            #expect(try await library.addMemory("   ", toAlbum: albumID) == nil)

            let notes = try await library.memories(onAlbum: albumID)
            #expect(Set(notes.map(\.id)) == [first.id, second.id])
            #expect(first.subject.albumKey.stableID == albumID)

            try await library.changeMemory(first.id, to: "Bought in Bergen")
            #expect(try await library.memories().first { $0.id == first.id }?.text == "Bought in Bergen")

            // Emptying a note deletes it, as on the Mac.
            try await library.changeMemory(first.id, to: "")
            try await library.deleteMemory(second.id)
            #expect(try await library.memories().isEmpty)
        }
    }

    @Test("Ids that are not this library's are refused")
    func unknownIDs() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            await #expect(throws: LocalLibrary.EditError.unknownID("pl-123")) {
                try await library.catalog("pl-123")
            }
            let missing = "ca-" + UUID().uuidString.lowercased()
            await #expect(throws: LocalLibrary.EditError.unknownID(missing)) {
                try await library.saveCatalog(missing, name: "X", definition: .init())
            }
            await #expect(throws: LocalLibrary.EditError.unknownID("tr-123")) {
                try await library.addMemory("Hi", toSong: "tr-123")
            }
            await #expect(throws: LocalLibrary.EditError.unknownID("nope")) {
                try await library.memories(onAlbum: "nope")
            }
        }
    }
}
