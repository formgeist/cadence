import CoreGraphics
import ImageIO
import SwiftUI
import WidgetKit

/// One step of the Memory widget's timeline: a card and its decoded cover,
/// or neither when the app has handed over no memories yet.
public struct MemoryWidgetEntry: TimelineEntry {
    public var date: Date
    public var card: WidgetMemory?
    public var cover: CGImage?

    public init(date: Date, card: WidgetMemory? = nil, cover: CGImage? = nil) {
        self.date = date
        self.card = card
        self.cover = cover
    }

    public static var preview: MemoryWidgetEntry { MemoryWidgetEntry(
        date: .now,
        card: WidgetMemory(id: "preview", text: "The summer we drove to the coast with the windows down.",
                           heading: "A song", detail: "An artist · A record", createdAt: .now, cover: nil)) }

    /// The timeline from `start`: every card in the store, one per turn, each
    /// with its cover decoded at most `maxPixelSize` on a side (a widget
    /// extension runs in little memory). One empty entry when there are none.
    public static func timeline(from store: MemoryWidgetStore?, start: Date = .now,
                                maxPixelSize: Int = 700) -> [MemoryWidgetEntry] {
        let cards = store?.read() ?? []
        guard let store, !cards.isEmpty else { return [MemoryWidgetEntry(date: start)] }
        return MemoryRotation.schedule(cards, from: start).map { step in
            MemoryWidgetEntry(date: step.date, card: step.card,
                              cover: store.coverURL(for: step.card).flatMap { decode($0, maxPixelSize: maxPixelSize) })
        }
    }

    private static func decode(_ url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// A memory over the cover of the album it belongs to. Small and large set
/// the note at the foot of the cover, darkening toward it; medium sets the
/// cover beside the note on a blurred copy of itself.
public struct MemoryWidgetView: View {
    var entry: MemoryWidgetEntry
    @Environment(\.widgetFamily) private var family

    private static let ink = Color(red: 0.055, green: 0.055, blue: 0.067)
    private static let accent = Color(red: 0.96, green: 0.45, blue: 0.38)

    public init(entry: MemoryWidgetEntry) {
        self.entry = entry
    }

    public var body: some View {
        Group {
            if let card = entry.card {
                switch family {
                case .systemMedium: medium(card)
                case .systemLarge: overCover(card, quoteSize: 20, lines: 6, padding: 18)
                default: overCover(card, quoteSize: 14, lines: 4, padding: 13)
                }
            } else {
                empty
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) { background }
    }

    // MARK: - Layouts

    /// Small and large: the note at the foot of the cover.
    private func overCover(_ card: WidgetMemory, quoteSize: CGFloat, lines: Int, padding: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            if family == .systemLarge { label }
            Text(quoted(card.text))
                .font(.system(size: quoteSize, weight: .semibold))
                .lineLimit(lines)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
            Text(family == .systemLarge ? "\(card.heading) · \(card.detail)" : card.heading)
                .font(.system(size: quoteSize * 0.78, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
    }

    /// Medium: the cover beside the note.
    private func medium(_ card: WidgetMemory) -> some View {
        HStack(spacing: 14) {
            coverImage
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 9, y: 4)
            VStack(alignment: .leading, spacing: 5) {
                label
                Text(quoted(card.text))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(4)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Text(card.heading)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(card.detail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 4) {
            label
            Spacer(minLength: 0)
            Text("Memories you keep on songs and records show here.")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(14)
    }

    private var label: some View {
        Text("A memory")
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .textCase(.uppercase)
            .kerning(1)
            .foregroundStyle(Self.accent)
            .widgetAccentable()
    }

    private func quoted(_ text: String) -> String { "\u{201C}\(text)\u{201D}" }

    // MARK: - Background

    @ViewBuilder private var coverImage: some View {
        if let cover = entry.cover {
            Image(decorative: cover, scale: 1).resizable()
        } else {
            LinearGradient(colors: [Color(red: 0.16, green: 0.16, blue: 0.19), Self.ink],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    @ViewBuilder private var background: some View {
        ZStack {
            Self.ink
            if entry.card != nil {
                if family == .systemMedium {
                    coverImage
                        .aspectRatio(contentMode: .fill)
                        .blur(radius: 26, opaque: true)
                        .scaleEffect(1.5)
                        .opacity(0.9)
                    Self.ink.opacity(0.5)
                } else {
                    // The whole cover, darkening toward the foot so the note
                    // reads over any picture. Small has the note over most of
                    // its height, so its fade starts near the top and goes
                    // darker.
                    coverImage.aspectRatio(contentMode: .fill)
                    let small = family == .systemSmall
                    LinearGradient(stops: small ? [
                        .init(color: .clear, location: 0),
                        .init(color: Self.ink.opacity(0.7), location: 0.4),
                        .init(color: Self.ink.opacity(0.95), location: 1),
                    ] : [
                        .init(color: .clear, location: 0.3),
                        .init(color: Self.ink.opacity(0.92), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .clipped()
    }
}
