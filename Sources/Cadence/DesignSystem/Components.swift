import SwiftUI
import CadenceDesign
import AppKit
import CadenceCore

// MARK: - Artwork

/// The diagonal hatch the design uses wherever a cover would go. It is not a
/// grey box: real libraries have plenty of albums with no artwork, and this is
/// what those look like in Cadence rather than an apologetic placeholder.
struct ArtworkPlaceholder: View {
    var caption: String?
    var captionSize: CGFloat = 9.5
    var stripe: CGFloat = 5

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(Tokens.Palette.placeholderDark))
            // 45° bands, `stripe` wide with `stripe` between them, matching
            // the mock's repeating-linear-gradient.
            let span = size.width + size.height
            var offset: CGFloat = -size.height
            var path = Path()
            while offset < span {
                path.move(to: CGPoint(x: offset, y: 0))
                path.addLine(to: CGPoint(x: offset + size.height, y: size.height))
                offset += stripe * 2
            }
            context.stroke(path, with: .color(Tokens.Palette.placeholderLight),
                           lineWidth: stripe)
        }
        .overlay(alignment: .bottomLeading) {
            if let caption {
                Text(caption)
                    .font(Tokens.Typography.mono(captionSize))
                    .tracking(0.6)
                    .foregroundStyle(Tokens.Palette.textTertiary)
                    .padding(captionSize > 9.5 ? Tokens.Space.m : Tokens.Space.s + 2)
                    .lineSpacing(3)
            }
        }
        .clipped()
    }
}

/// Cover art at any size. Falls back to the hatch, which is the common case
/// until the artwork store exists.
struct ArtworkView: View {
    @Environment(ArtworkLoader.self) private var loader

    var artworkID: Artwork.ID?
    /// Cover art has square corners everywhere. Artists are round in the
    /// design, and get an actual Circle: a continuous RoundedRectangle at half
    /// the side length is a squircle that reads as an octagon at avatar sizes.
    var isCircular: Bool = false
    var caption: String?
    var captionSize: CGFloat = 9.5
    var stripe: CGFloat = 5
    private var shape: AnyShape {
        isCircular
            ? AnyShape(Circle())
            : AnyShape(Rectangle())
    }

    /// Longest edge in points. Drives which cached thumbnail is asked for, so
    /// a 32pt queue row never decodes the same image a 540pt immersive view
    /// needs.
    var displaySize: Int = 64
    /// What VoiceOver should call this image, if anything. Cover art inside a
    /// labelled row is decorative; the immersive view's artwork is the subject
    /// of the screen and deserves saying.
    var accessibilityLabel: String?

    var body: some View {
        // Color.clear takes exactly the size it is offered, and the cover is
        // drawn as an overlay on top of it. Putting the image in the layout
        // directly does not work: `.aspectRatio(.fill)` makes it *larger* than
        // the space offered, and it then overflows a frame applied by the
        // caller — a 248pt square cover rendering 328pt wide.
        Color.clear
            .overlay {
                if let image = loader.image(for: artworkID, size: displaySize) {
                    Image(nsImage: image)
                        .resizable()
                        // Covers are square by convention but not by guarantee;
                        // filling crops rather than letterboxing an odd one.
                        .aspectRatio(contentMode: .fill)
                } else {
                    ArtworkPlaceholder(caption: caption, captionSize: captionSize,
                                       stripe: stripe)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.stroke(Tokens.Palette.placeholderBorder, lineWidth: 1)
            }
            .accessibilityHidden(accessibilityLabel == nil)
            .accessibilityLabel(accessibilityLabel ?? "")
            .accessibilityAddTraits(.isImage)
    }
}

// MARK: - Labels

/// The mono, wide-tracked, all-caps label the design uses for every section
/// heading: LIBRARY, UP NEXT, NOW PLAYING, TITLE.
struct SectionLabel: View {
    var text: String
    var size: CGFloat = 10
    var color: Color = Tokens.Palette.textMuted

    init(_ text: String, size: CGFloat = 10, color: Color = Tokens.Palette.textMuted) {
        self.text = text
        self.size = size
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(Tokens.Typography.mono(size, .medium))
            .tracking(Tokens.Typography.Tracking.label)
            .foregroundStyle(color)
            // Read in sentence case: VoiceOver spells out short all-caps words
            // letter by letter.
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The bordered pill carrying a format or sample rate. Accented for the codec,
/// neutral for everything else.
struct QualityBadge: View {
    var text: String
    var emphasis: Emphasis = .neutral

    enum Emphasis { case accent, neutral }

    /// Spoken form, since "24/96" reads as a date and "16/44.1" as nonsense.
    var spokenText: String?

    var body: some View {
        Text(text)
            .font(Tokens.Typography.mono(10, .medium))
            .tracking(Tokens.Typography.Tracking.badge)
            .foregroundStyle(emphasis == .accent
                             ? Tokens.Palette.accent : Color(hex: 0x8D8D98))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background {
                RoundedRectangle(cornerRadius: Tokens.Radius.thumb, style: .continuous)
                    .fill(emphasis == .accent ? Tokens.Palette.accentDim : .clear)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.thumb, style: .continuous)
                    .strokeBorder(emphasis == .accent
                                  ? Tokens.Palette.accentEdge : Tokens.Palette.borderStrong,
                                  lineWidth: 1)
            }
            .accessibilityLabel(spokenText ?? text)
    }
}

// MARK: - Wordmark

/// The spinning record mark: the app icon's dark record with its red C.
/// It turns only while audio is playing, which makes it the quietest
/// playback indicator in the app; the C's opening shows the rotation.
struct Wordmark: View {
    var isPlaying: Bool
    @State private var angle: Double = 0

    /// One turn every 1.8s — 33⅓ RPM, the speed of an LP.
    private static let secondsPerTurn: Double = 60.0 / (100.0 / 3.0)

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                // The darkened vinyl.
                Circle()
                    .fill(Tokens.Palette.accent.opacity(0.28))
                RecordC()
                    .fill(Tokens.Palette.accent)
                // The label's dark centre and the spindle.
                Circle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: 6.5, height: 6.5)
                Circle()
                    .fill(Tokens.Palette.accent)
                    .frame(width: 2, height: 2)
            }
            .frame(width: 18, height: 18)
            .background {
                Circle().fill(Tokens.Palette.accent.opacity(0.12)).padding(-3)
            }
            .rotationEffect(.degrees(angle))
            .animation(isPlaying
                       ? .linear(duration: Self.secondsPerTurn).repeatForever(autoreverses: false)
                       : .default,
                       value: angle)
            .onAppear { if isPlaying { angle = 360 } }
            .onChange(of: isPlaying) { _, playing in
                // Restarting from the current angle rather than zero avoids a
                // visible snap when playback resumes.
                angle = playing ? angle + 360 : angle.truncatingRemainder(dividingBy: 360)
            }

            Text("CADENCE")
                .font(Tokens.Typography.sans(13, .heavy))
                .tracking(Tokens.Typography.Tracking.wordmark)
                .foregroundStyle(Color(hex: 0xEDEDF2))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cadence")
        .accessibilityValue(isPlaying ? "Playing" : "Not playing")
    }
}

// MARK: - Rows

/// Row highlight on hover, used by every list in the app. Kept as a modifier so
/// the hover colour lives in exactly one place.
struct HoverHighlight: ViewModifier {
    var isActive: Bool = false
    var radius: CGFloat = Tokens.Radius.control
    var hoverColor: Color = Tokens.Palette.rowHover
    var activeColor: Color = Tokens.Palette.rowActive
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(isActive ? activeColor : (isHovering ? hoverColor : .clear))
            }
            .contentShape(Rectangle())
            .animatedHover($isHovering)
    }
}

extension View {
    func hoverHighlight(
        isActive: Bool = false,
        radius: CGFloat = Tokens.Radius.control,
        hoverColor: Color = Tokens.Palette.rowHover,
        activeColor: Color = Tokens.Palette.rowActive
    ) -> some View {
        modifier(HoverHighlight(isActive: isActive, radius: radius,
                                hoverColor: hoverColor, activeColor: activeColor))
    }
}

// MARK: - Progress

/// The transport scrubber. A bare capsule at rest, exactly as drawn; the knob
/// and the enlarged hit area only exist on hover, so the resting state stays as
/// quiet as the mock.
struct ScrubBar: View {
    var fraction: Double
    var height: CGFloat = 3
    /// Spoken position, e.g. "1 minute 28 seconds of 5 minutes 38 seconds".
    var accessibilityValue: String?
    var accessibilityLabel: String = "Playback position"
    /// Step for VoiceOver's increment and decrement, as a fraction.
    var step: Double = 0.05
    var onScrub: (Double) -> Void

    @State private var isHovering = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Tokens.Palette.trackGroove)
                Capsule()
                    .fill(Tokens.Palette.accent)
                    .frame(width: max(0, min(1, fraction)) * width)
                if isHovering {
                    Circle()
                        .fill(Tokens.Palette.accent)
                        .frame(width: height * 3, height: height * 3)
                        .offset(x: max(0, min(1, fraction)) * width - height * 1.5)
                }
            }
            .frame(height: height)
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .animatedHover($isHovering)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { onScrub(min(max(0, $0.location.x / width), 1)) }
            )
        }
        // A 3px-tall bar is an unusable drag target; the row is taller than the
        // bar it draws.
        .frame(height: max(height, 12))
        // Without this the scrubber is a bare gesture: invisible to VoiceOver
        // and unreachable from the keyboard.
        //
        // `.accessibilityElement()` plus an adjustable action does expose it,
        // but with role AXUnknown — assistive technology sees something with a
        // name and no idea what it is. Representing it as a real Slider gives
        // it the right role and the interaction users expect, while the drawing
        // above stays exactly as designed.
        .accessibilityRepresentation {
            Slider(
                value: Binding(get: { min(max(0, fraction), 1) },
                               set: { onScrub($0) }),
                in: 0...1,
                step: step
            )
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(accessibilityValue
                ?? "\(Int((fraction * 100).rounded())) percent")
        }
    }
}

// MARK: - Buttons

/// Bare button styling — no bezel, no focus ring, just the content. Every
/// control in the design is a styled div, so this is the baseline.
struct PlainControlStyle: ButtonStyle {
    /// How far the control shrinks while held. 1 — no give — for rows and
    /// links, where a whole line of text shrinking would look broken;
    /// less for the round and pill buttons, which should feel pressed.
    var pressScale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressScale : 1)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : Tokens.Motion.press, value: configuration.isPressed)
    }
}

extension View {
    /// Bare button styling, plus the pointing-hand cursor every clickable
    /// control in the app wants — a bezel-less `Button` reads as its content
    /// alone, so without this it looks and feels just like inert text or
    /// artwork until clicked.
    func plainControl(pressScale: CGFloat = 1) -> some View {
        buttonStyle(PlainControlStyle(pressScale: pressScale)).pointingHandCursor()
    }

    /// `.onHover` that eases the change in, so washes, colours and anything
    /// else drawn from the flag fade rather than snap. Instant under Reduce
    /// Motion.
    func animatedHover(_ isHovering: Binding<Bool>) -> some View {
        modifier(AnimatedHover(isHovering: isHovering))
    }

    /// A cover rising slightly under the pointer, its shadow deepening with
    /// it — the cue that the artwork is a thing to click, not a picture.
    /// Only the hovered card animates, so a grid of thousands pays nothing.
    func coverLift(_ isLifted: Bool, cornerRadius: CGFloat = 0) -> some View {
        modifier(CoverLift(isLifted: isLifted, cornerRadius: cornerRadius))
    }
}

private struct AnimatedHover: ViewModifier {
    @Binding var isHovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.onHover { hovering in
            guard hovering != isHovering else { return }
            if reduceMotion {
                isHovering = hovering
            } else {
                withAnimation(Tokens.Motion.hover) { isHovering = hovering }
            }
        }
    }
}

private struct CoverLift: ViewModifier {
    var isLifted: Bool
    var cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The shadow is a shape built only while lifted, not a `.shadow` on
    /// every card: an idle effect on each of 2,500 covers is what made the
    /// grid drop frames before (see `AlbumCard`), and a shadow that is
    /// merely transparent still costs its pass.
    func body(content: Content) -> some View {
        let lifted = isLifted && !reduceMotion
        content
            .background {
                if lifted {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.black)
                        .shadow(color: .black.opacity(0.5), radius: 14, y: 8)
                        .transition(.opacity)
                }
            }
            .scaleEffect(lifted ? 1.025 : 1)
            .animation(reduceMotion ? nil : Tokens.Motion.lift, value: isLifted)
    }
}

/// One glyph, a hover wash, and a name for VoiceOver. The sidebar's add
/// button and anything else too small to carry a label.
struct IconButton: View {
    var systemImage: String
    /// Required: a glyph alone says nothing aloud, and it doubles as the
    /// tooltip.
    var label: String
    var glyphSize: CGFloat = 11
    var side: CGFloat = 20
    /// Held lit while the thing it toggles is showing — e.g. the title bar's
    /// gear while Preferences is the open screen.
    var isActive: Bool = false
    /// The glyph's colour at rest. Grey, so a row of these recedes; the
    /// mini player's transport is the subject there, so it rests white.
    var restingColor: Color = Color(hex: 0x6E6E78)
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            CadenceIcon(systemImage, size: glyphSize)
                .foregroundStyle(isHovering || isActive
                                 ? Color(hex: 0xEDEDF2) : restingColor)
                .frame(width: side, height: side)
                .background {
                    RoundedRectangle(cornerRadius: Tokens.Radius.control,
                                     style: .continuous)
                        .fill(isActive
                              ? Tokens.Palette.navActive
                              : (isHovering ? Tokens.Palette.navHover : .clear))
                }
        }
        .plainControl()
        .animatedHover($isHovering)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .help(label)
    }
}

/// An artist or album name inside a track row, styled like the plain text
/// around it until hovered — brightening and underlining, the way a link
/// does, rather than sitting permanently accent-colored in a dense table. A
/// `Button` rather than a bare `.onTapGesture`: rows that carry it also carry
/// their own double-click-to-play, drag, or `List` selection, and a control
/// keeps its own hit target instead of fighting theirs.
struct InlineLink: View {
    var text: String
    var font: Font
    var color: Color
    var lineLimit: Int? = 1
    var tracking: CGFloat = 0
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(font)
                .tracking(tracking)
                .multilineTextAlignment(.leading)
                .foregroundStyle(isHovering ? Tokens.Palette.textPrimary : color)
                .underline(isHovering)
                .lineLimit(lineLimit)
        }
        .plainControl()
        .animatedHover($isHovering)
    }
}

/// A zero-size `NSView` whose only job is a cursor rect covering whatever
/// SwiftUI overlays it on. AppKit only asks a view to declare its cursor
/// rects — via `resetCursorRects` — when it actually needs them (layout,
/// becoming key, entering a new window); once declared, it owns that region
/// until the next ask, so it doesn't get re-fought on every `cursorUpdate`
/// the way an imperative `NSCursor.set()` in `.onHover` does.
private struct CursorRectView: NSViewRepresentable {
    var cursor: NSCursor

    func makeNSView(context: Context) -> NSView { _CursorRectNSView(cursor: cursor) }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? _CursorRectNSView)?.cursor = cursor
    }

    private final class _CursorRectNSView: NSView {
        var cursor: NSCursor
        init(cursor: NSCursor) {
            self.cursor = cursor
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    }
}

extension View {
    /// Declares a pointing-hand cursor rect over this view's bounds — see
    /// `CursorRectView` for why this, rather than a bare `NSCursor.set()` in
    /// `.onHover`, is the form that survives AppKit's own `cursorUpdate`.
    ///
    /// Neither `.background` nor `.overlay` placement made a difference on a
    /// row that is also a `.draggable` source — every track row in the app —
    /// so something in `.draggable`'s own gesture handling keeps winning the
    /// cursor regardless of which side of it the rect sits on, not just
    /// which one loses a z-order hit-test the way the `.background` attempt
    /// assumed. `.onContinuousHover` below is the fallback that does not
    /// depend on that guess being right: it re-asserts the cursor on every
    /// single mouse-moved event, the same event whatever is resetting it
    /// fires on, so it wins by always being the last word rather than by
    /// out-ranking anything.
    func pointingHandCursor() -> some View {
        overlay(CursorRectView(cursor: .pointingHand).allowsHitTesting(false))
            .onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.pointingHand.set()
                case .ended: NSCursor.arrow.set()
                }
            }
    }
}

extension View {
    /// A named accessibility action that only exists when `isAvailable` is
    /// true — for a row whose link is itself conditional, like a track's
    /// artist link that only appears on a compilation. An action offered on
    /// every row regardless would tell the rotor about a destination the
    /// screen never actually shows.
    @ViewBuilder
    func accessibilityAction(
        named name: String, isAvailable: Bool, _ handler: @escaping () -> Void
    ) -> some View {
        if isAvailable {
            accessibilityAction(named: name, handler)
        } else {
            self
        }
    }
}

/// The app icon's C: the grooved band of a record, from just outside the
/// label to the rim, open 60° to the right with square ends. Drawn in the
/// shape's own square, centred.
struct RecordC: Shape {
    var inner: CGFloat = 0.57
    var outer: CGFloat = 0.96
    var gapDegrees: Double = 60

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let half = gapDegrees / 2
        var path = Path()
        path.addArc(center: c, radius: r * outer, startAngle: .degrees(half),
                    endAngle: .degrees(360 - half), clockwise: false)
        path.addArc(center: c, radius: r * inner, startAngle: .degrees(360 - half),
                    endAngle: .degrees(half), clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// A screen with nothing on it yet: the ring mark, what is missing, and the
/// one action that fixes it. Shared so an empty library and an empty playlist
/// shelf do not drift into two different apologies.
struct EmptyState<Action: View>: View {
    var systemImage: String
    var title: String
    var message: String
    @ViewBuilder var action: Action

    var body: some View {
        VStack(spacing: Tokens.Space.l) {
            ZStack {
                Circle()
                    .strokeBorder(Tokens.Palette.accent.opacity(0.25), lineWidth: 1)
                    .frame(width: 88, height: 88)
                CadenceIcon(systemImage, size: 30)
                    .foregroundStyle(Tokens.Palette.accent)
            }
            .accessibilityHidden(true)

            VStack(spacing: Tokens.Space.s) {
                Text(title)
                    .font(Tokens.Typography.sans(22, .heavy))
                    .tracking(-0.4)
                    .foregroundStyle(Tokens.Palette.textPrimary)

                Text(message)
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(Tokens.Palette.textTertiary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            action
                .padding(.top, Tokens.Space.xs)
        }
    }
}

/// The big round accent Play/Pause button — the transport bar's centre
/// button, sized up for a page header where it is the primary verb.
struct PlayPauseButton: View {
    var isPlaying: Bool
    var size: CGFloat = 52
    /// Names what the button does *now*, so a header can say which record.
    var subject: String?
    /// A page header's primary verb says itself — "Play" or "Pause" beside
    /// the glyph, in a pill `size` tall. Off for the round corner buttons on
    /// covers, which sit over artwork and have no room for words.
    var showsTitle: Bool = false
    var action: () -> Void

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    private var drawnHeight: CGFloat { showsTitle ? CapsuleButton.height : size }

    var body: some View {
        Button(action: action) {
            Group {
                if showsTitle {
                    // The filled `CapsuleButton`'s metrics, so the pill lines
                    // up with the 38pt buttons beside it and matches the
                    // Play pill on Home.
                    HStack(spacing: 9) {
                        CadenceIcon(isPlaying ? "pause.fill" : "play.fill", size: 12)
                        Text(isPlaying ? "Pause" : "Play")
                            .font(Tokens.Typography.sans(13.5, .bold))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    // Wide enough for "Pause", so swapping the word does not
                    // nudge the buttons beside it.
                    .frame(minWidth: 96)
                    .frame(height: CapsuleButton.height)
                    .background {
                        Capsule().fill(isHovering && isEnabled
                                       ? Tokens.Palette.accentHover : Tokens.Palette.accent)
                    }
                } else {
                    ZStack {
                        Circle().fill(isHovering && isEnabled
                                      ? Tokens.Palette.accentHover : Tokens.Palette.accent)
                        CadenceIcon(isPlaying ? "pause.fill" : "play.fill", size: size * 0.36)
                            .foregroundStyle(.white)
                            // The play triangle is optically left-heavy;
                            // nudging it right centres it in the circle.
                            .offset(x: isPlaying ? 0 : size * 0.04)
                    }
                    .frame(width: size, height: size)
                }
            }
            // Scaled to the height actually drawn, so the pill's glow is no
            // bigger than the round button's would be at that size.
            .shadow(color: Tokens.Palette.accent.opacity(0.32),
                    radius: drawnHeight * 0.3, y: drawnHeight * 0.2)
            .opacity(isEnabled ? 1 : 0.4)
        }
        .scaleEffect(isHovering && isEnabled ? 1.04 : 1)
        .plainControl(pressScale: 0.94)
        .animatedHover($isHovering)
        .accessibilityLabel([isPlaying ? "Pause" : "Play", subject]
            .compactMap { $0 }.joined(separator: " "))
    }
}

/// The hover Play button on a cover in a grid: the header's round accent
/// button, small and tucked into the lower-right corner so the artwork
/// stays the subject. No scrim — the button's own shadow separates it.
/// `isHovered` tells the card when the pointer is on the button itself.
struct CoverPlayButton: View {
    var subject: String
    var size: CGFloat = 42
    /// Shows Pause — for the record that is playing right now.
    var isPlaying: Bool = false
    @Binding var isHovered: Bool
    var action: () -> Void

    var body: some View {
        PlayPauseButton(isPlaying: isPlaying, size: size, subject: subject, action: action)
            .animatedHover($isHovered)
            .padding(Tokens.Space.s)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
}

/// The corner button on an album's cover. While that record is playing it
/// is always there, as Pause, so the album you are hearing stands out
/// wherever it shows up. Otherwise — paused, or any other record — it
/// appears only on hover as Play: resuming the loaded record where it
/// stopped, or starting another from the top.
///
/// Its own view so that only it, not the whole card, reads the player: a
/// grid of cards would otherwise all redraw on every track change.
struct AlbumCoverPlayOverlay: View {
    @Environment(PlaybackController.self) private var playback
    var album: Album
    var isHoveringArt: Bool
    @Binding var isHoveringPlay: Bool

    var body: some View {
        let isLoaded = playback.currentTrack?.albumKey == album.key
        let isPlaying = isLoaded && playback.isPlaying
        Group {
            if isPlaying || isHoveringArt {
                CoverPlayButton(subject: album.title, isPlaying: isPlaying,
                                isHovered: $isHoveringPlay) {
                    if isLoaded { playback.togglePlayPause() } else { playback.play(album) }
                }
                .transition(.coverButton)
            }
        }
        .animation(Tokens.Motion.lift, value: isHoveringArt || isPlaying)
    }
}

extension AnyTransition {
    /// The corner Play button arriving: grows out of the cover's corner
    /// while it fades in, rather than blinking on.
    static var coverButton: AnyTransition {
        .scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity)
    }
}

/// The accent-filled Play pill and its outlined siblings on the album header.
struct CapsuleButton: View {
    enum Kind { case filled, outlined }

    /// Every header pill and round icon button is this tall.
    static let height: CGFloat = 38

    var title: String?
    var systemImage: String?
    var kind: Kind = .outlined
    /// Held down while a menu this button opened is still on screen. The one
    /// thing the AppKit menu it replaces could never say: which control you
    /// are looking at the menu *of*.
    var isActive: Bool = false
    /// Required when there is no title — an icon alone says nothing aloud.
    var accessibilityLabel: String?
    var action: () -> Void

    @State private var isHovering = false
    /// The button draws itself, so `.disabled` has no effect on how it looks
    /// unless it is read back. An empty playlist's Play pill rendered at full
    /// accent while doing nothing, which reads as a broken button.
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let systemImage {
                    CadenceIcon(systemImage, size: kind == .filled ? 12 : 13)
                }
                if let title {
                    Text(title)
                        .font(Tokens.Typography.sans(kind == .filled ? 13.5 : 13,
                                                     kind == .filled ? .bold : .semibold))
                        // A narrow header squeezes the row; a label broken
                        // over two lines inside a 38pt pill is unreadable.
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(foreground)
            .frame(height: Self.height)
            .padding(.horizontal, title == nil ? 0 : (kind == .filled ? 20 : 18))
            .frame(width: title == nil ? Self.height : nil)
            .background {
                Capsule().fill(fill)
            }
            .overlay {
                if kind == .outlined {
                    Capsule().strokeBorder(border, lineWidth: 1)
                }
            }
            .opacity(isEnabled ? 1 : 0.4)
        }
        .plainControl(pressScale: 0.95)
        .animatedHover($isHovering)
        // Icon-only buttons have no text to fall back on.
        .accessibilityLabel(accessibilityLabel ?? title ?? "Button")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }

    // The three colours the button can be, kept out of the body so the active
    // case is legible rather than a third clause on every ternary.

    private var foreground: Color {
        if kind == .filled { return .white }
        if isActive { return Tokens.Palette.accent }
        return isHovering && isEnabled ? .white : Color(hex: 0xCACAD3)
    }

    private var fill: Color {
        if kind == .filled {
            return isHovering && isEnabled
                ? Tokens.Palette.accentHover : Tokens.Palette.accent
        }
        return isActive ? Tokens.Palette.accentDim : .clear
    }

    private var border: Color {
        if isActive { return Tokens.Palette.accentEdge }
        return isHovering && isEnabled ? Color(hex: 0x4A4A55) : Color(hex: 0x32323B)
    }
}


/// A collection's cover: four album covers tiled 2×2 when it has that many
/// different ones, otherwise the first. Playlists and genres have no artwork of
/// their own, so both borrow their albums'.
struct CoverMosaic: View {
    var artworkIDs: [Artwork.ID]
    var caption: String?
    var captionSize: CGFloat = 9.5
    var stripe: CGFloat = 5
    var displaySize: Int = 64

    var body: some View {
        if artworkIDs.count >= 4 {
            // Each tile is a quarter of the whole, so it asks the loader for
            // half the size.
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<2, id: \.self) { column in
                            ArtworkView(artworkID: artworkIDs[row * 2 + column],
                                        displaySize: max(displaySize / 2, 1))
                                .aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
            }
            .clipped()
        } else {
            ArtworkView(artworkID: artworkIDs.first, caption: caption, captionSize: captionSize, stripe: stripe,
                        displaySize: displaySize)
        }
    }
}

/// Lays its children out left to right, starting a new line when the next
/// one would not fit — for rows of badges and chips whose count and widths
/// depend on the record. Children keep their ideal size; pair them with
/// `.fixedSize()` if they would otherwise compress.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +)
            + CGFloat(max(rows.count - 1, 0)) * (lineSpacing ?? spacing)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                // Centred on the line, so a taller chip does not drop its
                // neighbours to its baseline.
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + (lineSpacing ?? spacing)
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if !row.indices.isEmpty, needed > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
