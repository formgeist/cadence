import SwiftUI
import CadenceDesign
import CadenceCore

/// Full-window artwork with the transport hidden until the pointer moves into
/// the frame. Not in PLAN.md's phase list — it comes from the design canvas,
/// and belongs to the design pass.
struct ImmersiveView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var playback
    @Environment(ArtworkLoader.self) private var artworkLoader
    @Environment(DiscoveryController.self) private var discovery

    @State private var isHovering = false
    /// The Mac's appearance, which `auto` lighting follows. Read from the
    /// system rather than the environment: the app forces dark everywhere.
    @State private var systemIsDark = SystemAppearance.isDark
    /// Covers for the turntable's record bin: albums like the one playing.
    @State private var binRecords: [BinRecord] = []
    /// How far into the crate the front record is.
    @State private var binOffset = 0

    private struct BinRecord {
        var key: Album.Key
        var artworkID: Artwork.ID
    }

    /// What the crate shows now: a window of the full stack.
    private var binArtworkIDs: [Artwork.ID] {
        binRecords.dropFirst(binOffset).prefix(Self.binSlots).map(\.artworkID)
    }

    private var bloom: (primary: Color, secondary: Color) {
        artworkLoader.bloomColors(for: playback.currentTrack?.artworkID)
            ?? (Tokens.Palette.accent, Color(hex: 0x4C2A8C))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            backgroundLayer

            // Under the caption and controls, not over them.
            bottomScrim

            VStack(spacing: 0) {
                topBar
                stage
                    .contentShape(Rectangle())
                    .animatedHover($isHovering)
                    // The turntable fills the window from the layer below, so
                    // the stage is empty there and must not sit over it,
                    // swallowing the clicks meant for the lamp, the cover and
                    // the crate. The scene reports hover itself.
                    .allowsHitTesting(model.immersiveStyle == .cover)
            }

            band
                .contentShape(Rectangle())
                .animatedHover($isHovering)
        }
        .transition(.opacity)
        // A finished queue clears currentTrack (`PlaybackController.stop()`),
        // which would otherwise leave this view showing an empty artwork
        // frame over nothing to play. The library is already live behind it.
        .onChange(of: playback.currentTrack?.id) { _, id in
            if id == nil { model.isImmersive = false }
        }
    }

    private var backgroundLayer: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Tokens.Palette.immersiveTop, location: 0),
                    .init(color: Color(hex: 0x0B0B0D), location: 0.55),
                    .init(color: Tokens.Palette.immersiveBottom, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            AmbientBloom(primary: bloom.primary, secondary: bloom.secondary)

            // The turntable is a photograph of a room, so it fills the
            // window edge to edge instead of sitting in the stage.
            if model.immersiveStyle == .turntable {
                turntableScene
                    .animatedHover($isHovering)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            TrafficLightSpacer()
            Wordmark(isPlaying: playback.isPlaying)
            Spacer()
            if model.immersiveStyle == .turntable {
                lightingPicker
                    .transition(.opacity)
            }
            stylePicker
            Button { model.isImmersive = false } label: {
                Text("Close")
                    .font(Tokens.Typography.sans(13, .semibold))
                    .foregroundStyle(Color(hex: 0x7D7D88))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
            .plainControl()
            .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, Tokens.Space.l)
        // Matches the library's title bar so the wordmark and Close button
        // sit on the same line as the traffic lights, which AppKit centres in
        // a title bar this tall — see `WindowChrome`.
        .frame(height: Tokens.Layout.titleBarHeight)
    }

    /// Cover | Turntable as icons, styled like the artist page's list/grid
    /// switch.
    private var stylePicker: some View {
        IconSegmentedPicker(
            options: AppModel.ImmersiveStyle.allCases,
            selection: Binding(get: { model.immersiveStyle },
                               set: { model.immersiveStyle = $0 }),
            systemImage: \.systemImage, help: \.help)
    }

    /// Auto | Day | Night for the turntable room.
    private var lightingPicker: some View {
        IconSegmentedPicker(
            options: AppModel.ImmersiveLighting.allCases,
            selection: Binding(get: { model.immersiveLighting },
                               set: { model.immersiveLighting = $0 }),
            systemImage: \.systemImage, help: \.help)
    }

    private var isNight: Bool {
        switch model.immersiveLighting {
        case .auto: systemIsDark
        case .day: false
        case .night: true
        }
    }

    /// Flexible: it takes whatever height is left once the top bar and a
    /// *fixed* bottom reservation — `immersiveBandHeight`, not band's own
    /// (title-dependent) size — have theirs. Reserving a constant amount
    /// keeps the artwork's size and position independent of how many lines
    /// the track title wraps to; band itself is a separate `ZStack` layer
    /// (see `body`), free to grow past that reservation, upward from the
    /// window's bottom edge, without ever nudging the artwork. The artwork
    /// still shrinks below its usual 540pt when the window itself is tight,
    /// rather than overflowing into the reserved band space.
    private var stage: some View {
        ZStack {
            switch model.immersiveStyle {
            case .cover: coverStage.transition(.opacity)
            case .turntable: Color.clear
            }
        }
        .padding(.bottom, Tokens.Layout.immersiveBandHeight)
    }

    private var artworkLabel: String? {
        playback.currentTrack.map { "Artwork for \($0.albumTitle)" }
    }

    /// The cover on its own, as large as the stage allows up to 540pt.
    private var coverStage: some View {
        GeometryReader { geometry in
            let side = min(
                Tokens.Layout.immersiveArt,
                geometry.size.width - 48,
                geometry.size.height - 48)

            ArtworkView(
                artworkID: playback.currentTrack?.artworkID,
                caption: "ALBUM ARTWORK\n1400 × 1400",
                captionSize: 11,
                stripe: 10,
                displaySize: 600,
                accessibilityLabel: artworkLabel
            )
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.72), radius: 55, y: 30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Full-bleed, with a soft shade under the top bar so the wordmark and
    /// Close stay readable against the wall.
    private var turntableScene: some View {
        let track = playback.currentTrack
        return TurntableStage(
            artworkID: track?.artworkID,
            posterArtworkID: track.flatMap {
                model.artworkID(forArtist: $0.albumArtist) ?? model.artworkID(forArtist: $0.artist)
            },
            binArtworkIDs: binArtworkIDs,
            isNight: isNight,
            isPlaying: playback.isPlaying,
            // In steps of 1/400 of the track rather than every 100 ms tick:
            // the tonearm moves a few hundredths of a degree a tick, and
            // each change re-lays the whole room.
            progress: (playback.progress.fraction * 400).rounded() / 400,
            accessibilityLabel: artworkLabel,
            // The lamp is the light switch.
            onToggleLamp: { model.immersiveLighting = isNight ? .day : .night },
            // The cover on the ledge goes to its album; a record in the crate
            // goes to that one.
            onOpenSleeve: {
                guard let key = track?.albumKey else { return }
                open(key)
            },
            onOpenBin: { slot in
                let index = binOffset + slot
                guard binRecords.indices.contains(index) else { return }
                open(binRecords[index].key)
            },
            onScrollBin: { step in
                let last = max(0, binRecords.count - Self.binSlots)
                binOffset = min(max(binOffset + step, 0), last)
            }
        )
        .overlay(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.5), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 110)
                .allowsHitTesting(false)
        }
        .task(id: track?.albumKey) {
            guard let key = track?.albumKey else { return }
            let found = await discovery.similarAlbums(to: key, limit: Self.binSize)
            guard !Task.isCancelled else { return }
            binOffset = 0
            binRecords = binCovers(similar: found.map(\.key), playing: key)
        }
        .onReceive(DistributedNotificationCenter.default()
            .publisher(for: SystemAppearance.didChange)
            .receive(on: RunLoop.main)) { _ in
            systemIsDark = SystemAppearance.isDark
        }
    }

    /// Records the bin shows at once; the rest wait deeper in the crate.
    private static let binSlots = 14

    /// Records the crate holds in all, scrolled through a window at a time.
    private static let binSize = 40

    /// Leave full screen and show an album.
    private func open(_ key: Album.Key) {
        model.isImmersive = false
        model.show(.album(key))
    }

    /// Similar albums first, strongest at the front. A library too small or
    /// too new for the similarity index to say much is topped up with other
    /// albums from it, picked the same way each time for the same record so
    /// the bin does not reshuffle while it plays.
    private func binCovers(similar: [Album.Key], playing: Album.Key) -> [BinRecord] {
        var ids = similar.compactMap { key in
            model.album(for: key)?.artworkID.map { BinRecord(key: key, artworkID: $0) }
        }
        guard ids.count < Self.binSize else { return Array(ids.prefix(Self.binSize)) }

        let others = model.albums.filter {
            $0.albumArtist != playing.albumArtist && !similar.contains($0.key) && $0.artworkID != nil
        }
        guard !others.isEmpty else { return ids }
        var seed = playing.title.unicodeScalars.reduce(UInt64(playing.albumArtist.count)) {
            $0 &* 31 &+ UInt64($1.value)
        }
        var picked = Set<Int>()
        while ids.count < Self.binSize, picked.count < others.count {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let index = Int((seed >> 33) % UInt64(others.count))
            if picked.insert(index).inserted, let id = others[index].artworkID {
                ids.append(BinRecord(key: others[index].key, artworkID: id))
            }
        }
        return ids
    }

    /// Anchored to the window's bottom edge as its own `ZStack` layer
    /// (rather than flowing after `stage`), so a wrapped title grows this
    /// upward from a fixed bottom edge instead of shifting the whole band
    /// down or resizing the artwork above it.
    ///
    /// `trackCaption` is attached with `.overlay` and given a hard, fixed
    /// height — not sized to the title, even though the title is the only
    /// thing in it. Two things have to both be true for the transport
    /// controls to land at a track-independent pixel: `trackCaption` can't
    /// feed its size into whatever positions `controls` (`.overlay` never
    /// lets overlaid content affect the base view's reported size, unlike
    /// an `HStack`/`ZStack` sibling), *and* `trackCaption` can't need more
    /// height than it's given in the first place (a box sized to content
    /// still measures that content when it's asked to fit a smaller
    /// proposal, and that measurement — not the box's nominal size — is
    /// what every dependent alignment computation downstream actually
    /// uses). 230pt comfortably fits the 3-line worst case `lineLimit(3)`
    /// allows, so this box's actual height never varies by track, and nothing
    /// downstream of it can drift.
    private var band: some View {
        HStack(alignment: .bottom, spacing: 24) {
            Color.clear
                .frame(maxWidth: .infinity)

            controls

            Group {
                if let track = playback.currentTrack { formatBadges(track) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 56)
        .padding(.bottom, 40)
        .frame(height: Tokens.Layout.immersiveBandHeight, alignment: .bottom)
        .overlay(alignment: .bottomLeading) {
            Group {
                if let track = playback.currentTrack { trackCaption(track) }
            }
            .frame(height: 230, alignment: .bottom)
            .padding(.leading, 56)
            .padding(.bottom, 40)
        }
    }

    private func trackCaption(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel("Playing now", size: 10, color: Tokens.Palette.accent)
            InlineLink(text: track.title, font: Tokens.Typography.immersiveTitle,
                       color: Color(hex: 0xF5F5F9), lineLimit: 3, tracking: -1.1) {
                model.show(.album(track.albumKey))
            }
            .fixedSize(horizontal: false, vertical: true)
            InlineLink(text: track.artist, font: Tokens.Typography.sans(15.5, .semibold),
                       color: Color(hex: 0xB9B9C2)) {
                model.show(.artist(track.artist))
            }
            InlineLink(text: [track.albumTitle, track.year.map(String.init)]
                .compactMap { $0 }.joined(separator: " · "),
                       font: Tokens.Typography.sans(13, .medium),
                       color: Color(hex: 0x6F6F7A)) {
                model.show(.album(track.albumKey))
            }
        }
        // `.combine` swallows the two links' own button semantics along with
        // everything else here, so they come back as named rotor actions.
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Go to artist") { model.show(.artist(track.artist)) }
        .accessibilityAction(named: "Go to album") { model.show(.album(track.albumKey)) }
        .frame(maxWidth: 350, alignment: .leading)
    }

    private func formatBadges(_ track: Track) -> some View {
        HStack(spacing: Tokens.Space.s) {
            QualityBadge(
                text: track.format.isLossless
                    ? "\(track.format.codec.name) LOSSLESS"
                    : track.format.codec.name,
                emphasis: .accent)
            QualityBadge(text: track.format.longDescription)
        }
    }

    private var controls: some View {
        VStack(spacing: Tokens.Space.l) {
            TransportControls(size: .immersive)

            VStack(spacing: 7) {
                ScrubBar(
                    fraction: playback.progress.fraction,
                    height: 4,
                    accessibilityValue: NowPlayingPane.spokenPosition(playback.progress)
                ) { fraction in
                    playback.seek(toFraction: fraction)
                }
                HStack {
                    Text(playback.progress.elapsedText)
                    Spacer()
                    Text(playback.progress.remainingText)
                }
                .font(Tokens.Typography.mono(10.5))
                .foregroundStyle(Color(hex: 0x7A7A84))
                .monospacedDigit()
                .accessibilityHidden(true)
            }
            .frame(width: 420)
        }
        .opacity(isHovering ? 1 : 0)
        .offset(y: isHovering ? 0 : 10)
        .allowsHitTesting(isHovering)
        .animation(Tokens.Motion.controls, value: isHovering)
    }

    /// Legibility for the caption and badges, which — unlike the transport
    /// controls — stay visible whether or not the pointer is hovering.
    private var bottomScrim: some View {
        let turntable = model.immersiveStyle == .turntable
        // The room is bright by day and the bin sits behind the caption, so
        // the turntable's shade is taller and darker, eased in so it reads
        // as dusk at the floor rather than a band.
        let stops: [Gradient.Stop] = turntable
            ? [
                .init(color: .black.opacity(0), location: 0),
                .init(color: .black.opacity(0.35), location: 0.35),
                .init(color: .black.opacity(0.7), location: 0.65),
                .init(color: .black.opacity(0.88), location: 1),
            ]
            : [
                .init(color: .black.opacity(0), location: 0),
                .init(color: .black.opacity(0.46), location: 1),
            ]
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
        .frame(height: turntable ? 520 : 260)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
    }
}

/// Two soft, slowly drifting glows lifted from the corners of the current
/// cover, blurred into the immersive background — the room's light shifts
/// with the track instead of staying the same flat gradient for every album.
private struct AmbientBloom: View {
    var primary: Color
    var secondary: Color

    @State private var drift = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                RadialGradient(
                    colors: [primary.opacity(0.55), .clear],
                    center: .center, startRadius: 0, endRadius: min(size.width, size.height) * 0.42
                )
                .frame(width: size.width, height: size.height)
                .position(x: size.width * (drift ? 0.285 : 0.30),
                          y: size.height * (drift ? 0.26 : 0.24))

                RadialGradient(
                    colors: [secondary.opacity(0.42), .clear],
                    center: .center, startRadius: 0, endRadius: min(size.width, size.height) * 0.46
                )
                .frame(width: size.width, height: size.height)
                .position(x: size.width * (drift ? 0.735 : 0.74),
                          y: size.height * (drift ? 0.64 : 0.66))
            }
        }
        .blur(radius: 90)
        .opacity(0.85)
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeInOut(duration: 26).repeatForever(autoreverses: true)) {
                drift = true
            }
        }
    }
}

/// The Mac's light or dark appearance, whatever the app itself is showing.
enum SystemAppearance {
    static let didChange = Notification.Name("AppleInterfaceThemeChangedNotification")

    static var isDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}

/// A row of icon buttons choosing one of `options`, styled like the artist
/// page's list/grid switch.
private struct IconSegmentedPicker<Option: Identifiable & Equatable>: View {
    var options: [Option]
    @Binding var selection: Option
    var systemImage: KeyPath<Option, String>
    var help: KeyPath<Option, String>

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    withAnimation(Tokens.Motion.controls) { selection = option }
                } label: {
                    CadenceIcon(option[keyPath: systemImage], size: 13)
                        .foregroundStyle(isSelected
                                         ? Tokens.Palette.textPrimary
                                         : Tokens.Palette.textSecondary)
                        .frame(width: 34, height: 28)
                        .background {
                            RoundedRectangle(cornerRadius: Tokens.Radius.control,
                                             style: .continuous)
                                .fill(isSelected ? Tokens.Palette.navActive : .clear)
                        }
                        .contentShape(Rectangle())
                }
                .plainControl()
                .help(option[keyPath: help])
                .accessibilityLabel(option[keyPath: help])
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background {
            RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                .fill(Tokens.Palette.fieldBackground)
        }
        .overlay {
            RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                .strokeBorder(Tokens.Palette.fieldBorder, lineWidth: 1)
        }
    }
}
