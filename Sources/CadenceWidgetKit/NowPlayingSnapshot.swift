import Foundation

/// What the widget shows: the track the app last played and whether it is
/// still playing. The app writes it to the App Group container whenever either
/// changes, and the widget extension reads it there. Nothing else crosses.
public struct NowPlayingSnapshot: Codable, Sendable, Equatable {
    public var trackID: String
    public var title: String
    public var artist: String
    public var album: String
    public var isPlaying: Bool
    /// The app has nothing loaded, or has quit: the widget shows the last
    /// track as "last played" rather than as merely paused.
    public var isIdle: Bool?
    /// Seconds into the track at `at`. While playing, the widget extrapolates
    /// from these two, so the app only writes again when that would be wrong.
    public var elapsed: TimeInterval
    public var at: Date
    public var duration: TimeInterval
    /// Which cover `cover.jpg` holds, so a snapshot never shows the previous
    /// track's cover while the new one loads. Nil when the track has none.
    public var coverID: String?
    /// How bright the lower part of the cover is, as relative luminance
    /// (0 black, 1 white). Pale covers get a stronger scrim under white text.
    public var coverLuminance: Double?

    public init(
        trackID: String, title: String, artist: String, album: String,
        isPlaying: Bool, elapsed: TimeInterval, at: Date, duration: TimeInterval,
        coverID: String? = nil, coverLuminance: Double? = nil, isIdle: Bool? = nil
    ) {
        self.isIdle = isIdle
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.isPlaying = isPlaying
        self.elapsed = elapsed
        self.at = at
        self.duration = duration
        self.coverID = coverID
        self.coverLuminance = coverLuminance
    }

    /// When the track began, as if it had played without a break: the start
    /// of the range the widget's live progress counts through.
    public var startDate: Date { at.addingTimeInterval(-elapsed) }
    public var endDate: Date { startDate.addingTimeInterval(max(duration, elapsed)) }

    /// Seconds into the track at `date`.
    public func elapsed(at date: Date) -> TimeInterval {
        guard isPlaying else { return elapsed }
        return min(duration, elapsed + date.timeIntervalSince(at))
    }
}

/// A button on the widget, sent to the app.
public enum WidgetCommand: String, Sendable, CaseIterable {
    case togglePlayPause, next, previous

    /// The distributed notification the widget posts and the app listens for.
    /// Named after the app's bundle id so a test build and the installed app
    /// never act on each other's widgets.
    public func notificationName(appBundleID: String) -> Notification.Name {
        Notification.Name("\(appBundleID).widget.\(rawValue)")
    }
}

public enum CadenceWidgetKind {
    public static let nowPlaying = "com.formgeist.cadence.now-playing"
}

/// The App Group folder the app and the widget share.
///
/// Its group id is in both Info.plists as `CadenceAppGroup`, because it depends
/// on how the build was signed (`make-app.sh` sets it on the Mac). A build
/// without one has no group, and the widget shows its empty state.
public struct WidgetStore: Sendable {
    public let directory: URL

    public static let infoKey = "CadenceAppGroup"

    public init?(bundle: Bundle = .main) {
        guard let group = bundle.object(forInfoDictionaryKey: Self.infoKey) as? String,
              !group.isEmpty else { return nil }
        self.init(appGroup: group)
    }

    public init?(appGroup: String) {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        self.init(directory: container.appendingPathComponent("Widget", isDirectory: true))
    }

    /// For tests.
    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private var snapshotURL: URL { directory.appendingPathComponent("now-playing.json") }
    private var coverURL: URL { directory.appendingPathComponent("cover.jpg") }
    private var pendingURL: URL { directory.appendingPathComponent("pending-command") }

    public func read() -> NowPlayingSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        return try? Self.decoder.decode(NowPlayingSnapshot.self, from: data)
    }

    public func write(_ snapshot: NowPlayingSnapshot) {
        guard let data = try? Self.encoder.encode(snapshot) else { return }
        try? data.write(to: snapshotURL, options: .atomic)
    }

    /// The cover for `snapshot`, or nil when it has none or the file holds
    /// another track's.
    public func cover(for snapshot: NowPlayingSnapshot) -> Data? {
        guard snapshot.coverID != nil else { return nil }
        return try? Data(contentsOf: coverURL)
    }

    public func writeCover(_ data: Data) {
        try? data.write(to: coverURL, options: .atomic)
    }

    /// A button pressed while the app was not running. The widget launches
    /// the app, which carries it out if it is recent.
    public func setPending(_ command: WidgetCommand, at date: Date = .now) {
        let line = "\(command.rawValue) \(date.timeIntervalSince1970)"
        try? Data(line.utf8).write(to: pendingURL, options: .atomic)
    }

    public func takePending(now: Date = .now, maxAge: TimeInterval = 30) -> WidgetCommand? {
        guard let data = try? Data(contentsOf: pendingURL) else { return nil }
        try? FileManager.default.removeItem(at: pendingURL)
        let parts = String(decoding: data, as: UTF8.self).split(separator: " ")
        guard parts.count == 2, let command = WidgetCommand(rawValue: String(parts[0])),
              let seconds = TimeInterval(parts[1]) else { return nil }
        let age = now.timeIntervalSince(Date(timeIntervalSince1970: seconds))
        return (0...maxAge).contains(age) ? command : nil
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
