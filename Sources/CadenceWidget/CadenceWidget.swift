import AppIntents
import AppKit
import CadenceWidgetKit
import SwiftUI
import WidgetKit

/// The Mac's widget extension. Built by SwiftPM as a plain executable and
/// packed into `Cadence.app/Contents/PlugIns/CadenceWidget.appex` by
/// `Scripts/make-app.sh`, since there is no Xcode project to make it a target.
@main
struct CadenceWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        MemoryWidget()
    }
}

/// A memory on the desktop, over the cover of the album it belongs to. The
/// app hands over a handful (`MemoryWidgetPublisher`) and the widget turns to
/// the next every few hours. A click opens the app.
struct MemoryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CadenceWidgetKind.memory, provider: MemoryProvider()) { entry in
            MemoryWidgetView(entry: entry)
        }
        .configurationDisplayName("Memory")
        .description("A note you kept on a song or a record, with its cover.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

struct MemoryProvider: TimelineProvider {
    func placeholder(in context: Context) -> MemoryWidgetEntry { .preview }

    func getSnapshot(in context: Context, completion: @escaping (MemoryWidgetEntry) -> Void) {
        let first = MemoryWidgetEntry.timeline(from: MemoryWidgetStore()).first
        completion(first?.card == nil ? .preview : first!)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MemoryWidgetEntry>) -> Void) {
        completion(Timeline(entries: MemoryWidgetEntry.timeline(from: MemoryWidgetStore()), policy: .atEnd))
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CadenceWidgetKind.nowPlaying, provider: Provider()) { entry in
            NowPlayingWidgetView(entry: entry, intents: NowPlayingIntents(
                toggle: TogglePlayPauseIntent(), next: NextTrackIntent(), previous: PreviousTrackIntent()))
        }
        .configurationDisplayName("Now Playing")
        .description("What Cadence is playing, with controls.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry { .preview }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        let entry = NowPlayingEntry.current(from: WidgetStore())
        completion(entry.snapshot == nil ? .preview : entry)
    }

    /// One entry. The app reloads the timeline whenever what it shows
    /// changes, and live progress needs no entries of its own.
    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        completion(Timeline(entries: [.current(from: WidgetStore())], policy: .never))
    }
}

// MARK: - Buttons

/// The app the extension sits in: its bundle id less `.widget`.
private var appBundleID: String {
    let own = Bundle.main.bundleIdentifier ?? "com.formgeist.cadence.widget"
    return own.hasSuffix(".widget") ? String(own.dropLast(".widget".count)) : own
}

/// Runs in the extension. A sandboxed extension cannot call into the app, but
/// it can post a distributed notification by name, which the app listens for.
/// If the app is not running, the command waits in the App Group folder and
/// the app is launched to carry it out.
///
/// WidgetKit redraws the widget as soon as `perform()` returns, so the widget
/// has to look right by then or the click seems to lag until the app's own
/// reload lands. Play and pause are known ahead: the snapshot flips here.
/// The next or previous track is the app's to pick, so that waits, briefly,
/// for the app to write it.
@MainActor
private func send(_ command: WidgetCommand) async {
    let id = appBundleID
    let store = WidgetStore()
    let before = store?.read()
    if command == .togglePlayPause, let store, var snapshot = before {
        let now = Date.now
        snapshot.elapsed = snapshot.elapsed(at: now)
        snapshot.at = now
        snapshot.isPlaying.toggle()
        if snapshot.isPlaying { snapshot.isIdle = nil }
        store.write(snapshot)
    }

    if !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
        DistributedNotificationCenter.default().postNotificationName(
            command.notificationName(appBundleID: id), object: nil, userInfo: nil,
            deliverImmediately: true)
        if command != .togglePlayPause, let store {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                if store.read()?.trackID != before?.trackID { break }
            }
        }
        return
    }
    store?.setPending(command)
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
}

struct TogglePlayPauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await send(.togglePlayPause)
        return .result()
    }
}

struct NextTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await send(.next)
        return .result()
    }
}

struct PreviousTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Track"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await send(.previous)
        return .result()
    }
}
