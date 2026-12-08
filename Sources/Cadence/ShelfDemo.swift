import SwiftUI
import AppKit
import CadenceCore
import CadenceDesign
import CadenceLibrary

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
        retained = [container, window]

        // The app's own window, if SwiftUI opened one, holds the preview
        // library; this one replaces it.
        for other in NSApp.windows where other !== window { other.close() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
