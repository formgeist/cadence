import Testing
import Foundation
import CadenceCore
@testable import CadenceLibrary

@Suite("Lyrics beside the audio", .enabled(if: FLACFixture.isAvailable))
struct LyricsScanTests {

    private struct Harness {
        var root: URL
        var music: URL
        var store: SQLiteLibraryStore
        var scanner: LibraryScanner

        func scan() async throws { try await scanner.scan(folder: music) }

        func lyrics(titled title: String) async throws -> Lyrics? {
            let track = try await store.allTracks().first { $0.title == title }
            return try await store.lyrics(for: #require(track).id)
        }
    }

    private static func makeHarness() throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-lyrics-\(UUID().uuidString)")
        let music = root.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        let store = try SQLiteLibraryStore(url: root.appendingPathComponent("db/library.sqlite"))
        let scanner = LibraryScanner(store: store, artwork: nil)
        return Harness(root: root, music: music, store: store, scanner: scanner)
    }

    private static func album(in folder: URL) throws {
        try FLACFixture.build([
            .init(name: "01", tags: [("TITLE", "One"), ("ARTIST", "Band"),
                                     ("ALBUM", "First"), ("TRACKNUMBER", "1")]),
            .init(name: "02", tags: [("TITLE", "Two"), ("ARTIST", "Band"),
                                     ("ALBUM", "First"), ("TRACKNUMBER", "2")]),
        ], in: folder)
    }

    @Test("A sidecar dropped in after the import is picked up by a plain rescan")
    func pickedUp() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let folder = harness.music.appendingPathComponent("First")
        try Self.album(in: folder)

        try await harness.scan()
        #expect(try await harness.lyrics(titled: "One") == nil)

        try "[00:01.00]hello\n[00:02.00]world".write(
            to: folder.appendingPathComponent("01.lrc"), atomically: true, encoding: .utf8)
        try "plain words".write(
            to: folder.appendingPathComponent("02.txt"), atomically: true, encoding: .utf8)
        let summary = try await harness.scanner.scan(folder: harness.music)

        #expect(summary.imported == 0)
        let synced = try #require(try await harness.lyrics(titled: "One"))
        #expect(synced.isSynced)
        #expect(synced.lines.map(\.text) == ["hello", "world"])
        let plain = try #require(try await harness.lyrics(titled: "Two"))
        #expect(!plain.isSynced)
        #expect(plain.lines.map(\.text) == ["plain words"])
    }

    @Test("Timed lyrics win over plain ones, and edits and deletions are followed")
    func followsChanges() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let folder = harness.music.appendingPathComponent("First")
        try Self.album(in: folder)
        let lrc = folder.appendingPathComponent("01.lrc")
        let txt = folder.appendingPathComponent("01.txt")

        try "plain".write(to: txt, atomically: true, encoding: .utf8)
        try "[00:01.00]timed".write(to: lrc, atomically: true, encoding: .utf8)
        try await harness.scan()
        #expect(try await harness.lyrics(titled: "One")?.lines.map(\.text) == ["timed"])

        try "[00:01.00]timed again, longer".write(to: lrc, atomically: true, encoding: .utf8)
        try await harness.scan()
        #expect(try await harness.lyrics(titled: "One")?.lines.map(\.text) == ["timed again, longer"])

        try FileManager.default.removeItem(at: lrc)
        try await harness.scan()
        #expect(try await harness.lyrics(titled: "One")?.lines.map(\.text) == ["plain"])

        try FileManager.default.removeItem(at: txt)
        try await harness.scan()
        #expect(try await harness.lyrics(titled: "One") == nil)
    }

    @Test("A sidecar that is too big, or not UTF-8, is skipped")
    func skipped() async throws {
        let harness = try Self.makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let folder = harness.music.appendingPathComponent("First")
        try Self.album(in: folder)

        try String(repeating: "la\n", count: Lyrics.maximumSize)
            .write(to: folder.appendingPathComponent("01.txt"), atomically: true, encoding: .utf8)
        try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: folder.appendingPathComponent("02.txt"))
        try await harness.scan()

        #expect(try await harness.lyrics(titled: "One") == nil)
        #expect(try await harness.lyrics(titled: "Two") == nil)
    }
}
