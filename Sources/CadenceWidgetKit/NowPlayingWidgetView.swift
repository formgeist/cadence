import AppIntents
import CadenceDesign
import CoreGraphics
import ImageIO
import SwiftUI
import WidgetKit

/// The intents behind the widget's three buttons. Each platform supplies its
/// own: on the Mac they signal the app; on iOS they run in the app's process.
public struct NowPlayingIntents<Toggle: AppIntent, Next: AppIntent, Previous: AppIntent> {
    public var toggle: Toggle
    public var next: Next
    public var previous: Previous

    public init(toggle: Toggle, next: Next, previous: Previous) {
        self.toggle = toggle
        self.next = next
        self.previous = previous
    }
}

/// One timeline entry: a snapshot (nil before anything has played) and the
/// cover it names, decoded.
public struct NowPlayingEntry: TimelineEntry {
    public var date: Date
    public var snapshot: NowPlayingSnapshot?
    public var cover: CGImage?

    public init(date: Date, snapshot: NowPlayingSnapshot?, cover: CGImage?) {
        self.date = date
        self.snapshot = snapshot
        self.cover = cover
    }

    /// Reads the store. The cover is decoded at most `maxPixelSize` on a side:
    /// a widget extension runs in little memory.
    public static func current(from store: WidgetStore?, maxPixelSize: Int = 700) -> NowPlayingEntry {
        guard let store, let snapshot = store.read() else {
            return NowPlayingEntry(date: .now, snapshot: nil, cover: nil)
        }
        let cover = store.cover(for: snapshot).flatMap { decode($0, maxPixelSize: maxPixelSize) }
        return NowPlayingEntry(date: .now, snapshot: snapshot, cover: cover)
    }

    private static func decode(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// For the gallery, before anything has played.
    public static var preview: NowPlayingEntry { NowPlayingEntry(
        date: .now,
        snapshot: NowPlayingSnapshot(
            trackID: "preview", title: "Now Playing", artist: "Cadence", album: "Your library",
            isPlaying: false, elapsed: 74, at: .now, duration: 214),
        cover: nil) }
}

/// The widget at every size. Layouts follow the design canvas: the cover fills
/// small and large with a blurred fade under white text; medium sets a sharp
/// cover beside the text on a blurred copy of itself.
public struct NowPlayingWidgetView<Toggle: AppIntent, Next: AppIntent, Previous: AppIntent>: View {
    var entry: NowPlayingEntry
    var intents: NowPlayingIntents<Toggle, Next, Previous>

    @Environment(\.widgetFamily) private var family

    public init(entry: NowPlayingEntry, intents: NowPlayingIntents<Toggle, Next, Previous>) {
        self.entry = entry
        self.intents = intents
    }

    public var body: some View {
        Group {
            switch family {
            case .systemMedium: medium
            case .systemLarge, .systemExtraLarge: large
            default: small
            }
        }
        .foregroundStyle(Color.white)
        // WidgetKit cross-fades between entries; on a button press that
        // reads as lag. Swap at once instead.
        .transaction { $0.animation = nil }
        .containerBackground(for: .widget) { background }
    }

    // MARK: - Content

    private var snapshot: NowPlayingSnapshot? { entry.snapshot }
    private var isPlaying: Bool { snapshot?.isPlaying ?? false }
    private var title: String { snapshot?.title ?? "Cadence" }
    private var artist: String { snapshot?.artist ?? "Nothing played yet" }
    private var isIdle: Bool { snapshot?.isIdle == true && !isPlaying }

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isIdle { lastPlayedTag }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Tokens.Typography.sans(14, .bold)).lineLimit(1)
                    Text(artist).font(Tokens.Typography.sans(12, .medium))
                        .foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                }
                Spacer(minLength: 0)
                ControlButton(intent: intents.toggle, symbol: toggleSymbol, label: toggleLabel,
                              diameter: 36, glyph: 15)
            }
        }
        .padding(14)
    }

    private var medium: some View {
        HStack(spacing: 14) {
            coverImage
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 9, y: 4)
            VStack(alignment: .leading, spacing: 0) {
                if isIdle {
                    Text("LAST PLAYED").font(Tokens.Typography.mono(9.5, .medium))
                        .tracking(0.8).foregroundStyle(.white.opacity(0.72)).padding(.bottom, 3)
                }
                Text(title).font(Tokens.Typography.sans(15, .bold)).lineLimit(1)
                Text(artist).font(Tokens.Typography.sans(12.5, .medium))
                    .foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                if let album = snapshot?.album, !album.isEmpty {
                    Text(album).font(Tokens.Typography.sans(12.5, .medium))
                        .foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                }
                Spacer(minLength: 6)
                progressBar
                HStack {
                    ControlButton(intent: intents.previous, symbol: "backward.fill",
                                  label: "Previous track", diameter: 34, glyph: 13)
                    Spacer(minLength: 0)
                    ControlButton(intent: intents.toggle, symbol: toggleSymbol, label: toggleLabel,
                                  diameter: 40, glyph: 16, prominent: true)
                    Spacer(minLength: 0)
                    ControlButton(intent: intents.next, symbol: "forward.fill",
                                  label: "Next track", diameter: 34, glyph: 13)
                }
                .padding(.top, 8)
            }
        }
        .padding(14)
    }

    private var large: some View {
        VStack(spacing: 0) {
            HStack {
                if isIdle { lastPlayedTag }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            VStack(spacing: 3) {
                Text(title).font(Tokens.Typography.sans(19, .bold)).lineLimit(1)
                Text(subtitle).font(Tokens.Typography.sans(13.5, .medium))
                    .foregroundStyle(.white.opacity(0.78)).lineLimit(1)
            }
            .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                elapsedText.frame(minWidth: 34, alignment: .leading)
                progressBar
                Text(Self.format(snapshot?.duration ?? 0)).frame(minWidth: 34, alignment: .trailing)
            }
            .font(Tokens.Typography.mono(10.5))
            .foregroundStyle(.white.opacity(0.78))
            .padding(.top, 12)
            HStack(spacing: 26) {
                ControlButton(intent: intents.previous, symbol: "backward.fill",
                              label: "Previous track", diameter: 46, glyph: 18)
                ControlButton(intent: intents.toggle, symbol: toggleSymbol, label: toggleLabel,
                              diameter: 46, glyph: 18)
                ControlButton(intent: intents.next, symbol: "forward.fill",
                              label: "Next track", diameter: 46, glyph: 18)
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }

    private var subtitle: String {
        guard let snapshot else { return artist }
        return snapshot.album.isEmpty ? snapshot.artist : "\(snapshot.artist) — \(snapshot.album)"
    }

    private var lastPlayedTag: some View {
        Text("LAST PLAYED")
            .font(Tokens.Typography.mono(9.5, .medium))
            .tracking(0.8)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var toggleSymbol: String { isPlaying ? "pause.fill" : "play.fill" }
    private var toggleLabel: String { isPlaying ? "Pause" : "Play" }

    // MARK: - Progress

    /// Live while playing: the system advances it without waking the
    /// extension. Still while paused.
    @ViewBuilder private var progressBar: some View {
        Group {
            if let snapshot, snapshot.isPlaying, snapshot.duration > 0 {
                ProgressView(timerInterval: snapshot.startDate...snapshot.endDate, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
            } else {
                ProgressView(value: min(snapshot?.elapsed ?? 0, snapshot?.duration ?? 1),
                             total: max(snapshot?.duration ?? 1, 1))
            }
        }
        .progressViewStyle(.linear)
        .tint(.white)
        .labelsHidden()
    }

    @ViewBuilder private var elapsedText: some View {
        if let snapshot, snapshot.isPlaying, snapshot.duration > 0 {
            Text(timerInterval: snapshot.startDate...snapshot.endDate, countsDown: false)
                .monospacedDigit()
        } else {
            Text(Self.format(snapshot?.elapsed ?? 0))
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    // MARK: - Background

    @ViewBuilder private var coverImage: some View {
        if let cover = entry.cover {
            Image(decorative: cover, scale: 1)
                .resizable()
                .desaturatedWhenAccented()
        } else {
            ZStack {
                LinearGradient(colors: [Color(red: 0.16, green: 0.16, blue: 0.19),
                                        Color(red: 0.08, green: 0.08, blue: 0.1)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white.opacity(0.3))
            }
        }
    }

    @ViewBuilder private var background: some View {
        let scrim = CoverTone.scrim(forLuminance: entry.cover == nil ? nil : snapshot?.coverLuminance)
        // Every cover layer is blurred `opaque` (a blur otherwise fades to
        // transparent at its own edges) and enlarged past the widget, so no
        // edge of the artwork shows as a rectangle inside the frame. The sharp
        // cover is enlarged a little too: many covers carry a thin border or a
        // dark vignette at the very edge.
        ZStack {
            Color(red: 0.055, green: 0.055, blue: 0.067)
            if family == .systemMedium {
                coverImage
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: 26, opaque: true)
                    .scaleEffect(1.5)
                    .opacity(0.9)
                Color(red: 0.055, green: 0.055, blue: 0.067).opacity(0.45)
            } else {
                coverImage
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(1.08)
                coverImage
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: 20, opaque: true)
                    .scaleEffect(1.3)
                    .mask(LinearGradient(stops: [
                        .init(color: .clear, location: scrim.fadeStart),
                        .init(color: .black, location: min(1, scrim.fadeStart + 0.34)),
                    ], startPoint: .top, endPoint: .bottom))
                LinearGradient(stops: [
                    .init(color: .clear, location: scrim.fadeStart),
                    .init(color: Color(red: 0.055, green: 0.055, blue: 0.067).opacity(scrim.opacity), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                if isIdle {
                    // The tag at the top sits on the cover, not the scrim.
                    LinearGradient(colors: [.black.opacity(0.25), .clear],
                                   startPoint: .top, endPoint: .init(x: 0.5, y: 0.25))
                }
            }
        }
        .clipped()
    }
}

/// A round button that runs `intent`.
private struct ControlButton<I: AppIntent>: View {
    var intent: I
    var symbol: String
    var label: String
    var diameter: CGFloat
    var glyph: CGFloat
    var prominent = false

    var body: some View {
        Button(intent: intent) {
            Image(systemName: symbol)
                .contentTransition(.identity)
                .font(.system(size: glyph, weight: .semibold))
                .foregroundStyle(prominent ? Color(red: 0.055, green: 0.055, blue: 0.067) : .white)
                .frame(width: diameter, height: diameter)
                .background(prominent ? Color.white : Color.white.opacity(0.2), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private extension Image {
    /// In a tinted home screen or a dimmed desktop, the cover goes grey rather
    /// than being flattened to a single tint.
    @ViewBuilder func desaturatedWhenAccented() -> some View {
        if #available(macOS 15, iOS 18, *) {
            widgetAccentedRenderingMode(.desaturated)
        } else {
            self
        }
    }
}
