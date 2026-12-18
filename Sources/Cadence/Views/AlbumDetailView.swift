import SwiftUI
import CadenceDesign
import CadenceCore

struct AlbumDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var playback

    var album: Album

    private var orderedTracks: [Track] { album.discs.flatMap(\.tracks) }

    /// The loaded track belongs to this album — Play resumes it, not restarts.
    private var isAlbumLoaded: Bool {
        guard let id = playback.currentTrack?.id else { return false }
        return orderedTracks.contains { $0.id == id }
    }

    private var isAlbumPlaying: Bool { isAlbumLoaded && playback.isPlaying }

    /// The artist's other records, so a neighbouring album is one click from
    /// the bottom of this one.
    private var otherAlbums: [Album] {
        model.albums(byArtist: album.albumArtist).filter { $0.key != album.key }
    }

    /// Where the header's Memories button scrolls to.
    private static let memoriesAnchor = "album-memories"
    /// Where the header's History button scrolls to.
    private static let historyAnchor = "album-history"

    /// The `history.md` from the album's folder, read when the page opens.
    @State private var history: AlbumHistory?

    private var isHistoryExpanded: Binding<Bool> {
        Binding(get: { model.expandedAlbumHistory == album.key },
                set: { model.expandedAlbumHistory = $0 ? album.key : nil })
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    header(proxy)
                    AlbumTrackList(album: album)
                        .padding(.horizontal, Tokens.Space.albumInset)
                        .padding(.top, 22)
                        .padding(.bottom, otherAlbums.isEmpty ? 44 : 36)
                    // The story first, then the listener's own notes about
                    // it. The header's History button jumps here.
                    if let history {
                        AlbumHistorySection(history: history, isExpanded: isHistoryExpanded)
                            .id(Self.historyAnchor)
                    }
                    // Below the tracklist, where a long record can push them
                    // out of sight — the header's Memories button jumps here.
                    AlbumMemoriesSection(album: album)
                        .id(Self.memoriesAnchor)
                    MoreFromArtist(artist: album.albumArtist, albums: otherAlbums)
                    SimilarAlbumsSection(album: album.key)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Tokens.Palette.surface)
        // Again for each album shown, and again when the library changes:
        // a rescan may have found, changed or lost the file.
        .task(id: HistoryLoad(album: album.key, revision: model.libraryGeneration)) {
            let loaded = await model.albumHistory(for: album.key)
            if loaded != history { history = loaded }
        }
    }

    private struct HistoryLoad: Equatable {
        var album: Album.Key
        var revision: Int
    }

    // MARK: Header

    private func header(_ proxy: ScrollViewProxy) -> some View {
        HStack(alignment: .top, spacing: 48) {
            ArtworkView(
                artworkID: album.artworkID,
                caption: album.artworkID == nil ? "NO ARTWORK" : "ALBUM ARTWORK\n1400 × 1400",
                captionSize: 10,
                stripe: 7,
                displaySize: 320
            )
            .frame(width: Tokens.Layout.albumHeaderArt, height: Tokens.Layout.albumHeaderArt)
            .shadow(color: .black.opacity(0.55), radius: 25, y: 12)

            VStack(alignment: .leading, spacing: 14) {
                Text(album.title)
                    .font(Tokens.Typography.display)
                    .tracking(Tokens.Typography.Tracking.display)
                    .foregroundStyle(Color(hex: 0xF4F4F8))
                    .lineSpacing(-4)
                    // The design's title is one line. Real ones are not; three
                    // lines is where a 46pt face stops being a headline.
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                metadataLine
                badges

                HStack(spacing: 10) {
                    PlayPauseButton(isPlaying: isAlbumPlaying, subject: album.title, showsTitle: true) {
                        // Mid-album, the button drives the transport; it only
                        // starts the record over when something else is loaded.
                        if isAlbumLoaded { playback.togglePlayPause() } else { playback.play(album) }
                    }
                    CapsuleButton(systemImage: "shuffle", accessibilityLabel: "Shuffle") { playback.shuffle(album) }
                    .help("Shuffle")
                    // A menu, not a button: the queue was the only thing an
                    // album could be added to, and a playlist is the other
                    // obvious answer to the same plus.
                    MenuButton(systemImage: "plus",
                               accessibilityLabel: "Add album to queue or a playlist") {
                        PlaylistMenu.albumAdditions(model: model, playback: playback,
                                                    tracks: orderedTracks)
                    }
                    historyButton(proxy)
                    memoryButton(proxy)
                }
                .padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Tokens.Space.albumInset)
        .padding(.top, 38)
        .padding(.bottom, 30)
        .background {
            LinearGradient(
                colors: [Tokens.Palette.immersiveTop, Tokens.Palette.surface],
                startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(hex: 0x1C1C21)).frame(height: 1)
        }
    }

    /// With a history on file, a button that opens it out and scrolls to it.
    @ViewBuilder
    private func historyButton(_ proxy: ScrollViewProxy) -> some View {
        if history != nil {
            CapsuleButton(title: "History", systemImage: "book.closed",
                          accessibilityLabel: "Read the history of \(album.title)") {
                withAnimation(.easeInOut(duration: 0.35)) {
                    model.expandedAlbumHistory = album.key
                    proxy.scrollTo(Self.historyAnchor, anchor: .top)
                }
            }
            .help("Read the album's history")
        }
    }

    /// With notes on the record, a labelled button that scrolls down to them
    /// below the tracklist, where a long record can hide them; adding another
    /// is the section's own ＋. With none, the bubble adds the first.
    @ViewBuilder
    private func memoryButton(_ proxy: ScrollViewProxy) -> some View {
        let count = model.memories(aboutAlbum: album.key).count
        if !model.canEditLibrary {
            // Another Mac's record, when it doesn't take edits: no memories
            // to jump to or add.
            EmptyView()
        } else if count > 0 {
            CapsuleButton(title: count == 1 ? "1 Memory" : "\(count) Memories",
                          systemImage: PlaylistMenu.Symbol.memory,
                          accessibilityLabel: count == 1
                              ? "Jump to 1 memory" : "Jump to \(count) memories") {
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(Self.memoriesAnchor, anchor: .top)
                }
            }
            .help("Jump to memories")
        } else {
            CapsuleButton(systemImage: PlaylistMenu.Symbol.memory,
                          accessibilityLabel: "Add a memory about \(album.title)") {
                model.editingMemory = .create(.album(album.key))
            }
            .help("Add a memory")
        }
    }

    /// The artist needs its own tap target, so it can no longer join the rest
    /// in one concatenated `Text` — a `Text` built from `+` has no room for a
    /// `Button` in the middle. `.layoutPriority(1)` takes over the job that
    /// concatenation used to do for free: without it, an HStack takes the
    /// shrinkage out of the first child, so a box set with an extra "3 discs"
    /// part would truncate the album artist — the one thing on the line you
    /// cannot lose — while empty space sat to its right.
    private var metadataLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            InlineLink(text: album.albumArtist, font: Tokens.Typography.sans(13.5, .semibold),
                       color: Color(hex: 0xB4B4BD)) {
                model.show(.artist(album.albumArtist))
            }
            .layoutPriority(1)

            metadataSuffix
        }
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "  ·  2020  ·  12 tracks  ·  35 min" — everything on `metadataLine`
    /// after the artist link, still one concatenated `Text` so the separators
    /// keep their own dim color without becoming views of their own.
    private var metadataSuffix: some View {
        var line = Text("")
        for part in metadataParts {
            line = line
                + Text("  ·  ").foregroundColor(Color(hex: 0x45454E))
                + Text(part)
                    .font(Tokens.Typography.sans(13.5, .medium))
                    .foregroundColor(Color(hex: 0x82828D))
        }
        return line
    }

    private var metadataParts: [String] {
        var parts: [String] = []
        if let year = album.year { parts.append(String(year)) }
        parts.append(album.trackCount == 1 ? "1 track" : "\(album.trackCount) tracks")
        // A box set says so here rather than making you count disc headers.
        if album.hasMultipleDiscs { parts.append("\(album.discCount) discs") }
        parts.append(DurationFormat.approximate(album.duration))
        return parts
    }

    /// Format first, then a chip per catalog the record sits in — the way in
    /// to that catalog, the same as its card on the Catalogs page.
    ///
    /// Wraps rather than squeezes: in a narrow window an album in several
    /// catalogs would otherwise break the bit depth over two lines and cut
    /// the catalog names short.
    private var badges: some View {
        FlowLayout(spacing: Tokens.Space.s) {
            if let format = album.dominantFormat {
                QualityBadge(text: format.codec.name, emphasis: .accent)
                    .fixedSize()
                QualityBadge(text: format.longDescription,
                             spokenText: NowPlayingPane.spokenFormat(format))
                    .fixedSize()
            }
            ForEach(model.catalogs(containing: album.key)) { catalog in
                CatalogChip(catalog: catalog) { model.show(.catalog(catalog.id)) }
                    .fixedSize()
            }
        }
        .padding(.top, 2)
    }
}

/// A catalog an album belongs to, as a chip beside its quality badges: the
/// same height and outline, in the sans face because it is a name, not a
/// spec. A link — it opens the catalog.
private struct CatalogChip: View {
    var catalog: Catalog
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                CadenceIcon("books.vertical", size: 9.5)
                Text(catalog.name)
                    .font(Tokens.Typography.sans(11, .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isHovering ? Tokens.Palette.textPrimary : Color(hex: 0x8D8D98))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
                RoundedRectangle(cornerRadius: Tokens.Radius.thumb, style: .continuous)
                    .fill(isHovering ? Tokens.Palette.navHover : .clear)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.thumb, style: .continuous)
                    .strokeBorder(Tokens.Palette.borderStrong, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .plainControl()
        .animatedHover($isHovering)
        .help("Open the \(catalog.name) catalog")
        .accessibilityLabel("In catalog: \(catalog.name)")
        .accessibilityHint("Opens the catalog")
    }
}

/// One album's column header and rows, with the selection, keyboard and
/// credits behaviour that goes with them. Shared by the album page and the
/// artist page, which stacks one of these per record.
struct AlbumTrackList: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var playback

    var album: Album

    /// The row a single click put under the cursor, and the row an arrow key
    /// last moved to — the same state serves both, so a keyboard user picks up
    /// exactly where a mouse user would have left off. Playback needs a
    /// second click or a `Return`, so something has to show what either one
    /// did.
    @State private var selectedTrackID: Track.ID?
    /// Set alongside `selectedTrackID` only when the keyboard moved the
    /// selection — arrow keys, type-ahead, first focus — so the list scrolls
    /// to follow it. A click or ⌘-click sets `selectedTrackID` directly and
    /// leaves this alone: that row is already on screen, and centering it
    /// anyway reads as the list jumping under the pointer.
    @State private var keyboardScrollTarget: Track.ID?
    /// Focus lives on the rows, not on the list as a whole. Focusing a view
    /// scrolls it into sight, and a `focusable()` list taller than the window
    /// scrolled to its own top on every click — the page jumping up whenever
    /// you had scrolled down and picked a track. A row is on screen already
    /// when it takes focus, so there is nothing to scroll.
    @FocusState private var focusedTrackID: Track.ID?
    @State private var typeAhead = TypeAheadBuffer()
    @State private var isShowingCredits = false

    private var orderedTracks: [Track] { album.discs.flatMap(\.tracks) }

    var body: some View {
        // The reader sits inside the caller's `ScrollView`, so its proxy
        // scrolls that one — the album page and the artist page both host
        // this list in their own.
        ScrollViewReader { proxy in
            list
                .onChange(of: keyboardScrollTarget) { _, new in
                    guard let new else { return }
                    proxy.scrollTo(new, anchor: .center)
                    // After the scroll, so the row exists to take focus.
                    DispatchQueue.main.async { focusedTrackID = new }
                }
        }
        // A different album, reached without this view ever leaving the
        // screen — `RootView` keeps the same `.album` case on the switch when
        // you jump from one record to another — so a stale id here would
        // otherwise point at a track that isn't on screen at all.
        .onChange(of: album.key) { _, _ in
            selectedTrackID = nil
            keyboardScrollTarget = nil
            focusedTrackID = nil
        }
        .sheet(isPresented: $isShowingCredits) {
            AlbumCreditsSheet(album: album)
        }
    }

    private var list: some View {
        // Lazy so a box set or a 200-track classical box doesn't instantiate
        // every row on open — only what the shared `ScrollView` can show. The
        // header scrolls away with the list, so this is the inner list only;
        // `PlaylistDetailView` does the same for its rows. See #87.
        // Asked once here, not per row: every row's menu offers the same sheet.
        let hasCredits = album.tracks.contains { !$0.allCredits.isEmpty }
        return LazyVStack(spacing: 0) {
            columnHeader
            ForEach(album.discs) { disc in
                if let number = disc.number {
                    HStack(spacing: 14) {
                        SectionLabel("Disc \(number)", size: 10,
                                     color: Tokens.Palette.textMuted)
                        Rectangle().fill(Tokens.Palette.separator).frame(height: 1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, Tokens.Space.xl)
                    .padding(.bottom, Tokens.Space.s)
                }
                ForEach(disc.tracks) { track in
                    TrackRow(
                        track: track,
                        isCurrent: playback.currentTrack?.id == track.id,
                        isPlaying: playback.isPlaying,
                        isSelected: selectedTrackID == track.id,
                        showsArtist: album.showsTrackArtists,
                        onSelect: { selectedTrackID = track.id },
                        onToggle: {
                            selectedTrackID = track.id
                            if playback.currentTrack?.id == track.id {
                                playback.togglePlayPause()
                            } else {
                                playback.play(track, in: orderedTracks)
                            }
                        },
                        onPlay: {
                            selectedTrackID = track.id
                            playback.play(track, in: orderedTracks)
                        }
                    )
                    .id(track.id)
                    .focusable()
                    .focusEffectDisabled()
                    .focused($focusedTrackID, equals: track.id)
                    .simultaneousGesture(TapGesture().onEnded { focusedTrackID = track.id })
                    .onKeyPress { handleTrackListKeyPress($0) }
                    // Arrow keys, not `.onKeyPress`: `ScrollView` implements the same
                    // `moveUp:`/`moveDown:` responder actions for its own line-scrolling
                    // and wins them before a nested `.onKeyPress` ever sees the event.
                    // `.onMoveCommand` hooks those same selectors, so this handler is the
                    // one that answers instead of the scroll view swallowing them.
                    .onMoveCommand { handleMove($0) }
                    .cadenceContextMenu(onOpen: { selectedTrackID = track.id }) {
                        PlaylistMenu.track(
                            track,
                            model: model,
                            play: {
                                selectedTrackID = track.id
                                playback.play(track, in: orderedTracks)
                            },
                            addToQueue: { playback.appendToQueue([track]) },
                            // Only offered when the tags name someone: an
                            // empty sheet is a menu item that lied.
                            showCredits: hasCredits ? { isShowingCredits = true } : nil)
                    }
                }
            }
        }
        // Tabbing into the list lands on a row; selection follows focus.
        .onChange(of: focusedTrackID) { _, id in
            if let id { selectedTrackID = id }
        }
    }

    private func handleMove(_ direction: MoveCommandDirection) {
        guard let direction = GridNavigation.Direction(direction),
              direction == .up || direction == .down else { return }
        let current = orderedTracks.firstIndex { $0.id == selectedTrackID }
        if let index = GridNavigation.move(from: current, by: direction,
                                           count: orderedTracks.count, columns: 1) {
            selectedTrackID = orderedTracks[index].id
            keyboardScrollTarget = orderedTracks[index].id
        }
    }

    private func handleTrackListKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isEmpty else { return .ignored }
        if press.key == .return {
            if let selectedTrackID,
               let track = orderedTracks.first(where: { $0.id == selectedTrackID }) {
                playback.play(track, in: orderedTracks)
            }
            return .handled
        }
        if let character = press.characters.first, character.isLetter || character.isNumber {
            let current = orderedTracks.firstIndex { $0.id == selectedTrackID }
            if let index = typeAhead.index(for: character, current: current,
                                           keys: orderedTracks.map(\.title)) {
                selectedTrackID = orderedTracks[index].id
                keyboardScrollTarget = orderedTracks[index].id
            }
            return .handled
        }
        return .ignored
    }

    private var columnHeader: some View {
        HStack(spacing: Tokens.Space.l) {
            Text("#").frame(width: 28, alignment: .leading)
            Text("TITLE").frame(maxWidth: .infinity, alignment: .leading)
            // The heart column has no heading: the glyph is its own label.
            Color.clear.frame(width: MemoryButton.side + 2 + LikeButton.side, height: 1)
            Text("QUALITY").frame(width: 90, alignment: .leading)
            Text("TIME").frame(width: 56, alignment: .trailing)
        }
        // Column headings are a visual aid; each row states its own values.
        .accessibilityHidden(true)
        .font(Tokens.Typography.mono(10, .medium))
        .tracking(1.2)
        .foregroundStyle(Tokens.Palette.textMuted)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Tokens.Palette.separator).frame(height: 1)
        }
    }
}

/// A track row plays on double click, not on the first one: single-clicking a
/// list to move around it should not restart the music — issue #16. The play
/// glyph that replaces the track number on hover is a real button, so one
/// deliberate click still works.
private struct TrackRow: View {
    @Environment(AppModel.self) private var model

    var track: Track
    var isCurrent: Bool
    /// Whether audio is running, so the current row can show pause and a
    /// moving equalizer rather than a static mark.
    var isPlaying: Bool
    var isSelected: Bool
    /// On a single-artist album, repeating the album artist under every title
    /// is noise. On a compilation it is the most useful column on the screen.
    var showsArtist: Bool
    var onSelect: () -> Void
    /// The hover glyph: pause or resume on the current row, play elsewhere.
    var onToggle: () -> Void
    var onPlay: () -> Void

    @State private var isHovering = false
    /// Where the pointer last was inside this row, in the row's own
    /// coordinates. Read at drag start to decide where the chip appears; the
    /// pointer is by definition over the row when the drag begins.
    @State private var pointer: CGPoint = .zero
    @State private var rowSize: CGSize = .zero

    var body: some View {
        row
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .hoverHighlight(isActive: isCurrent || isSelected)
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { rowSize = geometry.size }
                        .onChange(of: geometry.size) { _, new in rowSize = new }
                }
            }
            .onContinuousHover { phase in
                if case .active(let point) = phase { pointer = point }
            }
            // The whole row drags, not just the title.
            .draggable(TrackSelection([track.id])) {
                TrackDragPreview.track(track).anchored(in: rowSize, at: pointer)
            }
            .onTapGesture(count: 2, perform: onPlay)
            .onTapGesture(perform: onSelect)
            .animatedHover($isHovering)
            .pointingHandCursor()
            // One stop per track, reading as a sentence, instead of four stops
            // reading "01", a title, "16/44.1", "4:12".
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenLabel)
            .accessibilityAddTraits(isCurrent || isSelected
                                    ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Plays this track")
            // VoiceOver has no double click. Activating the row plays it,
            // which is what the hint promises.
            .accessibilityAction(.default, onPlay)
            // `.ignore` above also swallows the artist link in `row` when it's
            // showing — offered only when that link is actually on screen.
            .accessibilityAction(named: "Go to artist", isAvailable: artistLinkTarget != nil) {
                if let artistLinkTarget { model.show(.artist(artistLinkTarget)) }
            }
            // The memory marker is swallowed by `.ignore` too.
            .accessibilityAction(named: "Read memory",
                                 isAvailable: model.hasMemory(track)) {
                model.readingMemory = model.memories(about: track).first
            }
            .accessibilityAction(named: "Add memory",
                                 isAvailable: !model.hasMemory(track) && model.canEditLibrary) {
                model.editingMemory = .create(Memory.Subject(track: track))
            }
            // The heart is swallowed by `.ignore` too, and only shows on hover.
            .accessibilityAction(named: model.isLiked(track)
                                 ? "Remove from \(AppModel.likedSongsName)"
                                 : "Add to \(AppModel.likedSongsName)") {
                Task { await model.toggleLike(track) }
            }
    }

    /// The artist name shown as a link under the title — nil when the row
    /// shows no subtitle at all.
    private var artistLinkTarget: String? {
        track.rowSubtitle(showingArtist: showsArtist) != nil ? track.artist : nil
    }

    private var row: some View {
        HStack(spacing: Tokens.Space.l) {
            Group {
                if isHovering {
                    // A deliberate single click still plays, so the double
                    // click is the safeguard and not the only way in.
                    Button(action: onToggle) {
                        CadenceIcon(isCurrent && isPlaying ? "pause.fill" : "play.fill", size: 13, boxScale: 1.25)
                            .frame(width: 28, height: 18, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .plainControl()
                    .focusable(false)
                    // The row already says all of this, and says it better.
                    .accessibilityHidden(true)
                } else if isCurrent {
                    // A shape, not just a color, marks the playing track —
                    // color alone is invisible to colorblind users and under
                    // Differentiate Without Color.
                    EqualizerBars(isAnimating: isPlaying)
                        .frame(width: 28, height: 18, alignment: .leading)
                } else {
                    Text(track.trackNumber.map { String(format: "%02d", $0) } ?? "–")
                        .font(Tokens.Typography.mono(11.5))
                }
            }
            .foregroundStyle(isCurrent ? Tokens.Palette.accent : Color(hex: 0x5C5C66))
            .frame(width: 28, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(Tokens.Typography.trackTitle)
                    .foregroundStyle(isCurrent
                                     ? Tokens.Palette.accent : Color(hex: 0xE6E6EC))
                    .lineLimit(1)
                if let artistLinkTarget {
                    InlineLink(text: artistLinkTarget, font: Tokens.Typography.sans(11, .medium),
                               color: Color(hex: 0x7A7A84)) {
                        model.show(.artist(artistLinkTarget))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // The song's marks, side by side and clear of its title: the
            // memory bubble, then the heart. Both work the same way — solid
            // and always there once set, a hover-only outline until then.
            TrackMarks(track: track, isRowHovered: isHovering)

            Text(track.format.shortDescription)
                .font(Tokens.Typography.mono(10.5))
                .foregroundStyle(Tokens.Palette.textMuted)
                .frame(width: 90, alignment: .leading)

            Text(DurationFormat.clock(track.duration))
                .font(Tokens.Typography.mono(11.5))
                .foregroundStyle(Color(hex: 0x7A7A84))
                .frame(width: 56, alignment: .trailing)
        }
    }

    private var spokenLabel: String {
        var parts: [String] = []
        if let number = track.trackNumber { parts.append("Track \(number)") }
        parts.append(track.title)
        if let subtitle = track.rowSubtitle(showingArtist: showsArtist) {
            parts.append(subtitle)
        }
        parts.append(NowPlayingPane.spokenDuration(track.duration))
        parts.append(NowPlayingPane.spokenFormat(track.format))
        if model.isLiked(track) { parts.append("Liked") }
        if model.hasMemory(track) { parts.append("Has a memory") }
        if isCurrent { parts.append("Now playing") }
        return parts.joined(separator: ", ")
    }
}

/// The memory bubble and the heart, side by side — the song's own marks, the
/// same on every track list. Both are solid and always there once set, a
/// hover-only outline until then.
struct TrackMarks: View {
    @Environment(AppModel.self) private var model
    var track: Track
    var isRowHovered: Bool

    var body: some View {
        HStack(spacing: 2) {
            if model.canEditLibrary {
                MemoryButton(track: track, isRowHovered: isRowHovered)
            } else {
                // The same width, so the column still lines up with the
                // header's.
                Color.clear.frame(width: MemoryButton.side, height: MemoryButton.side)
            }
            LikeButton(track: track, isRowHovered: isRowHovered)
        }
    }
}

extension View {
    /// What `TrackMarks` does, for VoiceOver, on a row whose children
    /// `.accessibilityElement(children: .ignore)` has swallowed.
    func trackMarkActions(_ track: Track, model: AppModel, includeLike: Bool = true) -> some View {
        self
            .accessibilityAction(named: "Read memory", isAvailable: model.hasMemory(track)) {
                model.readingMemory = model.memories(about: track).first
            }
            .accessibilityAction(named: "Add memory",
                                 isAvailable: !model.hasMemory(track) && model.canEditLibrary) {
                model.editingMemory = .create(Memory.Subject(track: track))
            }
            .accessibilityAction(named: model.isLiked(track)
                                 ? "Remove from \(AppModel.likedSongsName)"
                                 : "Add to \(AppModel.likedSongsName)",
                                 isAvailable: includeLike && model.canEditLibrary) {
                Task { await model.toggleLike(track) }
            }
    }
}

/// The heart in a track row. A liked track always shows a solid accent heart,
/// so a glance down an album says which ones you love; an unliked one shows
/// an outline only while the row is hovered, so a page of empty hearts does
/// not compete with the titles.
struct LikeButton: View {
    @Environment(AppModel.self) private var model
    var track: Track
    var isRowHovered: Bool
    var glyphSize: CGFloat = 11

    static let side: CGFloat = 20

    @State private var isHovering = false

    var body: some View {
        let liked = model.isLiked(track)
        if model.canEditLibrary {
            button(liked: liked)
        } else {
            // Likes on a Mac that doesn't take edits are shown, not changed:
            // a liked track keeps its heart, and there is nothing to click.
            CadenceIcon("heart.fill", size: glyphSize)
                .foregroundStyle(Tokens.Palette.accent)
                .frame(width: Self.side, height: Self.side)
                .opacity(liked ? 1 : 0)
                .accessibilityHidden(!liked)
                .accessibilityLabel("In \(AppModel.likedSongsName)")
        }
    }

    private func button(liked: Bool) -> some View {
        Button {
            Task { await model.toggleLike(track) }
        } label: {
            CadenceIcon(liked ? "heart.fill" : "heart", size: glyphSize)
                .foregroundStyle(liked ? Tokens.Palette.accent
                                 : (isHovering ? Tokens.Palette.textPrimary
                                    : Tokens.Palette.textMuted))
                .frame(width: Self.side, height: Self.side)
                .contentShape(Rectangle())
                .opacity(liked || isRowHovered || isHovering ? 1 : 0)
        }
        .plainControl()
        .focusable(false)
        .animatedHover($isHovering)
        .help(liked ? "Remove from \(AppModel.likedSongsName)"
                    : "Add to \(AppModel.likedSongsName)")
        .accessibilityLabel(liked ? "Remove \(track.title) from \(AppModel.likedSongsName)"
                                  : "Add \(track.title) to \(AppModel.likedSongsName)")
    }
}

/// Three bars bouncing out of phase — the "this one is playing" mark. Holds
/// still at a low height when paused, and under Reduce Motion.
struct EqualizerBars: View {
    var isAnimating: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let height: CGFloat = 14
    private static let phases: [Double] = [0, 1.7, 3.4]
    private static let speeds: [Double] = [5.2, 6.8, 4.4]

    var body: some View {
        let moving = isAnimating && !reduceMotion
        TimelineView(.animation(paused: !moving)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    let level = moving
                        ? 0.25 + 0.75 * (0.5 + 0.5 * sin(t * Self.speeds[i] + Self.phases[i]))
                        : 0.4
                    RoundedRectangle(cornerRadius: 1)
                        .frame(width: 3, height: Self.height * level)
                }
            }
            .frame(height: Self.height, alignment: .bottom)
        }
        .accessibilityHidden(true)
    }
}

/// "More from <artist>" under the tracklist. A plain grid, not `AlbumGrid`:
/// that one owns a `ScrollView`, and this sits inside the album page's.
private struct MoreFromArtist: View {
    @Environment(AppModel.self) private var model

    var artist: String
    var albums: [Album]

    /// Past this many the section stops being a shortcut and starts being the
    /// artist page again, so the rest sit behind a link to it.
    static let limit = 5

    var body: some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.l) {
                HStack(spacing: 14) {
                    SectionLabel("More from \(artist)", size: 10,
                                 color: Tokens.Palette.textMuted)
                    Rectangle().fill(Tokens.Palette.separator).frame(height: 1)
                }
                // Adaptive is fine at this size; it is only the full library
                // grid where it stops being lazy. See `AlbumGrid`.
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: model.albumColumnWidth),
                                       spacing: Tokens.Space.xl, alignment: .top)],
                    alignment: .leading,
                    spacing: Tokens.Space.xxl
                ) {
                    ForEach(Array(albums.prefix(Self.limit).enumerated()), id: \.element.id) { index, album in
                        AlbumCard(album: album, subtitle: .year, index: index)
                            .equatable()
                    }
                }
                if albums.count > Self.limit {
                    CapsuleButton(title: "View all", systemImage: "arrow.right",
                                  accessibilityLabel: "View all albums by \(artist)") {
                        model.show(.artist(artist))
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.albumInset)
            .padding(.bottom, 44)
        }
    }
}
