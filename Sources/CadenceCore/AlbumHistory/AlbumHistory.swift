import Foundation

/// The story of a record: a `history.md` the user keeps in the album's folder,
/// beside the audio. The library reads it on each scan; nothing here fetches
/// anything.
public struct AlbumHistory: Hashable, Sendable {
    /// The file as written, front matter and all.
    public var text: String
    /// When the file last changed on disk.
    public var updatedAt: Date

    public init(text: String, updatedAt: Date) {
        self.text = text
        self.updatedAt = updatedAt
    }

    /// The file a scan looks for, in the album's folder, or in the folder
    /// above when the audio sits in disc folders (`CD1`, `Disc 2`).
    public static let fileName = "history.md"

    /// A file larger than this is not a history: it is skipped rather than
    /// stored and sent to every paired device.
    public static let maximumSize = 256 * 1024

    /// Whether a folder holds one disc of a record, so its history sits one
    /// level up: `CD1`, `CD 2`, `Disc 1`, `Disk2`, `Side A`.
    public static func isDiscFolder(named name: String) -> Bool {
        let lowered = name.lowercased().trimmingCharacters(in: .whitespaces)
        for prefix in ["cd", "disc", "disk", "side"] where lowered.hasPrefix(prefix) {
            let rest = lowered.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty, rest.count <= 3 else { continue }
            if rest.allSatisfy(\.isNumber) { return true }
            if prefix == "side", rest.count == 1, rest.allSatisfy(\.isLetter) { return true }
        }
        return false
    }

    /// The parsed file.
    public var document: Document { Document(parsing: text) }
}

// MARK: - Document

extension AlbumHistory {
    /// A history split into the blocks the apps draw.
    ///
    /// Only the Markdown the `album-history` skill writes is understood:
    /// `##` and `###` headings, paragraphs, `-` lists, and inline bold,
    /// italics and links, which stay in the text for `AttributedString` to
    /// style. Anything else reads as a paragraph, so a hand-written file
    /// never loses words, only formatting.
    public struct Document: Hashable, Sendable {
        public enum Block: Hashable, Sendable {
            case heading(level: Int, text: String)
            case paragraph(String)
            case list([String])
        }

        /// The YAML front matter's flat `key: value` lines. A list under a
        /// key (`sources:` then `  - url`) is joined into `sources` below.
        public var fields: [String: String]
        /// The front matter's `sources` list.
        public var sources: [String]
        public var blocks: [Block]

        public init(fields: [String: String] = [:], sources: [String] = [], blocks: [Block]) {
            self.fields = fields
            self.sources = sources
            self.blocks = blocks
        }

        /// The first paragraph: what an album page shows before "Read more".
        public var overview: String? {
            blocks.lazy.compactMap { block -> String? in
                if case .paragraph(let text) = block { return text }
                return nil
            }.first
        }

        /// The section headings, for a contents line.
        public var headings: [String] {
            blocks.compactMap { block in
                if case .heading(_, let text) = block { return text }
                return nil
            }
        }

        public init(parsing text: String) {
            var lines = text.replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")[...]
            var fields: [String: String] = [:]
            var sources: [String] = []

            // Front matter: a `---` first line, up to the next `---`.
            if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
               let end = lines.dropFirst().firstIndex(where: {
                   $0.trimmingCharacters(in: .whitespaces) == "---"
               }) {
                var listKey: String?
                for line in lines[lines.index(after: lines.startIndex)..<end] {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("- "), listKey == "sources" {
                        sources.append(String(trimmed.dropFirst(2))
                            .trimmingCharacters(in: .whitespaces))
                    } else if let colon = trimmed.firstIndex(of: ":") {
                        let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
                        let value = String(trimmed[trimmed.index(after: colon)...])
                            .trimmingCharacters(in: .whitespaces)
                        listKey = value.isEmpty ? key : nil
                        if !value.isEmpty { fields[key] = Self.unquoted(value) }
                    }
                }
                lines = lines[lines.index(after: end)...]
            }

            var blocks: [Block] = []
            var paragraph: [String] = []
            var items: [String] = []

            func flush() {
                if !paragraph.isEmpty {
                    blocks.append(.paragraph(paragraph.joined(separator: " ")))
                    paragraph.removeAll()
                }
                if !items.isEmpty {
                    blocks.append(.list(items))
                    items.removeAll()
                }
            }

            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    flush()
                } else if let (level, heading) = Self.heading(trimmed) {
                    flush()
                    blocks.append(.heading(level: level, text: heading))
                } else if let item = Self.listItem(trimmed) {
                    if !paragraph.isEmpty { flush() }
                    items.append(item)
                } else if !items.isEmpty, line.first?.isWhitespace == true {
                    // A wrapped list item.
                    items[items.count - 1] += " " + trimmed
                } else {
                    if !items.isEmpty { flush() }
                    paragraph.append(trimmed)
                }
            }
            flush()

            self.init(fields: fields, sources: sources, blocks: blocks)
        }

        private static func heading(_ line: String) -> (Int, String)? {
            let hashes = line.prefix(while: { $0 == "#" }).count
            guard (1...6).contains(hashes) else { return nil }
            let rest = line.dropFirst(hashes)
            guard rest.first == " " else { return nil }
            let text = rest.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : (hashes, text)
        }

        private static func listItem(_ line: String) -> String? {
            for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
                return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }

        private static func unquoted(_ value: String) -> String {
            guard value.count >= 2,
                  let first = value.first, let last = value.last,
                  first == last, first == "\"" || first == "'" else { return value }
            return String(value.dropFirst().dropLast())
        }
    }
}

/// Where histories are read from. The app's library database answers from
/// what the last scan found; a paired Mac's store asks that Mac.
public protocol AlbumHistoryStore: Sendable {
    /// The history of one record, or nil when it has none.
    func albumHistory(for key: Album.Key) async throws -> AlbumHistory?
}

public actor InMemoryAlbumHistoryStore: AlbumHistoryStore {
    private var stored: [Album.Key: AlbumHistory]

    public init(histories: [Album.Key: AlbumHistory] = [:]) { stored = histories }

    public func albumHistory(for key: Album.Key) async throws -> AlbumHistory? { stored[key] }
}
