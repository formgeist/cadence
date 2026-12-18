import CadenceCore
import CadenceWidgetKit
import Foundation
import WidgetKit

/// Keeps the Memory widget stocked: whenever the app reads the memories or
/// they change, a handful of them go to the App Group folder with their
/// covers, for the widget to turn through. Does nothing in a build without
/// an App Group (`make run`, or one signed without a team).
@MainActor
final class MemoryWidgetPublisher {
    /// A memory ready for the widget: its words, and the cover of the record
    /// it belongs to.
    struct Item: Sendable {
        var memory: Memory
        var artworkID: Artwork.ID?
    }

    /// How many the widget turns through before the app next hands it more.
    nonisolated static let count = 12
    /// The size covers are handed over at: large enough for the large widget.
    nonisolated static let coverPixels = 600

    private let store: MemoryWidgetStore
    private let artwork: any ArtworkStore
    private var task: Task<Void, Never>?

    init?(artwork: any ArtworkStore, store: MemoryWidgetStore? = MemoryWidgetStore()) {
        guard let store else { return nil }
        self.store = store
        self.artwork = artwork
    }

    /// Hands over up to `count` of `items`, picked at random. Memories on
    /// records that have left the library should be left out by the caller:
    /// a card about something gone is worse than none. With no items the
    /// widget is emptied, so a deleted last memory doesn't stay on the desktop.
    func publish(_ items: [Item]) {
        task?.cancel()
        let chosen = Array(items.shuffled().prefix(Self.count))
        let store = store
        let artwork = artwork
        task = Task.detached(priority: .utility) {
            let (cards, covers) = await Self.cards(for: chosen, store: store, artwork: artwork)
            guard !Task.isCancelled else { return }
            store.write(cards, covers: covers)
            WidgetCenter.shared.reloadTimelines(ofKind: CadenceWidgetKind.memory)
        }
    }

    /// The cards for `items`, and the covers the store doesn't hold yet.
    nonisolated static func cards(for items: [Item], store: MemoryWidgetStore,
                                  artwork: any ArtworkStore) async -> ([WidgetMemory], [String: Data]) {
        var cards: [WidgetMemory] = []
        var covers: [String: Data] = [:]
        for item in items {
            var cover: String?
            if let id = item.artworkID {
                // ImageIO reads the file by its contents, so the name needs
                // no extension; the size is in it so a change of size isn't
                // mistaken for a cover already handed over.
                let name = "\(id)-\(coverPixels)"
                if covers[name] != nil || store.hasCover(named: name) {
                    cover = name
                } else if let data = try? await artwork.thumbnail(for: id, maxPixelSize: coverPixels) {
                    covers[name] = data
                    cover = name
                }
            }
            cards.append(card(for: item.memory, cover: cover))
        }
        return (cards, covers)
    }

    nonisolated static func card(for memory: Memory, cover: String?) -> WidgetMemory {
        let album = memory.subject.albumKey
        let heading = memory.subject.trackTitle ?? album.title
        let detail = memory.subject.trackTitle == nil
            ? album.albumArtist
            : [album.albumArtist, album.title].filter { !$0.isEmpty }.joined(separator: " · ")
        return WidgetMemory(id: memory.id.uuidString, text: memory.text, heading: heading,
                            detail: detail, createdAt: memory.createdAt, cover: cover)
    }
}
