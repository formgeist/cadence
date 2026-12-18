import Foundation

/// A song's words, from a sidecar file beside the audio: `<track>.lrc` when
/// the lines carry times, `<track>.txt` when they do not. The library reads
/// the file on each scan; nothing here fetches anything.
public struct Lyrics: Hashable, Sendable {
    public struct Line: Hashable, Sendable {
        /// Seconds from the start of the song, nil in unsynced lyrics.
        public var start: TimeInterval?
        /// Empty for a gap between verses or an instrumental break.
        public var text: String

        public init(start: TimeInterval? = nil, text: String) {
            self.start = start
            self.text = text
        }
    }

    public var lines: [Line]

    public init(lines: [Line]) {
        self.lines = lines
    }

    /// True when every line has a time, so a view can follow playback.
    public var isSynced: Bool {
        !lines.isEmpty && lines.allSatisfy { $0.start != nil }
    }

    /// The sidecar extensions a scan looks for, best first.
    public static let fileExtensions = ["lrc", "txt"]

    /// A file larger than this is not lyrics: it is skipped rather than
    /// stored and sent to every paired device.
    public static let maximumSize = 64 * 1024

    /// The index of the line to highlight at `time`: the last one that has
    /// started. Nil before the first line, and for unsynced lyrics.
    public func currentLine(at time: TimeInterval) -> Int? {
        guard isSynced else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if let start = lines[middle].start, start <= time { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }
}

// MARK: - Parsing

extension Lyrics {
    /// Reads the text of a sidecar. `synced` says which kind of file it came
    /// from; an `.lrc` with no usable timestamps reads as plain text, so a
    /// mislabelled file still shows its words.
    public init(text: String, synced: Bool) {
        if synced, let parsed = Self.parseLRC(text) {
            self.init(lines: parsed)
        } else {
            self.init(lines: Self.parsePlain(text))
        }
    }

    private static func splitLines(_ text: String) -> [Substring] {
        var text = Substring(text)
        if text.first == "\u{FEFF}" { text = text.dropFirst() }
        return text.split(omittingEmptySubsequences: false) { $0.isNewline }
    }

    static func parsePlain(_ text: String) -> [Line] {
        var lines = splitLines(text).map {
            Line(text: $0.trimmingCharacters(in: .whitespaces))
        }
        while lines.last?.text.isEmpty == true { lines.removeLast() }
        while lines.first?.text.isEmpty == true { lines.removeFirst() }
        return lines
    }

    /// Nil when the text has no timed line at all.
    ///
    /// Understood: `[mm:ss.xx]` (also `.x`, `.xxx`, or none), several stamps
    /// before one line, the `[offset:±ms]` tag, and the word stamps of
    /// enhanced LRC (`<mm:ss.xx>`, dropped). Other `[key:value]` tags are
    /// ignored, and so is a line with no stamp, which in a synced file is a
    /// credit or a note with no place in time.
    static func parseLRC(_ text: String) -> [Line]? {
        var lines: [Line] = []
        var offset: TimeInterval = 0

        for raw in splitLines(text) {
            var rest = raw.drop(while: { $0 == " " || $0 == "\t" })
            var stamps: [TimeInterval] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let time = stamp(tag) {
                    stamps.append(time)
                } else if let colon = tag.firstIndex(of: ":"),
                          tag[..<colon].lowercased() == "offset",
                          let milliseconds = Double(tag[tag.index(after: colon)...]
                            .trimmingCharacters(in: .whitespaces)) {
                    offset = milliseconds / 1000
                }
                rest = rest[rest.index(after: close)...]
                    .drop(while: { $0 == " " || $0 == "\t" })
            }
            guard !stamps.isEmpty else { continue }
            let words = withoutWordStamps(rest).trimmingCharacters(in: .whitespaces)
            for time in stamps { lines.append(Line(start: time, text: words)) }
        }
        guard !lines.isEmpty else { return nil }

        // A positive offset makes the words come sooner.
        for index in lines.indices {
            lines[index].start = max(0, (lines[index].start ?? 0) - offset)
        }
        // Stable: two lines at one time keep the file's order.
        return lines.enumerated()
            .sorted { ($0.element.start ?? 0, $0.offset) < ($1.element.start ?? 0, $1.offset) }
            .map(\.element)
    }

    /// `mm:ss`, `mm:ss.f…` or `mm:ss:f…` as seconds, or nil for any other tag.
    private static func stamp(_ tag: Substring) -> TimeInterval? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let minutes = Int(parts[0]), (0...999).contains(minutes),
              parts[0].allSatisfy(\.isASCII), parts[0].count <= 3 else { return nil }
        let secondsPart: Substring
        var fraction = 0.0
        if parts.count == 3 {
            secondsPart = parts[1]
            guard let value = decimalFraction(parts[2]) else { return nil }
            fraction = value
        } else if let dot = parts[1].firstIndex(of: ".") {
            secondsPart = parts[1][..<dot]
            guard let value = decimalFraction(parts[1][parts[1].index(after: dot)...]) else { return nil }
            fraction = value
        } else {
            secondsPart = parts[1]
        }
        guard secondsPart.count == 2, secondsPart.allSatisfy(\.isASCII),
              let seconds = Int(secondsPart), seconds < 60 else { return nil }
        return TimeInterval(minutes * 60 + seconds) + fraction
    }

    /// "5" is a half second, "05" five hundredths, "500" a half second.
    private static func decimalFraction(_ digits: Substring) -> Double? {
        guard (1...3).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Double("0." + digits) else { return nil }
        return value
    }

    private static func withoutWordStamps(_ text: Substring) -> String {
        guard text.contains("<") else { return String(text) }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "<", let close = text[index...].firstIndex(of: ">"),
               stamp(text[text.index(after: index)..<close]) != nil {
                index = text.index(after: close)
            } else {
                result.append(text[index])
                index = text.index(after: index)
            }
        }
        return result
    }
}

// MARK: - Store

/// Where lyrics are read from: what the last scan found beside each song, or
/// what a paired Mac's scan found.
public protocol LyricsStore: Sendable {
    /// The lyrics beside the track's file, or nil for a song without any.
    func lyrics(for trackID: Track.ID) async throws -> Lyrics?
}

/// Lyrics held in memory, for previews and tests.
public actor InMemoryLyricsStore: LyricsStore {
    private var lyrics: [Track.ID: Lyrics]

    public init(lyrics: [Track.ID: Lyrics] = [:]) {
        self.lyrics = lyrics
    }

    public func lyrics(for trackID: Track.ID) async throws -> Lyrics? {
        lyrics[trackID]
    }
}
