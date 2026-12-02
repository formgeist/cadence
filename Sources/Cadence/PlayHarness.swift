import Foundation
import CadenceCore
import CadenceLibrary
import CadenceAudio
import MediaPlayer

/// `Cadence --play <file-or-folder>` — drives real playback and reports what
/// happened, without a window.
///
/// This answers two of PLAN.md §3's four questions as far as a machine can.
/// Position advancing proves frames are actually being rendered to a device;
/// reaching the second track without the controller restarting it proves the
/// gapless handshake fires on real files. Whether the seam is *audible* still
/// needs ears — put on headphones and run this against a live album.
///
/// `--remote` plays the same files as if they were on another Mac: each is
/// given a `cadence-remote://` location and handed over by a source that
/// waits a moment first, as a download would. That runs the engine's fetch
/// path through the real controller without a server.
@MainActor
enum PlayHarness {

    struct Options {
        var target: URL
        /// How close to the end of the first track to start, so the handoff
        /// happens within seconds rather than minutes.
        var lead: TimeInterval
        /// Play the files through a stand-in for another Mac's library.
        var remote: Bool
    }

    static func parse(_ arguments: [String]) -> Options? {
        guard let flag = arguments.firstIndex(of: "--play") else { return nil }
        let next = arguments.index(after: flag)
        guard arguments.indices.contains(next), !arguments[next].hasPrefix("--") else {
            FileHandle.standardError.write(Data("--play needs a file or folder\n".utf8))
            return nil
        }
        var lead: TimeInterval = 6
        if let leadFlag = arguments.firstIndex(of: "--lead") {
            let value = arguments.index(after: leadFlag)
            if arguments.indices.contains(value), let parsed = Double(arguments[value]) {
                lead = parsed
            }
        }
        return Options(
            target: URL(fileURLWithPath:
                (arguments[next] as NSString).expandingTildeInPath),
            lead: lead,
            remote: arguments.contains("--remote"))
    }

    static func run(_ options: Options) async throws -> Int32 {
        let router = AppContainer.metadataRouter

        var files: [URL]
        if options.target.hasDirectoryPath {
            files = LibraryScanner.audioFiles(
                in: options.target, extensions: router.supportedExtensions)
        } else {
            files = [options.target]
        }
        guard !files.isEmpty else {
            print("No audio files at \(options.target.path)")
            return 1
        }
        files = Array(files.prefix(2))

        // Prefer the library's copy of each track: it carries the artworkID
        // the scanner assigned, which is what Now Playing needs. Reading the
        // file directly gives correct tags but no artwork reference, so a
        // harness that only did that would report a gap the app does not have.
        var tracks: [Track] = []
        for url in files {
            guard let reader = router.reader(for: url),
                  let track = try? await reader.readTrack(at: url) else { continue }
            tracks.append(track)
        }
        if let stored = try? await storedTracks(for: files), !stored.isEmpty {
            tracks = files.compactMap { url in
                stored[url] ?? tracks.first { $0.url == url }
            }
        }
        guard !tracks.isEmpty else {
            print("Could not read metadata for \(files[0].lastPathComponent)")
            return 1
        }

        for track in tracks {
            print("  \(track.title) — \(track.artist)  "
                + "\(DurationFormat.clock(track.duration))  \(track.format.badgeDescription)")
        }
        print("")

        let engine: SFBPlayerEngine
        if options.remote {
            let source = StandInRemoteSource(tracks)
            tracks = source.tracks
            engine = SFBPlayerEngine(source: source)
            print("  as remote tracks, each arriving after \(StandInRemoteSource.delay)\n")
        } else {
            engine = SFBPlayerEngine()
        }
        let first = tracks[0]
        let controller = PlaybackController(engine: engine)

        // Attached so the same run exercises phase 5's system integration.
        // There is no public way to read Now Playing back from another
        // process, so this confirms what Cadence publishes — not what
        // Control Center renders. Pressing a media key tests that.
        let artwork = try? DiskArtworkStore.makeDefault()
        let nowPlaying = NowPlayingCoordinator(playback: controller, artwork: artwork)
        defer { _ = nowPlaying }

        controller.play(first, in: tracks)

        // Start near the end so the transition to track two happens inside the
        // observation window.
        if tracks.count > 1, first.duration > options.lead + 2 {
            // Give the engine a moment to open the device before seeking.
            try await Task.sleep(for: .milliseconds(400))
            controller.seek(to: first.duration - options.lead)
        }

        var lastState = ""
        var lastTrack = ""
        var positions: [TimeInterval] = []
        var sawSecondTrack = false
        var restarted = false

        let deadline = ContinuousClock().now + .seconds(Int(options.lead) + 6)
        while ContinuousClock().now < deadline {
            try await Task.sleep(for: .milliseconds(250))

            let state = describe(controller.state)
            let title = controller.currentTrack?.title ?? "—"

            if title != lastTrack, !lastTrack.isEmpty {
                sawSecondTrack = true
                // A gapless handoff resumes near zero on the new track. A
                // restart of the *same* track would show as no title change,
                // so what is being checked here is that the controller followed
                // the engine rather than issuing a fresh play.
                print("  → moved to \"\(title)\" at \(String(format: "%.2f", controller.progress.elapsed))s")
            }
            if state != lastState {
                print("  state: \(state)")
                if state == "playing", sawSecondTrack, controller.progress.elapsed > 2 {
                    restarted = true
                }
            }
            lastState = state
            lastTrack = title
            positions.append(controller.progress.elapsed)

            if case .failed(let error) = controller.state {
                print("\n  ✗ \(error.message)")
                return 1
            }
        }
        reportNowPlaying()
        controller.stop()

        let advanced = zip(positions, positions.dropFirst()).contains { $0 < $1 }
        print("""

            position advanced:   \(advanced ? "yes — frames are rendering" : "NO")
            reached next track:  \(sawSecondTrack ? "yes" : (tracks.count > 1 ? "no" : "n/a — one file"))
            gapless handoff:     \(sawSecondTrack && !restarted ? "engine-driven" : (sawSecondTrack ? "controller restarted it" : "not observed"))
            """)
        return advanced ? 0 : 1
    }

    /// Looks the files up in whichever library the app would open.
    private static func storedTracks(for files: [URL]) async throws -> [URL: Track] {
        let store = try SQLiteLibraryStore(url: try AppContainer.libraryURL())
        let wanted = Set(files)
        return try await store.allTracks()
            .filter { wanted.contains($0.url) }
            .reduce(into: [:]) { $0[$1.url] = $1 }
    }

    private static func reportNowPlaying() {
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        let state = MPNowPlayingInfoCenter.default().playbackState
        let commands = MPRemoteCommandCenter.shared()

        func text(_ key: String) -> String { info?[key] as? String ?? "—" }

        print("")
        print("Now Playing")
        print("  title:     \(text(MPMediaItemPropertyTitle))")
        print("  artist:    \(text(MPMediaItemPropertyArtist))")
        print("  album:     \(text(MPMediaItemPropertyAlbumTitle))")
        let duration = info?[MPMediaItemPropertyPlaybackDuration] as? Double ?? 0
        print("  duration:  \(DurationFormat.clock(duration))")
        print("  artwork:   \(info?[MPMediaItemPropertyArtwork] != nil ? "attached" : "none")")
        print("  state:     \(state == .playing ? "playing" : "paused/stopped")")
        print("  commands:  play/pause \(commands.togglePlayPauseCommand.isEnabled)"
            + ", next \(commands.nextTrackCommand.isEnabled)"
            + ", previous \(commands.previousTrackCommand.isEnabled)"
            + ", scrub \(commands.changePlaybackPositionCommand.isEnabled)")
    }

    private static func describe(_ state: PlaybackState) -> String {
        switch state {
        case .idle: "idle"
        case .loading: "loading"
        case .playing: "playing"
        case .paused: "paused"
        case .failed: "failed"
        }
    }
}

/// Hands the engine local files for made-up remote locations, after a
/// short wait, for `--play --remote`.
private struct StandInRemoteSource: TrackSource {
    static let delay = Duration.milliseconds(300)

    let tracks: [Track]
    private let files: [URL: URL]

    init(_ tracks: [Track]) {
        var files: [URL: URL] = [:]
        self.tracks = tracks.map { track in
            var remote = track
            remote.url = URL(string: "cadence-remote://song/tr-\(track.id.uuidString.lowercased())"
                             + "?suffix=\(track.url.pathExtension.lowercased())")!
            files[remote.url] = track.url
            return remote
        }
        self.files = files
    }

    func fileURL(for location: URL) async throws -> URL {
        try await Task.sleep(for: Self.delay)
        guard let file = files[location] else { throw PlaybackError.engine("Unknown track") }
        return file
    }
}
