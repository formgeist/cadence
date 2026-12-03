import AppKit
import CadenceCore
import CadenceLibrary
import CadenceWidgetKit
import Foundation
import WidgetKit

/// Keeps the Now Playing widget current, and carries out its buttons.
///
/// Writes a `NowPlayingSnapshot` and the cover to the App Group folder the
/// widget extension reads, and asks WidgetKit to reload when what the widget
/// shows has changed: the track, play or pause, or a seek. Progress between
/// those is the widget's own to draw. Does nothing in a build without an App
/// Group (`make run`, or one signed without a team).
@MainActor
final class WidgetPublisher {

    private let playback: PlaybackController
    private let artwork: (any ArtworkStore)?
    private let store: WidgetStore
    private var last: NowPlayingSnapshot?
    private var artworkTask: Task<Void, Never>?
    // Only touched on the main actor, and in deinit once nothing else can.
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init?(playback: PlaybackController, artwork: (any ArtworkStore)?) {
        guard let store = WidgetStore() else { return nil }
        self.playback = playback
        self.artwork = artwork
        self.store = store
        self.last = store.read()
        listen()
        if let pending = store.takePending() {
            // Launched by the widget. Give the restored queue a moment to load.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                self?.perform(pending)
            }
        }
    }

    deinit {
        artworkTask?.cancel()
        let center = DistributedNotificationCenter.default()
        for observer in observers { center.removeObserver(observer) }
    }

    // MARK: - Commands in

    private func listen() {
        let id = Bundle.main.bundleIdentifier ?? "com.formgeist.cadence"
        let center = DistributedNotificationCenter.default()
        for command in WidgetCommand.allCases {
            observers.append(center.addObserver(
                forName: command.notificationName(appBundleID: id), object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.perform(command) }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pauseOnQuit() }
        })
    }

    private func perform(_ command: WidgetCommand) {
        switch command {
        case .togglePlayPause: playback.togglePlayPause()
        case .next: playback.next()
        case .previous: playback.previous()
        }
        // The widget has already flipped play and pause in the shared
        // snapshot so the click shows at once. Compare against what it shows,
        // so a press that changed nothing (an empty queue) is put right.
        last = store.read() ?? last
        update()
    }

    // MARK: - State out

    /// Called on every Now Playing poll. Cheap when nothing has changed.
    func update(now: Date = .now) {
        guard let track = playback.currentTrack else {
            // Nothing loaded: the widget keeps the last track, as last played.
            if let last, last.isPlaying || last.isIdle != true { write(idle(last, at: now)) }
            return
        }

        var next = NowPlayingSnapshot(
            trackID: track.id.uuidString,
            title: track.title,
            artist: track.artist,
            album: track.albumTitle,
            isPlaying: playback.isPlaying,
            elapsed: playback.progress.elapsed,
            at: now,
            duration: track.duration)

        let trackChanged = last?.trackID != next.trackID
        if !trackChanged, let last {
            next.coverID = last.coverID
            next.coverLuminance = last.coverLuminance
            // Only a change the widget would show: play state, or a position
            // more than two seconds from where its clock says it is.
            let drift = abs(last.elapsed(at: now) - next.elapsed)
            guard last.isPlaying != next.isPlaying || last.isIdle == true || drift > 2 else { return }
        }

        write(next)
        if trackChanged { loadCover(for: track) }
    }

    private func loadCover(for track: Track) {
        artworkTask?.cancel()
        guard let artwork, let artworkID = track.artworkID else { return }
        artworkTask = Task { [weak self] in
            guard let data = try? await artwork.thumbnail(for: artworkID, maxPixelSize: 600),
                  !Task.isCancelled else { return }
            let luminance = await Task.detached { CoverTone.luminance(ofImageData: data) }.value
            guard let self, var current = self.last, current.trackID == track.id.uuidString else { return }
            self.store.writeCover(data)
            current.coverID = "\(artworkID)"
            current.coverLuminance = luminance
            self.write(current)
        }
    }

    private func pauseOnQuit() {
        guard let last else { return }
        write(idle(last, at: .now))
    }

    private func idle(_ snapshot: NowPlayingSnapshot, at date: Date) -> NowPlayingSnapshot {
        var idle = snapshot
        idle.elapsed = snapshot.elapsed(at: date)
        idle.at = date
        idle.isPlaying = false
        idle.isIdle = true
        return idle
    }

    private func write(_ snapshot: NowPlayingSnapshot) {
        last = snapshot
        store.write(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: CadenceWidgetKind.nowPlaying)
    }
}
