import CoreImage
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

    @State private var isHovering = false
    /// Ties the large artwork on the stage to the small one beside the
    /// caption, so switching lyrics on moves one picture rather than fading
    /// one out and another in.
    @Namespace private var artworkSpace
    /// The lyrics last loaded, nil for a song with none, and the song they
    /// were loaded for. They stay while the next song's load, so lyrics mode
    /// holds across a change of song rather than dropping back to the large
    /// cover and moving it down again.
    @State private var lyrics: Lyrics?
    @State private var lyricsTrack: Track.ID?

    private struct LyricsLoad: Equatable {
        var track: Track.ID
        var revision: Int
    }

    /// Lyrics are switched on and the song has some, or the last one did,
    /// while this one's load.
    private var lyricsMode: Bool { model.showsLyrics && lyrics != nil }

    /// The playing song's own lyrics, for the stage: nil while they load.
    private var shownLyrics: (track: Track, lyrics: Lyrics)? {
        guard lyricsMode, let lyrics, let track = playback.currentTrack,
              lyricsTrack == track.id else { return nil }
        return (track, lyrics)
    }

    private var bloom: (primary: Color, secondary: Color) {
        artworkLoader.bloomColors(for: playback.currentTrack?.artworkID)
            ?? (Tokens.Palette.accent, Color(hex: 0x4C2A8C))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            backgroundLayer

            VStack(spacing: 0) {
                topBar
                stage
                    .contentShape(Rectangle())
                    .animatedHover($isHovering)
            }

            band
                .contentShape(Rectangle())
                .animatedHover($isHovering)

            bottomScrim
        }
        .transition(.opacity)
        // A finished queue clears currentTrack (`PlaybackController.stop()`),
        // which would otherwise leave this view showing an empty artwork
        // frame over nothing to play. The library is already live behind it.
        .onChange(of: playback.currentTrack?.id) { _, id in
            if id == nil { model.isImmersive = false }
        }
        // Again for each song, and again when the library changes: a rescan
        // may have found, changed or lost the file.
        .task(id: playback.currentTrack.map {
            LyricsLoad(track: $0.id, revision: model.libraryGeneration)
        }) {
            guard let track = playback.currentTrack else { return }
            let loaded = await model.lyrics(for: track)
            guard !Task.isCancelled else { return }
            if loaded != lyrics { lyrics = loaded }
            lyricsTrack = track.id
        }
        .animation(.spring(duration: 0.55, bounce: 0.12), value: lyricsMode)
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
            if lyricsMode {
                coverWash
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
    }

    /// With lyrics on, the cover is only a thumbnail, so the room takes its
    /// look from it instead: the cover washed out to soft fields of its own
    /// colours, as a car's now-playing screen does, and dimmed so the words
    /// stay the brightest thing on screen, most of all at the top and bottom
    /// edges where the controls are. A new song's wash fades in over
    /// the old one.
    private var coverWash: some View {
        let id = playback.currentTrack?.artworkID
        let source = artworkLoader.image(for: id, size: 600)
        return Color.clear
            // An overlay, so the filled image never feeds its size back into
            // the layout and pushes the rest of the view off the window.
            .overlay {
                if let wash = source.flatMap(CoverWash.make) {
                    ZStack {
                        Image(decorative: wash.image, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                        // A light cover makes a light wash, and the dim lyric
                        // lines vanish into it, so the brighter the wash the
                        // more it is darkened: a near-white cover is dimmed
                        // to about three quarters, a dark one barely at all.
                        Color.black.opacity(0.3 + 0.48 * wash.luminance)
                    }
                    .id(id)
                    .transition(.opacity)
                }
            }
            // Darker again behind the top bar and the caption and transport
            // controls, so their text stays readable on a bright cover; the
            // middle, where the lyrics sit, keeps the cover's colour.
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.55), location: 0),
                        .init(color: .black.opacity(0), location: 0.16),
                        .init(color: .black.opacity(0), location: 0.5),
                        .init(color: .black.opacity(0.72), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            .animation(.easeInOut(duration: 0.6), value: id)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var topBar: some View {
        HStack {
            TrafficLightSpacer()
            Wordmark(isPlaying: playback.isPlaying)
            Spacer()
            if lyrics != nil {
                LyricsToggle(isOn: Bindable(model).showsLyrics)
            }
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

    /// Flexible: it takes whatever height is left once the top bar and a
    /// *fixed* bottom reservation — `immersiveBandHeight`, not band's own
    /// (title-dependent) size — have theirs. Reserving a constant amount
    /// keeps the artwork's size and position independent of how many lines
    /// the track title wraps to; band itself is a separate `ZStack` layer
    /// (see `body`), free to grow past that reservation, upward from the
    /// window's bottom edge, without ever nudging the artwork. The artwork
    /// still shrinks below its usual 540pt when the window itself is tight,
    /// rather than overflowing into the reserved band space.
    ///
    /// With lyrics on, the words take the stage and the artwork moves down
    /// beside the song's name (see `trackCaption`).
    private var stage: some View {
        GeometryReader { geometry in
            if lyricsMode {
                Group {
                    // Empty while the next song's lyrics load.
                    if let shownLyrics {
                        NowPlayingLyrics(track: shownLyrics.track, lyrics: shownLyrics.lyrics)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: 680)
                .padding(.horizontal, 56)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            } else {
                let side = min(
                    Tokens.Layout.immersiveArt,
                    geometry.size.width - 48,
                    geometry.size.height - 48)
                artwork(side: side, shadow: 55)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.bottom, Tokens.Layout.immersiveBandHeight)
    }

    /// The cover, large on the stage or small beside the caption. Either way
    /// it is the same picture to `artworkSpace`, so it glides between them.
    private func artwork(side: CGFloat, shadow: CGFloat) -> some View {
        ArtworkView(
            artworkID: playback.currentTrack?.artworkID,
            caption: "ALBUM ARTWORK\n1400 × 1400",
            captionSize: 11,
            stripe: 10,
            displaySize: 600,
            accessibilityLabel: playback.currentTrack.map {
                "Artwork for \($0.albumTitle)"
            }
        )
        .frame(width: side, height: side)
        .matchedGeometryEffect(id: "artwork", in: artworkSpace)
        .shadow(color: .black.opacity(0.72), radius: shadow, y: shadow * 0.55)
        // No fade: the cover leaving goes at once and the one arriving starts
        // where it was, so one picture moves rather than two crossing.
        .transition(.identity)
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

    /// With lyrics on, the artwork sits at the caption's left, level with
    /// the song's name.
    private func trackCaption(_ track: Track) -> some View {
        HStack(alignment: .bottom, spacing: 22) {
            if lyricsMode {
                artwork(side: 132, shadow: 22)
            }
            trackText(track)
        }
    }

    private func trackText(_ track: Track) -> some View {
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
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0), location: 0),
                .init(color: .black.opacity(0.46), location: 1),
            ],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: 260)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
    }
}

/// The top bar's lyrics switch: one glyph in the same well as the album
/// pages' list/grid switch, lit while the lyrics are showing.
private struct LyricsToggle: View {
    @Binding var isOn: Bool
    @State private var isHovering = false

    var body: some View {
        Button { isOn.toggle() } label: {
            CadenceIcon("quote.bubble", size: 13)
                .foregroundStyle(isOn || isHovering
                                 ? Tokens.Palette.textPrimary
                                 : Tokens.Palette.textSecondary)
                .frame(width: 34, height: 28)
                .background {
                    RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
                        .fill(isOn ? Tokens.Palette.navActive : .clear)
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
                .contentShape(Rectangle())
        }
        .plainControl()
        .animatedHover($isHovering)
        .help(isOn ? "Hide Lyrics" : "Show Lyrics")
        .accessibilityLabel("Lyrics")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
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

/// The cover blurred far past recognition, baked into a small bitmap once
/// per cover rather than blurred live each frame. Drawn small and scaled up,
/// so the result is only colour and light, with no shapes left in it.
@MainActor
private enum CoverWash {
    /// The wash, and how light it is on average, 0 for black to 1 for white.
    final class Wash {
        let image: CGImage
        let luminance: Double
        init(image: CGImage, luminance: Double) {
            self.image = image
            self.luminance = luminance
        }
    }

    private static let cache = NSCache<NSImage, Wash>()
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func make(from cover: NSImage) -> Wash? {
        if let hit = cache.object(forKey: cover) { return hit }
        guard let cg = cover.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side: CGFloat = 64
        var image = CIImage(cgImage: cg)
        image = image.transformed(by: CGAffineTransform(
            scaleX: side / image.extent.width, y: side / image.extent.height))
        let extent = image.extent
        image = image.clampedToExtent()
            .applyingGaussianBlur(sigma: 9)
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.35,
                kCIInputBrightnessKey: -0.04,
            ])
            .cropped(to: extent)
        guard let out = context.createCGImage(image, from: extent) else { return nil }
        let wash = Wash(image: out, luminance: luminance(of: image, in: extent))
        cache.setObject(wash, forKey: cover)
        return wash
    }

    /// Rec. 709 luma of the average colour, from a single averaged pixel.
    private static func luminance(of image: CIImage, in extent: CGRect) -> Double {
        let average = image.applyingFilter("CIAreaAverage", parameters: [
            kCIInputExtentKey: CIVector(cgRect: extent),
        ])
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(average, toBitmap: &pixel, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let (r, g, b) = (Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
    }
}
