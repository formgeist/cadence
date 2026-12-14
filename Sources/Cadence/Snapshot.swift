import SwiftUI
import CadenceDesign
import AppKit
import SceneKit
import CadenceCore

/// Renders the interface offscreen to PNGs and exits:
///
/// ```bash
/// swift run Cadence --snapshot ~/Desktop/cadence-shots
/// ```
///
/// This exists because the design is the product. Checking every screen
/// against `PreviewData` — the box set, the compilation, the title long enough
/// to wrap — is something to do on every change, and it should not require
/// clicking through the app to find out that a layout broke.
/// Wraps a store with a delay before its first read, long enough that a
/// skeleton shot's capture happens while `AppModel.load()` is still
/// in flight — see `Snapshot.Shot.loadsBeforeConfigure`.
private struct SlowStore: LibraryStore {
    var wrapped: any LibraryStore
    var delay: Duration

    func allTracks() async throws -> [Track] {
        try await Task.sleep(for: delay)
        return try await wrapped.allTracks()
    }
    func albums() async throws -> [Album] { try await wrapped.albums() }
    func album(for key: Album.Key) async throws -> Album? { try await wrapped.album(for: key) }
    func artists() async throws -> [Artist] { try await wrapped.artists() }
    func albums(byArtist name: String) async throws -> [Album] {
        try await wrapped.albums(byArtist: name)
    }
    func playlists() async throws -> [Playlist] { try await wrapped.playlists() }
    func catalogs() async throws -> [Catalog] { try await wrapped.catalogs() }
    func saveCatalog(_ catalog: Catalog) async throws { try await wrapped.saveCatalog(catalog) }
    func deleteCatalog(_ id: Catalog.ID) async throws { try await wrapped.deleteCatalog(id) }
    func likedTrackIDs() async throws -> [Track.ID] { try await wrapped.likedTrackIDs() }
    func setLiked(_ liked: Bool, trackIDs: [Track.ID]) async throws {
        try await wrapped.setLiked(liked, trackIDs: trackIDs)
    }
    @discardableResult
    func createPlaylist(named name: String) async throws -> Playlist {
        try await wrapped.createPlaylist(named: name)
    }
    func addTracks(_ trackIDs: [Track.ID], to playlistID: Playlist.ID) async throws {
        try await wrapped.addTracks(trackIDs, to: playlistID)
    }
    func removeTracks(atOffsets offsets: IndexSet, from playlistID: Playlist.ID) async throws {
        try await wrapped.removeTracks(atOffsets: offsets, from: playlistID)
    }
    func moveTracks(fromOffsets source: IndexSet, toOffset destination: Int,
                    in playlistID: Playlist.ID) async throws {
        try await wrapped.moveTracks(fromOffsets: source, toOffset: destination, in: playlistID)
    }
    func renamePlaylist(_ id: Playlist.ID, to name: String) async throws {
        try await wrapped.renamePlaylist(id, to: name)
    }
    func deletePlaylist(_ id: Playlist.ID) async throws { try await wrapped.deletePlaylist(id) }
    func playlistFolders() async throws -> [PlaylistFolder] { try await wrapped.playlistFolders() }
    @discardableResult
    func createPlaylistFolder(named name: String) async throws -> PlaylistFolder {
        try await wrapped.createPlaylistFolder(named: name)
    }
    func renamePlaylistFolder(_ id: PlaylistFolder.ID, to name: String) async throws {
        try await wrapped.renamePlaylistFolder(id, to: name)
    }
    func deletePlaylistFolder(_ id: PlaylistFolder.ID) async throws {
        try await wrapped.deletePlaylistFolder(id)
    }
    func movePlaylist(_ id: Playlist.ID, toFolder folderID: PlaylistFolder.ID?) async throws {
        try await wrapped.movePlaylist(id, toFolder: folderID)
    }
    func setPlaylistOrder(_ ids: [Playlist.ID]) async throws {
        try await wrapped.setPlaylistOrder(ids)
    }
    func tracks(matching query: String) async throws -> [Track] {
        try await wrapped.tracks(matching: query)
    }
    func upsert(_ tracks: [Track]) async throws { try await wrapped.upsert(tracks) }
    func remove(trackIDs: [Track.ID]) async throws { try await wrapped.remove(trackIDs: trackIDs) }
    func librarySize() async throws -> Int64 { try await wrapped.librarySize() }
}

@MainActor
enum Snapshot {

    /// Each shot names the state it captures, so a diff of the output folder
    /// reads as a list of what changed.
    struct Shot {
        var name: String
        var size: CGSize
        /// Stands in for the preview library, for the states that are defined
        /// by what the library does *not* have.
        var store: (@Sendable () -> any LibraryStore)?
        /// False for the skeleton shots: `AppModel` starts `isLoading`, and
        /// awaiting `load()` first — as every other shot needs, to have
        /// anything to show — is exactly the state that would erase.
        var loadsBeforeConfigure: Bool
        /// The screen to render. Defaults to `RootView`; the Preferences
        /// window (#71) is a different root, so shots can name their own.
        var makeRoot: (AppContainer) -> AnyView
        var configure: (AppContainer) -> Void

        init(name: String, size: CGSize,
             store: (@Sendable () -> any LibraryStore)? = nil,
             loadsBeforeConfigure: Bool = true,
             makeRoot: @escaping (AppContainer) -> AnyView = { _ in AnyView(RootView()) },
             configure: @escaping (AppContainer) -> Void) {
            self.name = name
            self.size = size
            self.store = store
            self.loadsBeforeConfigure = loadsBeforeConfigure
            self.makeRoot = makeRoot
            self.configure = configure
        }
    }

    /// Its own defaults, so the one shot that uses the mini player leaves
    /// the panel in place for every other.
    private static let miniPlayerDefaults: UserDefaults = {
        let defaults = UserDefaults(suiteName: "com.formgeist.cadence.snapshot.mini-player")!
        defaults.set(true, forKey: NowPlayingLayout.usesMiniPlayerKey)
        return defaults
    }()

    /// The inverse: panel forced on, whatever the machine's own preference.
    private static let panelDefaults: UserDefaults = {
        let defaults = UserDefaults(suiteName: "com.formgeist.cadence.snapshot.panel")!
        defaults.set(false, forKey: NowPlayingLayout.usesMiniPlayerKey)
        return defaults
    }()

    static let shots: [Shot] = [
        Shot(name: "01-library-artists", size: Tokens.Layout.defaultWindow) { _ in },

        Shot(name: "02-library-albums", size: Tokens.Layout.defaultWindow) { container in
            container.model.tab = .albums
        },

        Shot(name: "03-library-playlists", size: Tokens.Layout.defaultWindow) { container in
            container.model.tab = .playlists
        },

        // Nothing played yet — the Recents tab on a library that has been
        // imported but not listened to. `loadsBeforeConfigure: false` so the
        // harness never starts a track, which is what would fill the grid.
        Shot(name: "03a-library-recents-empty", size: Tokens.Layout.defaultWindow,
             loadsBeforeConfigure: false) { container in
            container.model.tab = .home
        },

        // Albums and playlists mixed in one grid, newest first — the state the
        // Recents tab shows once a library has been listened to.
        Shot(name: "03b-library-recents", size: Tokens.Layout.defaultWindow) { container in
            for album in container.model.albums.prefix(7) {
                guard let track = album.discs.first?.tracks.first else { continue }
                container.model.recordPlayed(track)
            }
            if let playlist = container.model.playlists.first {
                container.model.recordPlayed(PreviewData.tracks[0], from: playlist.id)
            }
            container.model.tab = .home
        },

        // The album the design was drawn against.
        Shot(name: "04-album-design-reference", size: Tokens.Layout.defaultWindow) { container in
            // Year required: the preview library holds a 2025 remaster under
            // the same title, which is the whole point of Album.Key.
            open(container, album: "Sound of the Slow Hours", year: 2023)
        },

        Shot(name: "04b-album-remaster", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "Sound of the Slow Hours", year: 2025)
        },

        // Tall enough to show "More from <artist>" under the tracklist.
        Shot(name: "04c-album-more-from-artist",
             size: CGSize(width: Tokens.Layout.defaultWindow.width, height: 1500)) { container in
            open(container, album: "Sound of the Slow Hours", year: 2023)
        },

        // Three discs. A flat track list gets this wrong.
        Shot(name: "05-album-box-set", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "The Complete Aldeburgh Recordings")
        },

        // A sheet is its own window, so it is rendered as the root here.
        Shot(name: "05b-album-credits", size: CGSize(width: 460, height: 420),
             makeRoot: { container in
                 let album = container.model.albums.first {
                     $0.title == "The Complete Aldeburgh Recordings"
                 }
                 return AnyView(album.map { AlbumCreditsSheet(album: $0) })
             }) { _ in },

        Shot(name: "05c-track-info", size: CGSize(width: 460, height: 720),
             makeRoot: { container in
                 AnyView(container.model.allTracks.first.map { TrackInfoSheet(track: $0) })
             }) { _ in },

        // Various Artists: every row needs its own artist line.
        Shot(name: "06-album-compilation", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "Nordic Ambient, Vol. 4")
        },

        // A title long enough to wrap at 46pt.
        Shot(name: "07-album-long-title", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "Music for Airports, Shipping Forecasts and Other Ambient Transmissions Recorded Between 1978 and 1983")
        },

        // One track, 59 minutes.
        Shot(name: "08-album-longform", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "Nocturne for a Long Night")
        },

        // No artwork anywhere.
        Shot(name: "09-album-no-artwork", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "Undertow, Vol. II")
        },

        // Lighting pinned, so the shot does not follow the Mac's appearance.
        Shot(name: "10-immersive", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "Sound of the Slow Hours", year: 2023)
            container.model.immersiveLighting = .night
            container.model.isImmersive = true
        },

        Shot(name: "10d-immersive-day", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "Sound of the Slow Hours", year: 2023)
            container.model.immersiveLighting = .day
            container.model.isImmersive = true
        },

        Shot(name: "10c-immersive-cover", size: Tokens.Layout.defaultWindow) { container in
            open(container, album: "Sound of the Slow Hours", year: 2023)
            container.model.immersiveStyle = .cover
            container.model.isImmersive = true
        },

        // The artwork's stage is flexible so the bottom band never has to
        // move it on hover, but that means the smallest supported window
        // gives it less room than its fixed 540pt — worth a look on every
        // change to this layout.
        Shot(name: "10b-immersive-minimum", size: Tokens.Layout.minWindow) { container in
            open(container, album: "Sound of the Slow Hours", year: 2023)
            container.model.isImmersive = true
        },

        // The mini player in place of the Now Playing panel: the library
        // takes the full width, the playing track floats in the corner.
        Shot(name: "10c-mini-player", size: Tokens.Layout.defaultWindow,
             makeRoot: { _ in AnyView(RootView().defaultAppStorage(miniPlayerDefaults)) }) { container in
            open(container, album: "Sound of the Slow Hours", year: 2023)
            container.model.show(.library)
            container.model.tab = .albums
        },

        // The Now Playing panel with its cover dressed as a record sleeve.
        Shot(name: "10e-now-playing-panel", size: Tokens.Layout.defaultWindow,
             makeRoot: { _ in AnyView(RootView().defaultAppStorage(panelDefaults)) }) { container in
            open(container, album: "Sound of the Slow Hours", year: 2023)
        },

        // Nothing playing — the state the app actually launches in.
        Shot(name: "11-idle", size: Tokens.Layout.defaultWindow) { container in
            container.playback.stop()
        },

        // Every album an artist has, which is what an artist row opens now.
        Shot(name: "13-artist", size: Tokens.Layout.defaultWindow) { container in
            container.model.show(.artist("Vera Lindqvist"))
        },

        Shot(name: "13a-library-genres", size: Tokens.Layout.defaultWindow) { container in
            container.model.tab = .genres
        },

        // One genre's shelf, in the grid layout it opens with.
        Shot(name: "13b-genre", size: Tokens.Layout.defaultWindow) { container in
            container.model.show(.genre("ambient"))
        },

        // The same shelf as the artist page shows it: each record with its
        // tracklist.
        Shot(name: "13c-genre-list", size: Tokens.Layout.defaultWindow) { container in
            container.model.genreAlbumLayout = .list
            container.model.show(.genre("ambient"))
        },

        Shot(name: "13d-library-catalogs", size: Tokens.Layout.defaultWindow,
             store: { PreviewData.storeWithCatalogs() }) { container in
            container.model.tab = .catalogs
        },
        Shot(name: "13e-catalogs-empty", size: Tokens.Layout.defaultWindow) { container in
            container.model.tab = .catalogs
        },
        Shot(name: "13f-catalog", size: Tokens.Layout.defaultWindow,
             store: { PreviewData.storeWithCatalogs() }) { container in
            guard let catalog = container.model.catalogs.first(where: { $0.name == "Before 1990" })
            else { return }
            container.model.show(.catalog(catalog.id))
        },
        Shot(name: "13g-catalog-no-matches", size: Tokens.Layout.defaultWindow,
             store: { PreviewData.storeWithCatalogs() }) { container in
            guard let catalog = container.model.catalogs.first(where: { $0.name == "ECM" })
            else { return }
            container.model.show(.catalog(catalog.id))
        },
        Shot(name: "13h-catalog-editor", size: CGSize(width: 720, height: 600),
             store: { PreviewData.storeWithCatalogs() },
             makeRoot: { container in
                 let catalog = container.model.catalogs.first { $0.name == "Before 1990" }
                 return AnyView(catalog.map { CatalogEditorSheet(editing: .edit($0)) })
             }) { _ in },

        // Every memory, as the Memories tab shows them.
        Shot(name: "13j-library-memories", size: Tokens.Layout.defaultWindow) { container in
            container.model.tab = .memories
        },

        // The same page narrowed to one #tag's group.
        Shot(name: "13k-library-memories-tag", size: Tokens.Layout.defaultWindow) { container in
            container.model.tab = .memories
            container.model.memoryTagFilter = Memory.tagKey("Ingrid")
        },

        // One memory, read in full.
        Shot(name: "13l-memory-reader", size: CGSize(width: 560, height: 460),
             makeRoot: { container in
                 let memory = container.model.memories.first { $0.subject.trackTitle == nil }
                 return AnyView(memory.map { MemoryReaderSheet(memory: $0) })
             }) { _ in },

        // Writing a note against a song — the memory editor, filled in.
        Shot(name: "13i-memory-editor", size: CGSize(width: 520, height: 360),
             makeRoot: { container in
                 let memory = container.model.memories.first { $0.subject.trackTitle != nil }
                 return AnyView(memory.map { MemoryEditorSheet(editing: .edit($0)) })
             }) { _ in },

        // Nothing imported yet. The first screen anyone sees.
        Shot(name: "14-empty-library", size: Tokens.Layout.defaultWindow,
             store: { PreviewData.emptyStore() }) { container in
            container.playback.stop()
        },

        // Before that: the moment between launch and `load()` returning —
        // see issue #23. `RootView`'s own `.task` calls `load()` regardless
        // of `loadsBeforeConfigure`; `SlowStore` is what keeps it in flight
        // long enough for the capture below to land mid-load.
        Shot(name: "20-skeleton-artists", size: Tokens.Layout.defaultWindow,
             store: { SlowStore(wrapped: PreviewData.store(), delay: .seconds(2)) },
             loadsBeforeConfigure: false) { container in
            container.model.tab = .artists
        },
        Shot(name: "21-skeleton-albums", size: Tokens.Layout.defaultWindow,
             store: { SlowStore(wrapped: PreviewData.store(), delay: .seconds(2)) },
             loadsBeforeConfigure: false) { container in
            container.model.tab = .albums
        },
        Shot(name: "22-skeleton-playlists", size: Tokens.Layout.defaultWindow,
             store: { SlowStore(wrapped: PreviewData.store(), delay: .seconds(2)) },
             loadsBeforeConfigure: false) { container in
            container.model.tab = .playlists
        },
        Shot(name: "23-skeleton-album", size: Tokens.Layout.defaultWindow,
             store: { SlowStore(wrapped: PreviewData.store(), delay: .seconds(2)) },
             loadsBeforeConfigure: false) { container in
            container.model.show(.album(
                Album.Key(albumArtist: "placeholder", title: "placeholder", year: nil)))
        },

        // A library with records but no playlists, which is most of them.
        Shot(name: "15-playlists-empty", size: Tokens.Layout.defaultWindow,
             store: { PreviewData.store(playlists: []) }) { container in
            container.model.tab = .playlists
        },

        // A playlist, open: the screen issue #1 was about not having.
        Shot(name: "17-playlist", size: Tokens.Layout.defaultWindow) { container in
            guard let playlist = container.model.playlists.first else { return }
            container.model.show(.playlist(playlist.id))
        },

        // Liked Songs, with the preview library's handful of hearts.
        Shot(name: "17b-liked-songs", size: Tokens.Layout.defaultWindow) { container in
            container.model.show(.likedSongs)
        },

        // Nothing liked yet: the empty state says where the hearts are.
        Shot(name: "17c-liked-songs-empty", size: Tokens.Layout.defaultWindow,
             store: { PreviewData.store(liked: []) }) { container in
            container.model.show(.likedSongs)
        },

        // A playlist you have just made and not filled. Reachable in one click
        // from the sidebar's plus, so it is not a rare state.
        Shot(name: "18-playlist-empty", size: Tokens.Layout.defaultWindow,
             store: { PreviewData.store(playlists: [
                 Playlist(name: "Late Desk", trackIDs: [], duration: 0),
             ]) }) { container in
            guard let playlist = container.model.playlists.first else { return }
            container.model.show(.playlist(playlist.id))
        },

        // The smallest window the layout has to survive.
        Shot(name: "12-minimum-window", size: Tokens.Layout.minWindow) { container in
            container.model.tab = .albums
        },

        // The smallest window with a long sidebar and a track playing. Twenty
        // playlists are taller than the window: the list has to scroll, not
        // push the title bar and the Home row off the top.
        Shot(name: "12b-minimum-window-many-playlists", size: Tokens.Layout.minWindow,
             store: { PreviewData.store(playlists: (1...20).map {
                 Playlist(name: "Playlist \($0)", trackIDs: [], duration: 0)
             }) }) { container in
            container.model.tab = .genres
            if let album = container.model.albums.first {
                container.playback.play(album)
            }
        },

        // The command palette, mid-search.
        Shot(name: "16-search-results", size: Tokens.Layout.defaultWindow) { container in
            container.model.isSearching = true
            container.model.searchText = "slow"
        },

        // What the modal shows the instant it opens, before anything is
        // typed — issue #72: this used to be a blank field over a blank
        // popover, with nothing to click.
        Shot(name: "19-search-suggestions", size: Tokens.Layout.defaultWindow) { container in
            container.model.isSearching = true
            container.model.recordPlayed(PreviewData.slowHours[2])
            container.model.recordPlayed(PreviewData.slowHours[0])
            container.model.searchText = "slow hours"
            container.model.commitCurrentSearch()
            container.model.searchText = "nordic ambient"
            container.model.commitCurrentSearch()
            container.model.searchText = ""
        },

        // Preferences — issue #71. A full page in the window now, so it
        // renders through `RootView` at the main window's size like every
        // other screen.
        Shot(name: "24-settings", size: Tokens.Layout.defaultWindow) { container in
            container.model.show(.settings)
        },
    ]

    private static func open(_ container: AppContainer, album title: String,
                             year: Int? = nil) {
        guard let album = container.model.albums.first(where: {
            $0.title == title && (year == nil || $0.year == year)
        }) else { return }
        container.model.show(.album(album.key))
        container.playback.play(album)
        container.playback.seek(to: 88)
    }

    /// Returns the number of shots written.
    ///
    /// Rendering goes through a real off-screen window rather than
    /// `ImageRenderer`. `ImageRenderer` never lays out `ScrollView` content, so
    /// every scrolling pane — which is to say every list in this app — came out
    /// blank, and a design-QA tool that silently drops the content is worse
    /// than none.
    static func run(into directory: URL) async throws -> Int {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)

        var written = 0
        // NSWindow defaults to releasing itself on close, which frees the
        // hosting view out from under SwiftUI's still-live observation and
        // segfaults on the next shot. Hold every window until the run is over
        // and let the process exit clean them up.
        var retained: [NSWindow] = []

        for shot in shots {
            let container = AppContainer(mode: .preview, store: shot.store?())
            if shot.loadsBeforeConfigure {
                await container.model.load()
                container.playback.play(PreviewData.slowHours[2], in: PreviewData.slowHours)
                container.playback.seek(to: 88)
            }
            shot.configure(container)

            let view = shot.makeRoot(container)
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
                .environment(\.isSilentPlayback, container.isSilentPlayback)
                .preferredColorScheme(.dark)
                .background(Tokens.Palette.surface)

            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: shot.size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false)
            window.contentView = NSHostingView(rootView: view)
            window.backgroundColor = .black
            window.isReleasedWhenClosed = false
            retained.append(window)
            // Far enough off-screen that nothing flashes on the user's display,
            // but still ordered in so AppKit gives it a real layout pass.
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.orderFrontRegardless()

            // Let SwiftUI settle: layout, .task bodies, and the engine's
            // `started` event, which is what flips the button to Pause.
            for _ in 0..<4 {
                try await Task.sleep(for: .milliseconds(80))
            }

            guard let contentView = window.contentView else { continue }
            contentView.layoutSubtreeIfNeeded()

            guard let rep = contentView.bitmapImageRepForCachingDisplay(
                    in: contentView.bounds) else {
                FileHandle.standardError.write(Data("  ✗ \(shot.name): no bitmap\n".utf8))
                window.orderOut(nil)
                continue
            }
            contentView.cacheDisplay(in: contentView.bounds, to: rep)
            let captured = drawSceneViews(in: contentView, onto: rep)

            guard let png = captured.representation(using: .png, properties: [:]) else {
                FileHandle.standardError.write(Data("  ✗ \(shot.name): encode failed\n".utf8))
                window.orderOut(nil)
                continue
            }

            let url = directory.appendingPathComponent("\(shot.name).png")
            try png.write(to: url)
            print("  ✓ \(shot.name).png  \(rep.pixelsWide)×\(rep.pixelsHigh)")
            fflush(stdout)
            written += 1
            window.orderOut(nil)
        }
        return written
    }

    /// Renders the same window against the real library, choosing whatever
    /// albums are actually there. PreviewData proves the layout survives the
    /// awkward cases; this proves it survives your records.
    static func runLive(into directory: URL) async throws -> Int {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)

        let container = AppContainer(mode: .live)
        await container.model.load()

        var shots: [(String, (AppContainer) -> Void)] = [
            ("live-01-artists", { $0.model.tab = .artists }),
            ("live-02-albums", { $0.model.tab = .albums }),
        ]

        // The most interesting records to look at: one with many discs, and
        // one with cover art.
        let albums = container.model.albums
        if let boxSet = albums.first(where: \.hasMultipleDiscs) {
            shots.append(("live-03-box-set", { container in
                container.model.show(.album(boxSet.key))
                container.playback.play(boxSet)
            }))
        }
        // Prefer a record whose artist has a photo, for the turntable's print.
        // `SNAPSHOT_ALBUM=<part of a title>` picks the record instead.
        let covered = albums.filter { $0.artworkID != nil }
        let wanted = ProcessInfo.processInfo.environment["SNAPSHOT_ALBUM"]
        let pick = wanted.flatMap { wanted in
            covered.first { $0.title.localizedCaseInsensitiveContains(wanted) }
        } ?? covered.first { album in
            container.model.artworkID(forArtist: album.albumArtist) != album.artworkID
        } ?? covered.first
        if let withArt = pick {
            shots.append(("live-04-artwork", { container in
                container.model.show(.album(withArt.key))
                container.playback.play(withArt)
            }))
            shots.append(("live-05-immersive", { container in
                container.model.show(.album(withArt.key))
                container.playback.play(withArt)
                container.model.isImmersive = true
            }))
            // The turntable with real covers on the sleeve, the print and
            // in the bin, which preview data can't show.
            for lighting in [AppModel.ImmersiveLighting.night, .day] {
                shots.append(("live-06-turntable-\(lighting.rawValue)", { container in
                    container.model.show(.album(withArt.key))
                    container.playback.play(withArt)
                    container.model.immersiveStyle = .turntable
                    container.model.immersiveLighting = lighting
                    container.model.isImmersive = true
                }))
            }
        }

        var written = 0
        var retained: [NSWindow] = []
        for (name, configure) in shots {
            configure(container)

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
                .environment(\.isSilentPlayback, container.isSilentPlayback)
                .preferredColorScheme(.dark)
                .background(Tokens.Palette.surface)

            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: Tokens.Layout.defaultWindow),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: view)
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.orderFrontRegardless()
            retained.append(window)

            // Longer than the preview pass: artwork loads asynchronously, and a
            // shot taken before it arrives shows placeholders and proves
            // nothing.
            // The turntable warps covers once they arrive, then fills the bin.
            let ticks = name.contains("turntable") ? 30 : 10
            for _ in 0..<ticks { try await Task.sleep(for: .milliseconds(120)) }

            guard let contentView = window.contentView else { continue }
            contentView.layoutSubtreeIfNeeded()
            guard let rep = contentView.bitmapImageRepForCachingDisplay(
                    in: contentView.bounds) else { continue }
            contentView.cacheDisplay(in: contentView.bounds, to: rep)
            let captured = drawSceneViews(in: contentView, onto: rep)
            guard let png = captured.representation(using: .png, properties: [:]) else { continue }

            try png.write(to: directory.appendingPathComponent("\(name).png"))
            print("  ✓ \(name).png")
            fflush(stdout)
            written += 1
            window.orderOut(nil)
        }
        return written
    }

    /// `cacheDisplay` skips Metal content, so each `SCNView` (the
    /// turntable's tonearm) is rendered on its own and drawn over the
    /// capture where it sits.
    private static func drawSceneViews(in root: NSView, onto rep: NSBitmapImageRep) -> NSBitmapImageRep {
        var views: [SCNView] = []
        func collect(_ view: NSView) {
            if let scene = view as? SCNView { views.append(scene) }
            view.subviews.forEach(collect)
        }
        collect(root)
        // The capture's own format may not take a drawing context, so draw
        // into a plain RGBA one of the same size.
        guard !views.isEmpty, let base = rep.cgImage,
              let context = CGContext(data: nil, width: rep.pixelsWide, height: rep.pixelsHigh,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return rep }
        let pixels = CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
        context.draw(base, in: pixels)
        // The rep is in pixels, the views in points, and CG's origin is at
        // the bottom.
        let scale = CGFloat(rep.pixelsWide) / root.bounds.width
        for view in views {
            let frame = view.convert(view.bounds, to: root)
            let y = root.isFlipped ? root.bounds.height - frame.maxY : frame.minY
            let target = CGRect(x: frame.minX * scale, y: y * scale,
                                width: frame.width * scale, height: frame.height * scale)
            // The view itself hasn't drawn offscreen; render its scene.
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            renderer.scene = view.scene
            renderer.pointOfView = view.pointOfView
            let image = renderer.snapshot(atTime: 0, with: target.size, antialiasingMode: .multisampling4X)
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                context.draw(cg, in: target)
            }
        }
        guard let composed = context.makeImage() else { return rep }
        return NSBitmapImageRep(cgImage: composed)
    }

    /// Parses `--snapshot [directory]` out of the process arguments.
    static var requestedDirectory: URL? {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--snapshot") else { return nil }
        let next = args.index(after: flag)
        if args.indices.contains(next), !args[next].hasPrefix("--") {
            return URL(fileURLWithPath: (args[next] as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Snapshots")
    }
}
