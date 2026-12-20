import Testing
import Foundation
import CadenceCore
@testable import CadenceLibrary

@Suite("Album histories from the music folder", .enabled(if: FLACFixture.isAvailable))
struct AlbumHistoryScanTests {

    private struct Harness {
        var root: URL
        var music: URL
        var store: SQLiteLibraryStore
        var scanner: LibraryScanner

        @discardableResult
        func scan() async throws -> LibraryScanner.Summary {
            try await scanner.scan(folder: music)
        }

        func history(of title: String, by artist: String = "Band") async throws -> String? {
            try await store.albumHistory(for: Album.Key(albumArtist: artist, title: title,
                                                        year: nil))?.text
        }
    }

    private static func makeHarness() throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-album-history-\(UUID().uuidString)")
        let music = root.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        let store = try SQLiteLibraryStore(url: root.appendingPathComponent("db/library.sqlite"))
        let scanner = LibraryScanner(store: store)
        return Harness(root: root, music: music, store: store, scanner: scanner)
    }

    /// Two tracks of `title` by `artist` in `folder`.
    private static func album(_ title: String, by artist: String = "Band",
                              in folder: URL) throws {
        try FLACFixture.build([
            .init(name: "01", tags: [("TITLE", "One"), ("ARTIST", artist),
                                     ("ALBUM", title), ("TRACKNUMBER", "1")]),
            .init(name: "02", tags: [("TITLE", "Two"), ("ARTIST", artist),
                                     ("ALBUM", title), ("TRACKNUMBER", "2")]),
        ], in: folder)
    }

    private static func write(_ text: String, to folder: URL) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(AlbumHistory.fileName))
    }

    @Test("A history dropped in after the import is picked up by a plain rescan")
    func pickedUpWithoutForce() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let folder = harness.music.appendingPathComponent("Band/First")
        try Self.album("First", in: folder)

        try await harness.scan()
        #expect(try await harness.history(of: "First") == nil)

        try Self.write("## Overview\n\nHow it began.", to: folder)
        let summary = try await harness.scan()

        #expect(summary.imported == 0)
        #expect(try await harness.history(of: "First") == "## Overview\n\nHow it began.")
        #expect(try await harness.store.albumKeysWithHistory()
                == [Album.Key(albumArtist: "Band", title: "First", year: nil)])
    }

    @Test("Editing or deleting the file is reflected on the next rescan")
    func followsChanges() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let folder = harness.music.appendingPathComponent("Band/First")
        try Self.album("First", in: folder)

        try Self.write("Short.", to: folder)
        try await harness.scan()
        #expect(try await harness.history(of: "First") == "Short.")

        // A different size, so the fingerprint moves within the same second.
        try Self.write("Rather longer now.", to: folder)
        try await harness.scan()
        #expect(try await harness.history(of: "First") == "Rather longer now.")

        try FileManager.default.removeItem(at: folder.appendingPathComponent(AlbumHistory.fileName))
        try await harness.scan()
        #expect(try await harness.history(of: "First") == nil)
    }

    @Test("Disc folders find the history in the album folder above")
    func discFolders() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let album = harness.music.appendingPathComponent("Band/Double")
        try Self.album("Double", in: album.appendingPathComponent("CD1"))
        try Self.album("Double", in: album.appendingPathComponent("CD2"))
        try Self.write("Both discs.", to: album)

        try await harness.scan()

        #expect(try await harness.history(of: "Double") == "Both discs.")
    }

    @Test("A history above an ordinary album folder is not taken by it")
    func notFromArtistFolder() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let artist = harness.music.appendingPathComponent("Band")
        try Self.album("First", in: artist.appendingPathComponent("First"))
        try Self.write("About the band.", to: artist)

        try await harness.scan()

        #expect(try await harness.history(of: "First") == nil)
    }

    @Test("A history in a folder of several albums goes to nobody")
    func mixedFolderIsIgnored() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let folder = harness.music.appendingPathComponent("Mixed")
        try FLACFixture.build([
            .init(name: "a", tags: [("TITLE", "A"), ("ARTIST", "Band"), ("ALBUM", "One")]),
            .init(name: "b", tags: [("TITLE", "B"), ("ARTIST", "Band"), ("ALBUM", "Two")]),
        ], in: folder)
        try Self.write("Which one?", to: folder)

        try await harness.scan()

        #expect(try await harness.store.albumKeysWithHistory().isEmpty)
    }

    @Test("A file too large or not UTF-8 is skipped")
    func badFiles() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let big = harness.music.appendingPathComponent("Band/Big")
        let binary = harness.music.appendingPathComponent("Band/Binary")
        try Self.album("Big", in: big)
        try Self.album("Binary", in: binary)
        try Self.write(String(repeating: "a", count: AlbumHistory.maximumSize + 1), to: big)
        try Data([0xFF, 0xFE, 0xFD]).write(to: binary.appendingPathComponent(AlbumHistory.fileName))

        try await harness.scan()

        #expect(try await harness.store.albumKeysWithHistory().isEmpty)
    }

    @Test("An idle rescan does not move the library revision")
    func idleRescanKeepsRevision() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let folder = harness.music.appendingPathComponent("Band/First")
        try Self.album("First", in: folder)
        try Self.write("Words.", to: folder)
        try await harness.scan()

        let before = try await harness.store.libraryRevision()
        try await harness.scan()

        #expect(try await harness.store.libraryRevision() == before)
    }
}
