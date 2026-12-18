import Foundation

// What the Memory widget shows, passed from the app to the widget extension
// through the App Group folder, as Now Playing is. The widget can't read the
// library, so the app hands it a handful of memories with their covers
// whenever it reads them, and the widget turns through them.

extension CadenceWidgetKind {
    public static let memory = "com.formgeist.cadence.memory"
}

/// One memory as the widget shows it: the note, what it is about, and the
/// file its album's cover is kept in.
public struct WidgetMemory: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var text: String
    /// The song, or the record for a note on all of it.
    public var heading: String
    /// The artist, and the record for a song.
    public var detail: String
    public var createdAt: Date
    /// The cover's file name in the store's folder, or nil when it has none.
    public var cover: String?

    public init(id: String, text: String, heading: String, detail: String,
                createdAt: Date, cover: String?) {
        self.id = id
        self.text = text
        self.heading = heading
        self.detail = detail
        self.createdAt = createdAt
        self.cover = cover
    }
}

/// The memories folder inside the widget's App Group folder: a list of cards
/// and the covers they name.
public struct MemoryWidgetStore: Sendable {
    public let directory: URL

    public static let listName = "memories.json"

    /// The folder in the App Group named in the bundle's Info.plist, or nil
    /// in a build without one.
    public init?(bundle: Bundle = .main) {
        guard let store = WidgetStore(bundle: bundle) else { return nil }
        self.init(widgetStore: store)
    }

    public init(widgetStore: WidgetStore) {
        self.init(directory: widgetStore.directory.appendingPathComponent("Memories", isDirectory: true))
    }

    /// For tests.
    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private var listURL: URL { directory.appendingPathComponent(Self.listName) }

    public func read() -> [WidgetMemory] {
        guard let data = try? Data(contentsOf: listURL) else { return [] }
        return (try? JSONDecoder().decode([WidgetMemory].self, from: data)) ?? []
    }

    /// Writes `cards` and the covers given, and removes covers no card names.
    /// A cover already in the folder need not be given again.
    public func write(_ cards: [WidgetMemory], covers: [String: Data]) {
        for (name, data) in covers {
            try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        if let data = try? JSONEncoder().encode(cards) {
            try? data.write(to: listURL, options: .atomic)
        }
        let kept = Set(cards.compactMap(\.cover))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for file in files where file != Self.listName && !file.hasPrefix(".") && !kept.contains(file) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    /// Whether the folder already holds the cover named `name`.
    public func hasCover(named name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }

    public func coverURL(for card: WidgetMemory) -> URL? {
        card.cover.map { directory.appendingPathComponent($0) }
    }
}

/// The order the widget turns through its cards in.
public enum MemoryRotation {
    /// How long each memory stays before the next.
    public static let turn: TimeInterval = 3 * 60 * 60

    /// One step per card from `start`, `turn` apart. It starts where the
    /// clock says the turning has got to, so a reload doesn't go back to the
    /// first card every time.
    public static func schedule<Card>(_ cards: [Card], from start: Date,
                                      turn: TimeInterval = turn) -> [(date: Date, card: Card)] {
        guard !cards.isEmpty else { return [] }
        let first = Int(start.timeIntervalSince1970 / turn) % cards.count
        return cards.indices.map { step in
            (start.addingTimeInterval(Double(step) * turn), cards[(first + step) % cards.count])
        }
    }
}
