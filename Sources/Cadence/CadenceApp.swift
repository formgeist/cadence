import SwiftUI
import CadenceDesign
import AppKit
import CadenceCore
import CadenceLibrary
import CadenceAudio
import CadenceRemote
import MediaPlayer

/// The composition root. Everything the app depends on is built here and handed
/// down through the environment, so no view ever reaches for a concrete type —
/// see PLAN.md §5.
@MainActor
final class AppContainer {
    enum Mode {
        /// The real database and artwork cache, in their usual locations.
        case live
        /// PreviewData in memory — design review and snapshots.
        case preview
    }

    let playback: PlaybackController
    let model: AppModel
    let importer: LibraryImporter
    let artworkLoader: ArtworkLoader
    /// Scrobbles what gets listened to — issue #95. Observes `playback`; the
    /// controller stays unaware of it, same as `nowPlaying`.
    let scrobble: ScrobbleController
    let playLog: PlayLogController
    /// Similar artists and albums for the detail pages, with Last.fm's
    /// answers folded in when the listener has turned that on.
    let discovery: DiscoveryController
    /// File ▸ Import Spotify Playlist…, and the Spotify sign-in behind it.
    let spotify: SpotifyImporter
    /// The library server's switch, state and paired devices. Starts nothing
    /// by being built: see `SharingController.resumeIfEnabled`.
    let sharing: SharingController
    /// The MCP endpoint for agents on this Mac. Nil unless this Mac's own
    /// library opened: an agent never writes to a paired Mac's library or
    /// the preview one. Starts nothing by being built.
    let agents: AgentAccessController?
    /// Which library is showing, the paired Mac, and pairing with one.
    let library: LibrarySourceController
    /// Whether a text field has the keyboard, so the menu bar can get out of
    /// its way — see `TextEntryMonitor`.
    let textEntry: TextEntryMonitor
    /// The other direction: lets ⌘K ask the search field to take the
    /// keyboard — see `SearchFocusRequester`.
    let searchFocus = SearchFocusRequester()
    /// Held for the process lifetime: access must stay open for playback, not
    /// just for the import that first granted it.
    let folders: SecurityScopedFolders

    /// Publishes to Control Center and takes the media keys. Held for the
    /// process lifetime; releasing it would hand the keys back.
    private(set) var nowPlaying: NowPlayingCoordinator?

    /// Feeds the scanner from FSEvents instead of waiting for ⌘R — issue #5.
    /// Held for the process lifetime, same reasoning as `nowPlaying`: an
    /// FSEventStream that gets released stops reporting.
    private(set) var watcher: FolderWatchCoordinator?

    /// True while playback is the mock clock rather than a decoder. The
    /// interface says so rather than pretending, because a transport that
    /// moves in silence otherwise looks like a bug.
    let isSilentPlayback: Bool

    /// FLAC goes to the pure-Swift reader, which is faster and needs no audio
    /// library; everything else SFB can decode goes to SFB. Layering in that
    /// order means the FLAC reader wins where both could serve.
    static var metadataRouter: MetadataRouter {
        MetadataRouter(SFBMetadataReader(),
                       extensions: SFBMetadataReader.supportedExtensions)
            .merging(LibraryScanner.flacOnly)
    }

    /// `--library <path>` points the app at a scratch database instead of the
    /// real one. Useful for trying an import without disturbing your library.
    static func libraryURL() throws -> URL {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--library") {
            let value = arguments.index(after: flag)
            if arguments.indices.contains(value) {
                return URL(fileURLWithPath:
                    (arguments[value] as NSString).expandingTildeInPath)
            }
        }
        return try SQLiteLibraryStore.defaultURL()
    }

    /// The container the app is built with. A headless run (`--snapshot`,
    /// `--scan`, `--serve` and the rest) gets the in-memory preview one: it
    /// exits before any window opens, and the live container reads the
    /// Last.fm and Spotify items from the keychain as it is built. After a
    /// rebuild that read stops at a password prompt nobody is looking at, so
    /// `make shots` and friends hung. The harnesses that need the real
    /// library open it themselves.
    static func forLaunch(arguments: [String] = CommandLine.arguments) -> AppContainer {
        AppContainer(mode: isHeadless(arguments) ? .preview : .live)
    }

    /// The flags that run Cadence without a window.
    nonisolated static let headlessFlags: Set<String> = [
        "--snapshot", "--scan", "--serve", "--share-demo", "--bench", "--a11y",
        "--play", "--audio-check", "--fonts", "--shelf-demo",
    ]

    nonisolated static func isHeadless(_ arguments: [String]) -> Bool {
        arguments.contains { headlessFlags.contains($0) }
    }

    /// `store` stands in for the preview library, so a snapshot can render a
    /// library that is empty — or has no playlists — without a second
    /// composition root. `artwork` gives preview mode covers to draw, which
    /// the showcase screenshots need and design QA does not.
    init(mode: Mode = .live, store previewStore: (any LibraryStore)? = nil,
         artwork previewArtwork: DiskArtworkStore? = nil) {
        textEntry = TextEntryMonitor()

        // This Mac's library, or the paired Mac's. Preview mode is always
        // the preview library. A paired library whose caches cannot be
        // opened falls back to this Mac's, with the reason on screen.
        var remote: RemoteLibrarySession?
        var remoteFailure: String?
        if mode == .live, case (.pairedMac, let credentials?) = LibraryChoice.current() {
            do {
                remote = try RemoteLibrarySession(credentials: credentials)
            } catch {
                remoteFailure = "Could not open \(credentials.server.name)'s library: "
                    + error.localizedDescription
            }
        }

        // Preview mode keeps everything in memory, the same way it keeps the
        // mock engine — snapshots and design review should never touch the
        // user's real defaults.
        let settings: any SettingsStore
        switch mode {
        case .live where remote != nil:
            settings = PerLibrarySettingsStore(
                shared: UserDefaultsSettingsStore(),
                library: UserDefaultsSettingsStore(prefix: RemoteLibrarySession.settingsPrefix))
        case .live: settings = UserDefaultsSettingsStore()
        case .preview: settings = InMemorySettingsStore()
        }

        // The line PLAN.md §4 was written around: swapping the engine touches
        // nothing above this point. Preview mode keeps the mock so snapshots
        // and design review never open an audio device.
        switch mode {
        case .live:
            // The paired Mac's tracks are downloaded before they play; this
            // Mac's are files already.
            let source: any TrackSource = remote?.tracks ?? LocalTrackSource()
            playback = PlaybackController(engine: SFBPlayerEngine(source: source),
                                          settings: settings)
            isSilentPlayback = false
        case .preview:
            playback = PlaybackController(engine: MockPlayerEngine(), settings: settings)
            isSilentPlayback = true
        }
        // Lets the dock menu drive playback, and lets `applicationWillTerminate`
        // flush the queue's position before quit — see #42.
        AppDelegate.playback = playback

        // Scrobbling — see #95. Preview mode gets a mock so snapshots and
        // design review never reach the network or the keychain.
        let scrobbler: any Scrobbler
        let keychain: any CadenceCore.KeychainStore
        switch mode {
        case .live:
            scrobbler = LastFMScrobbler(apiKey: LastFMCredentials.apiKey,
                                        sharedSecret: LastFMCredentials.sharedSecret)
            keychain = KeychainStore()
        case .preview:
            // Signed in to a fake service, so design review and SwiftUI
            // previews see the connected state rather than "not configured".
            scrobbler = MockScrobbler(serviceName: "Last.fm", configured: true)
            let previewKeychain = InMemoryKeychainStore()
            previewKeychain.set("preview-session", forAccount: "Last.fm")
            keychain = previewKeychain
            settings.set(true, forKey: .scrobblingEnabled)
            settings.set("preview-listener", forKey: .scrobbleUsername)
        }
        scrobble = ScrobbleController(scrobbler: scrobbler, keychain: keychain, settings: settings)
        AppDelegate.scrobble = scrobble

        // Preview mode has no Spotify app, so it never reaches the network.
        switch mode {
        case .live:
            spotify = SpotifyImporter(
                api: SpotifyAPI(clientID: SpotifyCredentials.clientID,
                                redirectURI: SpotifyImporter.redirectURI),
                keychain: KeychainStore(service: "com.formgeist.cadence.spotify"))
        case .preview:
            spotify = SpotifyImporter(
                api: SpotifyAPI(clientID: "", redirectURI: SpotifyImporter.redirectURI),
                keychain: InMemoryKeychainStore())
        }

        // Where the listening history is kept: the library database when it
        // opened, memory otherwise (preview mode, or a failed open).
        var playLogStore: any PlayLogStore = InMemoryPlayLogStore(
            plays: mode == .preview ? PreviewData.playHistory() : [])
        // Last.fm's similar-artist answers are kept in the library database
        // beside the history; memory when that did not open.
        var similarCache: any SimilarArtistCache = InMemorySimilarArtistCache()
        // The server reads the real database and nothing else. Until that
        // has opened there is nothing to share.
        var sharingBackend: any SharingBackend = UnavailableSharingBackend()
        // Only for the local database, made once the model exists.
        var agentsController: AgentAccessController?

        switch mode {
        case .live where remote != nil:
            // The paired Mac's library: nothing to scan or watch, and nothing
            // to share. Playlists, likes, memories and catalogs can be
            // changed when that Mac allows it; history is kept on this Mac.
            let remote = remote!
            // Its own, always empty, list of folders: this Mac's folders are
            // not opened, and everything offered for them stays hidden.
            let scoped = SecurityScopedFolders(defaultsKey: "CadencePairedMacBookmarks")
            folders = scoped
            playLogStore = remote.history
            similarCache = remote.history
            // No artwork store: covers can be read but not set, which is
            // what hides the image editors. Memories are the paired Mac's.
            model = AppModel(store: remote.library, settings: settings, memories: remote.library,
                             lyrics: remote.library, histories: remote.library)
            model.pairedMacName = remote.macName
            importer = LibraryImporter(scanner: nil, bookmarks: scoped)
            artworkLoader = ArtworkLoader(store: remote.artwork)
            nowPlaying = NowPlayingCoordinator(playback: playback, artwork: remote.artwork)

        case .live:
            // A database that cannot be opened must not take the app down with
            // it; falling back to the preview library keeps the window usable
            // and puts the reason on screen.
            let scoped = SecurityScopedFolders()
            folders = scoped
            do {
                let store = try SQLiteLibraryStore(url: try Self.libraryURL())
                playLogStore = MockPlayLogStore.isRequested
                    ? MockPlayLogStore(library: store) : store
                similarCache = store
                let artwork = try DiskArtworkStore.makeDefault()
                let backend = LiveSharingBackend(library: store, artwork: artwork)
                sharingBackend = backend
                let scanner = LibraryScanner(
                    store: store, artwork: artwork, router: Self.metadataRouter)
                model = AppModel(store: store, settings: settings, artwork: artwork,
                                 memories: store, lyrics: store, histories: store)
                // An edit from a paired device shows here as an agent's does:
                // the changed part is read again and the banner says who.
                Task { [model] in
                    await backend.onEdits { change, notice in
                        await model.applyChange(AppModel.LibraryParts(change.parts), notice: notice)
                    }
                }
                // A device that a paired one vouched for waits for the user
                // here before it gets a key.
                Task { await backend.onDeviceClaim { await DeviceClaimPrompt.ask($0) } }
                agentsController = AgentAccessController(
                    library: store, model: model, settings: settings,
                    keychain: KeychainStore(service: AgentAccessController.keychainService))
                // Removing a track from the library can orphan its cover the
                // same way a deleted file does — see pruneOrphanedArtwork's
                // own reasoning (#40). AppModel only knows the store
                // protocol, so the scanner that already holds both halves is
                // handed over as a closure rather than widening it.
                model.pruneArtwork = { [scanner] in try? await scanner.pruneOrphanedArtwork() }
                importer = LibraryImporter(scanner: scanner, bookmarks: scoped)
                artworkLoader = ArtworkLoader(store: artwork)
                // A user-set artist image is referenced the instant its bytes
                // land, so a redraw racing the write can leave the loader
                // holding a stale miss for it — clear that once the write settles.
                model.refreshArtwork = { [artworkLoader] id in artworkLoader.forget(id) }
                nowPlaying = NowPlayingCoordinator(playback: playback, artwork: artwork)

                let coordinator = FolderWatchCoordinator(importer: importer, bookmarks: scoped)
                watcher = coordinator
                importer.onFolderAdded = { [weak coordinator] url in coordinator?.folderAdded(url) }
                importer.onFolderForgotten = { [weak coordinator] url in coordinator?.folderRemoved(url) }

                // Lets Preferences drop a folder — the bookmark side is the
                // importer's, the tracks-and-reload side is the model's. See #33.
                model.forgetFolder = { [importer] url in importer.forget(url) }
            } catch {
                model = AppModel(store: PreviewData.store(), settings: settings)
                model.storeFailure = error.localizedDescription
                importer = LibraryImporter(scanner: nil, bookmarks: scoped)
                artworkLoader = ArtworkLoader(store: nil)
            }

        case .preview:
            folders = SecurityScopedFolders(defaultsKey: "CadencePreviewBookmarks")
            model = AppModel(store: previewStore ?? PreviewData.store(), settings: settings,
                             artwork: previewArtwork,
                             memories: InMemoryMemoryStore(memories: PreviewData.memories()),
                             lyrics: InMemoryLyricsStore(lyrics: PreviewData.lyrics()),
                             histories: InMemoryAlbumHistoryStore(
                                histories: PreviewData.albumHistories()))
            importer = LibraryImporter(scanner: nil, bookmarks: folders)
            artworkLoader = ArtworkLoader(store: previewArtwork)
            sharingBackend = PreviewSharingBackend()
        }

        library = LibrarySourceController(active: remote == nil ? .thisMac : .pairedMac,
                                          session: remote,
                                          store: mode == .live ? PairedMacStore() : nil)
        if let remoteFailure { model.storeFailure = remoteFailure }
        if let remote {
            remote.onReconnected = { [weak model = self.model] in
                Task { await model?.load() }
            }
            remote.onLibraryChanged = { [weak model = self.model] in
                Task { await model?.load() }
            }
            model.pairedMacTakesEdits = remote.takesEdits
            remote.onTakesEditsChanged = { [weak model = self.model] takes in
                model?.pairedMacTakesEdits = takes
            }
            remote.onEditsSent = { [weak model = self.model, macName = remote.macName] outcome in
                guard let model else { return }
                if let message = RemoteLibrarySession.message(for: outcome, macName: macName) {
                    model.actionError = message
                }
                // Refused edits leave the queue, and what the Mac has shows
                // instead of them.
                if case .sent(let report) = outcome, !report.refused.isEmpty {
                    Task { await model.load() }
                }
            }
            remote.start()
        }

        switch mode {
        case .live:
            sharing = SharingController(backend: sharingBackend, settings: settings)
        case .preview:
            // On, with made-up devices and a made-up name: design review sees
            // the full rows, and a screenshot never shows this Mac's own name.
            settings.set(true, forKey: .librarySharingEnabled)
            sharing = SharingController(backend: sharingBackend, settings: settings,
                                        computerName: "Studio Mac",
                                        hostProvider: { "studio-mac.local" })
            sharing.resumeIfEnabled()
        }
        AppDelegate.sharing = sharing
        agents = agentsController
        AppDelegate.agents = agentsController

        // Play history is recorded here, not inside `PlaybackController`,
        // which knows nothing about `AppModel` or persistence — see #72. The
        // same start event feeds the scrobbler's "now playing" update (#95).
        playLog = PlayLogController(store: playLogStore)
        playback.onTrackStarted = { [weak model = self.model, weak scrobble = self.scrobble,
                                     weak playLog = self.playLog,
                                     weak playback = self.playback] track in
            model?.recordPlayed(track, from: playback?.startedFromPlaylist)
            scrobble?.trackStarted(track)
            playLog?.trackStarted(track)
        }

        // Preview mode has no lookup, so design review never reaches Deezer.
        let lookup: SimilarArtistLookup? = switch mode {
        case .live:
            SimilarArtistLookup(source: DeezerSimilarArtists(), cache: similarCache)
        case .preview: nil
        }
        discovery = DiscoveryController(model: model, playLog: playLog, settings: settings,
                                        lookup: lookup)

        // Starts the poll loop and retries anything held from last launch.
        scrobble.observe(playback)
        playLog.observe(playback)
    }
}

/// Wraps a closure as a menu item target, since NSMenuItem wants a selector.
@MainActor
final class DockAction: NSObject {
    private let handler: () -> Void
    private static var retained: [DockAction] = []

    private init(handler: @escaping () -> Void) { self.handler = handler }

    static func item(_ title: String, handler: @escaping () -> Void) -> NSMenuItem {
        let action = DockAction(handler: handler)
        // The menu does not own its targets, so they have to be kept alive.
        retained.append(action)
        if retained.count > 12 { retained.removeFirst(retained.count - 12) }

        let item = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: "")
        item.target = action
        return item
    }

    @objc private func fire() { handler() }
}

@main
struct CadenceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var container = AppContainer.forLaunch()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(container.model)
                .environment(container.playback)
                .environment(container.importer)
                .environment(container.artworkLoader)
                .environment(container.textEntry)
                .environment(container.searchFocus)
                .environment(container.scrobble)
                .environment(container.playLog)
                .environment(container.discovery)
                .environment(container.spotify)
                .environment(container.sharing)
                .environment(container.agents)
                .environment(container.library)
                // A `cadence://pair` link, opened from Messages or Safari.
                // Preferences asks before pairing: a link is input from
                // outside, and pairing switches the library.
                .onOpenURL { url in
                    // The scheme also carries the Spotify sign-in's
                    // callback, which its own session handles.
                    guard url.host == "pair" else { return }
                    container.library.open(url)
                    if container.model.screen != .settings { container.model.show(.settings) }
                }
                .environment(\.isSilentPlayback, container.isSilentPlayback)
                .frame(minWidth: Tokens.Layout.minWindow.width,
                       minHeight: Tokens.Layout.minWindow.height)
                .preferredColorScheme(.dark)
                .background(WindowChromeConfigurator())
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(Tokens.Layout.defaultWindow)
        .commands { CadenceCommands(container: container) }

        MenuBarExtra {
            MenuBarPlaybackView()
                .environment(container.playback)
                .environment(container.artworkLoader)
        } label: {
            MenuBarLabel()
                .environment(container.playback)
                .environment(container.artworkLoader)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Media keys, Control Center and the dock menu are phase 5. What is here is
/// the part that costs nothing now and is irritating to live without: the
/// transport on the keyboard.
struct CadenceCommands: Commands {
    let container: AppContainer
    @AppStorage(NowPlayingLayout.usesMiniPlayerKey) private var usesMiniPlayer = false

    var body: some Commands {
        // Preferences is a page in the window now, not a separate `Settings`
        // scene — but the app menu's ⌘, item should still land on it. Replacing
        // `.appSettings` keeps the item where macOS users expect it and points
        // it at the navigation instead.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                if container.model.screen != .settings {
                    container.model.show(.settings)
                }
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(after: .newItem) {
            // ⇧⌘N rather than Music.app's ⌘N: a WindowGroup gives SwiftUI a
            // free New Window on ⌘N, and it wins the binding, so a New
            // Playlist item claiming it is a menu entry that silently does
            // something else. Taking ⌘N means dropping New Window with
            // `CommandGroup(replacing: .newItem)` — worth doing, since both
            // windows share one AppModel and mirror each other, but that is a
            // decision about the app rather than about playlists.
            // Another Mac's library is changed from here only when it allows.
            let canEdit = container.model.canEditLibrary

            Button("New Playlist…") {
                container.model.naming = .create(seed: [])
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(!canEdit)

            Button("Import Spotify Playlist…") {
                container.model.isImportingSpotifyPlaylist = true
            }
            .disabled(!canEdit)

            Button("Add Music Folder…") {
                guard let folder = container.importer.chooseFolder() else { return }
                container.importer.importFolders([folder]) {
                    Task { await container.model.load() }
                }
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!canEdit)

            Button("Rescan Library") {
                container.importer.rescanAll {
                    Task { await container.model.load() }
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(container.importer.folders.isEmpty)

            // The way back from artwork that is no longer on disk. An ordinary
            // rescan skips every file whose size and mtime are unchanged, which
            // after a lost cover is all of them — so it walks the library and
            // re-reads nothing. Slow enough to be worth its own item rather
            // than being what ⌘R does.
            Button("Rescan Library, Re-reading Every File") {
                container.importer.rescanAllForcingReread {
                    Task { await container.model.load() }
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(container.importer.folders.isEmpty)
        }

        CommandMenu("Playback") {
            // The app's only owner of bare Space. A menu key equivalent is
            // dispatched before the key window's responder chain sees the
            // event, so this item would otherwise eat every space typed into
            // the search field or the playlist name sheet. Disabled — not
            // unbound — while one of them has the keyboard: a disabled item
            // does not claim its key equivalent, and the keystroke carries on
            // down to the field.
            Button(container.playback.isPlaying ? "Pause" : "Play") {
                container.playback.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            // An open Cadence menu owns the keyboard for the same reason a
            // focused text field does: the key equivalent is dispatched before
            // any window sees the event, so Space would toggle the transport
            // from behind the menu. A disabled item does not claim its key
            // equivalent, and the keystroke reaches the menu instead.
            .disabled(container.textEntry.isEditing || MenuPresenter.shared.isPresenting)

            Button("Next Track") { container.playback.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)

            Button("Previous Track") { container.playback.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)

            Divider()

            Button("Volume Up") { container.playback.volume = min(1, container.playback.volume + 0.05) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Volume Down") { container.playback.volume = max(0, container.playback.volume - 0.05) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button(container.playback.isMuted ? "Unmute" : "Mute") {
                container.playback.isMuted.toggle()
            }
            .keyboardShortcut("m", modifiers: [.command, .control])

            Divider()

            Button("Shuffle") { container.playback.toggleShuffle() }
                .keyboardShortcut("s", modifiers: [.command, .shift])

            Button("Repeat") { container.playback.cycleRepeat() }
                .keyboardShortcut("r", modifiers: [.command, .shift])

            Divider()

            // Same as the die beside the search field, which rolls too.
            Button("Just Play Something") {
                container.model.justPlaySomething(on: container.playback)
            }
            .keyboardShortcut("j", modifiers: .command)
            .disabled(container.model.albums.isEmpty)

            Button(container.playback.currentTrack.map { container.model.isLiked($0) } == true
                   ? "Remove from \(AppModel.likedSongsName)"
                   : "Add to \(AppModel.likedSongsName)") {
                guard let track = container.playback.currentTrack else { return }
                Task { await container.model.toggleLike(track, announce: true) }
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(container.playback.currentTrack == nil || !container.model.canEditLibrary)

            Divider()

            Picker("ReplayGain", selection: Binding(
                get: { container.playback.replayGainMode },
                set: { container.playback.replayGainMode = $0 }
            )) {
                ForEach(ReplayGainMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
        }

        CommandGroup(replacing: .toolbar) {
            Button("Home") { container.model.show(.library); container.model.tab = .home }
                .keyboardShortcut("1", modifiers: .command)
            Button("Artists") { container.model.show(.library); container.model.tab = .artists }
                .keyboardShortcut("2", modifiers: .command)
            Button("Albums") { container.model.show(.library); container.model.tab = .albums }
                .keyboardShortcut("3", modifiers: .command)
            Button("Genres") { container.model.show(.library); container.model.tab = .genres }
                .keyboardShortcut("4", modifiers: .command)
            Button("Playlists") { container.model.show(.library); container.model.tab = .playlists }
                .keyboardShortcut("5", modifiers: .command)
            Button("Catalogs") { container.model.show(.library); container.model.tab = .catalogs }
                .keyboardShortcut("6", modifiers: .command)
            Button("Memories") { container.model.show(.library); container.model.tab = .memories }
                .keyboardShortcut("7", modifiers: .command)
                .disabled(!container.model.canEditLibrary)

            Divider()

            // ⌘K rather than ⌘F: Full-Screen Artwork already sits on ⌃⌘F, and
            // ⌘K is the convention a lot of apps have converged on for
            // "focus search" — unclaimed here otherwise. See #72.
            Button("Search Library") {
                container.model.isSearching = true
                container.searchFocus.requestFocus()
            }
            .keyboardShortcut("k", modifiers: .command)

            Divider()

            Button(usesMiniPlayer ? "Show Now Playing Panel" : "Use Mini Player") {
                usesMiniPlayer.toggle()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])

            Button("Full-Screen Artwork") { container.model.isImmersive.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .control])
                .disabled(container.playback.currentTrack == nil)

            Button("Back") { container.model.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!container.model.canGoBack)

            Button("Forward") { container.model.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!container.model.canGoForward)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {

    /// Set by the app so the dock menu can drive playback. Main-actor
    /// isolated: AppKit only ever asks for the dock menu on the main thread.
    @MainActor static weak var playback: PlaybackController?

    /// Set by the app so `applicationWillTerminate` can scrobble a track
    /// that's already past the threshold at quit — see #95.
    @MainActor static weak var scrobble: ScrobbleController?
    /// Lets a normal launch start the library server if sharing was left on.
    @MainActor static weak var sharing: SharingController?
    /// Lets a normal launch start the MCP endpoint if it was left on.
    @MainActor static weak var agents: AgentAccessController?

    /// Held for the process lifetime — an unretained monitor is removed
    /// immediately. See `applicationDidFinishLaunching`.
    private var firstClickMonitor: Any?

    /// Play/pause, next and previous without bringing the window forward.
    @MainActor
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let playback = AppDelegate.playback, playback.currentTrack != nil else {
            return nil
        }
        let menu = NSMenu()

        if let track = playback.currentTrack {
            let heading = NSMenuItem(title: "\(track.title) — \(track.artist)",
                                     action: nil, keyEquivalent: "")
            heading.isEnabled = false
            menu.addItem(heading)
            menu.addItem(.separator())
        }

        menu.addItem(DockAction.item(
            playback.isPlaying ? "Pause" : "Play") { playback.togglePlayPause() })
        menu.addItem(DockAction.item("Next") { playback.next() })
        menu.addItem(DockAction.item("Previous") { playback.previous() })
        return menu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // An SPM executable is not an app bundle, so it launches as an
        // accessory process with no Dock icon and no key window. Both of these
        // become unnecessary once there is a real .app target.
        if A11yHarness.parse(CommandLine.arguments) {
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do { exit(try await A11yHarness.run()) }
                catch {
                    FileHandle.standardError.write(Data("a11y failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }

        if let options = BenchHarness.parse(CommandLine.arguments) {
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do { exit(try await BenchHarness.run(options)) }
                catch {
                    FileHandle.standardError.write(Data("bench failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }

        if let options = PlayHarness.parse(CommandLine.arguments) {
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    exit(try await PlayHarness.run(options))
                } catch {
                    FileHandle.standardError.write(Data("Playback failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }

        #if DEBUG
        if let options = ShareDemoHarness.parse(CommandLine.arguments) {
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    exit(try await ShareDemoHarness.run(options))
                } catch {
                    FileHandle.standardError.write(Data("Share demo failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }

        if let options = ServeHarness.parse(CommandLine.arguments) {
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    exit(try await ServeHarness.run(options))
                } catch {
                    FileHandle.standardError.write(Data("Serve failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }
        #endif

        if let options = ScanHarness.parse(CommandLine.arguments) {
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    exit(try await ScanHarness.run(options))
                } catch {
                    FileHandle.standardError.write(Data("Scan failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }

        if CommandLine.arguments.contains("--audio-check") {
            NSApp.setActivationPolicy(.prohibited)
            let switchRates = CommandLine.arguments.contains("--switch-rates")

            // `--set-rate <hz>` pins the device, for checking bit-perfect
            // output against one rate — or putting a device back after a
            // switch test.
            if let flag = CommandLine.arguments.firstIndex(of: "--set-rate"),
               CommandLine.arguments.indices.contains(flag + 1),
               let rate = Double(CommandLine.arguments[flag + 1]) {
                do {
                    let deviceID = try OutputDevice.defaultOutputDeviceID()
                    let status = OutputDevice.setSampleRate(rate, on: deviceID)
                    let settled = OutputDevice.waitForSampleRate(rate, on: deviceID)
                    print("set rate:   \(Int(rate)) Hz — "
                        + (settled ? "OK" : "failed (OSStatus \(status))"))
                    exit(settled ? 0 : 1)
                } catch {
                    FileHandle.standardError.write(Data("audio check failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            do {
                let report = try OutputDevice.probe(switchRates: switchRates)
                print("device:     \(report.deviceName)")
                print("sandboxed:  \(report.isSandboxed ? "yes" : "no")")
                print("rate:       \(Int(report.currentRate)) Hz")
                print("available:  \(report.availableRates.map { String(Int($0)) }.joined(separator: ", "))")
                if let status = report.writeStatus {
                    print("set rate:   DENIED (OSStatus \(status))")
                    print("\n→ Bit-perfect output is not available here.")
                } else {
                    if switchRates {
                        print("set rate:   OK (switched, "
                            + (report.restored ? "restored" : "RESTORE FAILED") + ")")
                    } else {
                        print("set rate:   OK (same-rate write)")
                    }
                    print("\n→ Bit-perfect output is available.")
                }
                exit(report.canSetSampleRate ? 0 : 1)
            } catch {
                FileHandle.standardError.write(Data("audio check failed: \(error)\n".utf8))
                exit(1)
            }
        }

        if CommandLine.arguments.contains("--fonts") {
            for face in FontLoader.report() {
                print("\(face.available ? "✓" : "✗") \(face.name)")
            }
            exit(FontLoader.warmUp() ? 0 : 1)
        }

        if let directory = Snapshot.requestedDirectory {
            // Headless design QA: render every screen and exit without ever
            // showing a window.
            NSApp.setActivationPolicy(.prohibited)
            Task { @MainActor in
                print("Rendering snapshots into \(directory.path)")
                do {
                    if CommandLine.arguments.contains("--hero-sequence") {
                        let count = try await HeroSequence.run(into: directory)
                        print("\(count) of \(HeroSequence.count) written.")
                        exit(count == HeroSequence.count ? 0 : 1)
                    }
                    if CommandLine.arguments.contains("--showcase") {
                        let count = try await Showcase.run(into: directory)
                        print("\(count) of \(Showcase.shots.count) written.")
                        exit(count == Showcase.shots.count ? 0 : 1)
                    }
                    let live = CommandLine.arguments.contains("--live")
                    let count = live
                        ? try await Snapshot.runLive(into: directory)
                        : try await Snapshot.run(into: directory)
                    if live {
                        print("\(count) written.")
                        exit(count > 0 ? 0 : 1)
                    }
                    print("\(count) of \(Snapshot.shots.count) written.")
                    exit(count == Snapshot.shots.count ? 0 : 1)
                } catch {
                    FileHandle.standardError.write(
                        Data("Snapshot failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if ShelfDemo.isRequested {
            Task { @MainActor in
                do { try await ShelfDemo.open() } catch {
                    FileHandle.standardError.write(Data("Shelf demo failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }

        // A trackpad scroll reaches a background window without activating
        // it — standard AppKit behaviour, unlike a click — so scrolling the
        // artist grid, then clicking a card, routinely lands on a window
        // that is not yet key. AppKit's own click-to-activate handling
        // swallows that click for every view SwiftUI hosts here, none of
        // which opt out via `acceptsFirstMouse(for:)`, so the click only
        // raises the window and a second one is needed to actually reach the
        // button. Making the window key before AppKit's own dispatch sees
        // the event sidesteps the swallow rather than opting out of it.
        firstClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if let window = event.window, !window.isKeyWindow {
                window.makeKey()
            }
            return event
        }

        // Window position and size across launches. SwiftUI has no API for
        // this on a WindowGroup, so the frame is autosaved on the NSWindow
        // once it exists.
        DispatchQueue.main.async {
            for window in NSApp.windows where window.isVisible {
                window.setFrameAutosaveName("CadenceMainWindow")
                window.isRestorable = true
            }
        }

        if !FontLoader.warmUp() {
            // Not fatal — Tokens.Typography falls back to the system face.
            FileHandle.standardError.write(Data(
                "Cadence: bundled fonts not found, falling back to the system face.\n".utf8))
        }

        // Only here, on a normal launch. Every headless mode above has
        // returned by now, so none of them starts the server.
        AppDelegate.sharing?.resumeIfEnabled()
        AppDelegate.agents?.resumeIfEnabled()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// A normal quit fires no engine event for `PlaybackController`'s own
    /// persistence to ride along with, so the position at the moment of
    /// quitting is flushed here instead — see #42.
    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.playback?.flushQueueState()
        AppDelegate.playback?.releaseOutput()
        AppDelegate.scrobble?.flushOnTermination()
        AppDelegate.agents?.shutDown()
    }
}
