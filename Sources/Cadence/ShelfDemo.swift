import SwiftUI
import AppKit
import CadenceCore
import CadenceDesign
import CadenceLibrary
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

/// Opens the Albums tab's record shelf in a window, on the showcase library
/// with its generated covers, to try the shelf by hand:
///
/// ```bash
/// Scripts/run-dev.sh --shelf-demo
/// ```
///
/// Never touches the real library. The showcase has a couple of dozen
/// records, and a shelf only feels like one with a few hundred, so each
/// record is pressed again in other years, added across two years of months.
@MainActor
enum ShelfDemo {
    static let flag = "--shelf-demo"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    private static var retained: [AnyObject] = []

    static func open() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-shelf-demo-\(UUID().uuidString)", isDirectory: true)
        let artwork = try DiskArtworkStore(root: scratch)
        let (tracks, playlists) = try await Showcase.makeLibrary(artwork: artwork)

        let pressings = 10
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = Date()
        var many: [Track] = []
        for pressing in 0..<pressings {
            for track in tracks {
                var copy = track
                copy.id = UUID()
                copy.year = (track.year ?? 2000) + pressing
                copy.url = track.url.deletingLastPathComponent()
                    .appendingPathComponent("\(pressing)-\(track.url.lastPathComponent)")
                // Stable per album, spread over the last two years.
                let seed = abs((track.albumTitle + "\(pressing)").hashValue)
                copy.dateAdded = calendar.date(byAdding: .day, value: -(seed % 730), to: now) ?? now
                many.append(copy)
            }
        }

        let store = InMemoryLibraryStore(tracks: many, playlists: playlists)
        let container = AppContainer(mode: .preview, store: store, artwork: artwork)
        await container.model.load()
        container.model.albumSort = .recentlyAdded
        container.model.tab = .albums
        container.model.libraryAlbumLayout = .shelf
        container.model.libraryAlbumShelfPosition = container.model.albums.dropFirst(60).first?.key

        let recorder = ProcessInfo.processInfo.environment["CADENCE_SHELF_TOUR"]
            .map { ShelfTourRecorder(folder: URL(fileURLWithPath: $0)) }
        let tour = recorder.map { recorder in
            RecordShelfTour(frameReady: { frame in await recorder.capture(frame) },
                            finished: { recorder.finish() })
        }

        let view = RootView()
            .environment(container.model)
            .environment(container.playback)
            .environment(container.importer)
            .environment(container.artworkLoader)
            .environment(container.textEntry)
            .environment(container.searchFocus)
            .environment(container.scrobble)
            .environment(container.playLog)
            .environment(container.discovery)
            .environment(container.sharing)
            .environment(container.library)
            .environment(container.spotify)
            // `CADENCE_SHELF_HOVER=<n>` opens the record n places right of
            // the middle as if the pointer were on it, for checking the
            // hover from a screenshot.
            .environment(\.recordShelfPreviewHover,
                         ProcessInfo.processInfo.environment["CADENCE_SHELF_HOVER"].flatMap { Int($0) })
            // `CADENCE_SHELF_TOUR=<folder>` plays a scripted tour and
            // writes each frame there as a PNG, then quits.
            .environment(\.recordShelfTour, tour)
            .preferredColorScheme(.dark)
            .background(Tokens.Palette.surface)

        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Tokens.Layout.defaultWindow),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable,
                                          .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Cadence — Shelf Demo"
        window.contentView = NSHostingView(rootView: view)
        window.isReleasedWhenClosed = false
        window.center()
        recorder?.windowID = CGWindowID(window.windowNumber)
        retained = [container, window]

        // The app's own window, if SwiftUI opened one, holds the preview
        // library; this one replaces it.
        for other in NSApp.windows where other !== window { other.close() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Captures the demo window once per tour frame, numbered PNGs in a folder:
/// `ffmpeg -framerate 30 -i %04d.png` makes the video. Frame by frame, not
/// a live recording, so the video is smooth however slowly the Mac draws
/// (it draws a few frames a second behind a locked screen).
@MainActor
final class ShelfTourRecorder {
    let folder: URL
    var windowID: CGWindowID = 0
    private var window: SCWindow?

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func capture(_ frame: Int) async {
        // Time for the frame's state to draw and reach the window server.
        try? await Task.sleep(for: .milliseconds(160))
        do {
            if window == nil {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false, onScreenWindowsOnly: false)
                window = content.windows.first { $0.windowID == windowID }
            }
            guard let window else { return }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int(window.frame.width * scale)
            config.height = Int(window.frame.height * scale)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                   configuration: config)
            let url = folder.appendingPathComponent(String(format: "%04d.png", frame))
            if let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                                 UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, image, nil)
                CGImageDestinationFinalize(destination)
            }
        } catch {
            FileHandle.standardError.write(Data("frame \(frame) failed: \(error)\n".utf8))
        }
    }

    func finish() {
        print("Tour frames written to \(folder.path)")
        exit(0)
    }
}
