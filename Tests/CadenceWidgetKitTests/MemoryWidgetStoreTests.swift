import Foundation
import Testing
@testable import CadenceWidgetKit

@Suite("Memory widget store")
struct MemoryWidgetStoreTests {

    private func store() -> MemoryWidgetStore {
        MemoryWidgetStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryWidgetStoreTests-\(UUID().uuidString)"))
    }

    private func card(_ id: String, cover: String? = nil) -> WidgetMemory {
        WidgetMemory(id: id, text: "Note \(id)", heading: "Song \(id)", detail: "Artist · Record",
                     createdAt: Date(timeIntervalSince1970: 1_000), cover: cover)
    }

    @Test("An empty folder reads as no cards")
    func empty() {
        #expect(store().read().isEmpty)
    }

    @Test("Cards read back as written, in order, with their covers")
    func roundTrip() throws {
        let store = store()
        let cards = [card("a", cover: "c1"), card("b"), card("c", cover: "c2")]
        store.write(cards, covers: ["c1": Data([1]), "c2": Data([2])])
        #expect(store.read() == cards)
        let url = try #require(store.coverURL(for: cards[0]))
        #expect(try Data(contentsOf: url) == Data([1]))
        #expect(store.coverURL(for: cards[1]) == nil)
        #expect(store.hasCover(named: "c2"))
    }

    @Test("A cover already in the folder is kept without being given again")
    func keepsCover() {
        let store = store()
        store.write([card("a", cover: "c1")], covers: ["c1": Data([1])])
        store.write([card("b", cover: "c1")], covers: [:])
        #expect(store.hasCover(named: "c1"))
    }

    @Test("Covers no card names any more are removed")
    func prunes() {
        let store = store()
        store.write([card("a", cover: "c1"), card("b", cover: "c2")],
                    covers: ["c1": Data([1]), "c2": Data([2])])
        store.write([card("b", cover: "c2")], covers: [:])
        #expect(!store.hasCover(named: "c1"))
        #expect(store.hasCover(named: "c2"))
        store.write([], covers: [:])
        #expect(store.read().isEmpty)
        #expect(!store.hasCover(named: "c2"))
    }

    @Test("A damaged list reads as no cards")
    func damaged() throws {
        let store = store()
        try Data("not json".utf8).write(to: store.directory.appendingPathComponent(MemoryWidgetStore.listName))
        #expect(store.read().isEmpty)
    }

    @Test("The widget's folder sits inside the shared widget folder")
    func folder() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryWidgetStoreTests-\(UUID().uuidString)")
        let store = MemoryWidgetStore(widgetStore: WidgetStore(directory: root))
        #expect(store.directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
    }

    @Test("The rotation turns every three hours and picks up where the clock says")
    func rotation() {
        let cards = ["a", "b", "c"]
        let turn = MemoryRotation.turn
        #expect(turn == 3 * 60 * 60)
        let start = Date(timeIntervalSince1970: turn * 7 + 60)
        let steps = MemoryRotation.schedule(cards, from: start)
        // 7 turns since the epoch: 7 % 3 = 1, so "b" first.
        #expect(steps.map(\.card) == ["b", "c", "a"])
        #expect(steps.map(\.date) == [start, start.addingTimeInterval(turn), start.addingTimeInterval(2 * turn)])
        #expect(MemoryRotation.schedule([String](), from: start).isEmpty)
    }

    @Test("The timeline has a card per step with its cover, or one empty entry")
    func timeline() {
        #expect(MemoryWidgetEntry.timeline(from: nil).count == 1)
        let store = store()
        #expect(MemoryWidgetEntry.timeline(from: store).map(\.card) == [nil])
        store.write([card("a"), card("b")], covers: [:])
        let entries = MemoryWidgetEntry.timeline(from: store, start: Date(timeIntervalSince1970: 0))
        #expect(entries.compactMap(\.card?.id) == ["a", "b"])
    }
}
