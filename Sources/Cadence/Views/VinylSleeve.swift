import SwiftUI

/// The one switch for the app's realistic visual effects (so far the record
/// sleeve finish on covers). Off for anyone who finds gloss, bevels and
/// shadows distracting or hard to read; covers then show as plain art.
enum VisualEffects {
    static let realisticKey = "appearance.realisticEffects"
}

/// Dresses square artwork as a 12" record sleeve: a card edge with real
/// thickness, worn corners, a shrink-wrap gloss and layered contact + ambient
/// shadows. Purely decorative;
/// the content keeps its own hit testing and accessibility.
struct VinylSleeve<Content: View>: View {
    var cornerRadius: CGFloat = 2.5
    /// Grid cards: the same look without the soft blur and big shadow, which
    /// are costly across thousands of cells.
    var compact = false
    /// Hovered cards show the plain cover: every effect fades out.
    var flat = false
    @ViewBuilder var content: () -> Content
    @AppStorage(VisualEffects.realisticKey) private var realistic = true

    var body: some View {
        if realistic { sleeve } else { content() }
    }

    private var sleeve: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        return content()
            .clipShape(shape)
            // Shrink-wrap: glossy film over the card, spine-side darkening
            // and worn corners.
            .overlay { Sheen().clipShape(shape).opacity(flat ? 0 : 1) }
            // Bevelled card edge: light catches top/left, falls off bottom/right.
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.23), .white.opacity(0.24),
                                            .black.opacity(0.19)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.25)
                .opacity(flat ? 0 : 1)
            }
            // Pasteboard thickness: a darker slab peeking out below and right.
            .background(alignment: .topLeading) {
                shape.fill(Color(white: 0.16))
                    .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
                    .offset(x: 2, y: 0.5)
                    .opacity(flat ? 0 : 1)
            }
            // Contact shadow plus a long soft one so it sits on the pane.
            .shadow(color: .black.opacity(flat ? 0 : 0.55), radius: 1.5, x: 1, y: 2)
            .shadow(color: .black.opacity(compact || flat ? 0 : 0.5), radius: compact ? 0.01 : 2, y: compact ? 0 : 1)
            .animation(.easeOut(duration: 0.12), value: flat)
    }
}

struct Sheen: View {
    var body: some View {
        ZStack {
            // Broad falloff: lit top-left, shaded bottom-right.
            LinearGradient(stops: [
                .init(color: .white.opacity(0.11), location: 0),
                .init(color: .white.opacity(0.03), location: 0.4),
                .init(color: .clear, location: 0.6),
                .init(color: .black.opacity(0.18), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            // Specular streak: the hard-edged reflection of a window in
            // plastic, running corner to corner.
            LinearGradient(stops: [
                .init(color: .clear, location: 0.22),
                .init(color: .white.opacity(0.06), location: 0.34),
                .init(color: .white.opacity(0.01), location: 0.46),
                .init(color: .clear, location: 0.48),
                .init(color: .white.opacity(0.02), location: 0.54),
                .init(color: .clear, location: 0.62),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            // Film pulled tight over the edge: a bright line along the top
            // and left where it catches light.
            LinearGradient(colors: [.white.opacity(0.08), .clear],
                           startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.025))
            LinearGradient(colors: [.white.opacity(0.03), .clear],
                           startPoint: .leading, endPoint: UnitPoint(x: 0.02, y: 0.5))
            // Spine-side darkening, the way a sleeve curves near its fold.
            LinearGradient(colors: [.black.opacity(0.07), .clear],
                           startPoint: .leading, endPoint: UnitPoint(x: 0.03, y: 0.5))
            // Worn corner: a whisper of pale card showing through at the tips.
            RadialGradient(colors: [.white.opacity(0.22), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 14)
            RadialGradient(colors: [.white.opacity(0.18), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 12)
        }
        .allowsHitTesting(false)
    }
}

/// The sleeve's gloss and bevel alone, no cover, for pinning over artwork
/// that is drawn some other way, such as the records in the turntable room's
/// bin. Rendered once and shared.
struct VinylSleeveGloss: View {
    var cornerRadius: CGFloat = 2.5

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            Sheen()
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.23), .white.opacity(0.24),
                                        .black.opacity(0.19)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 0.25)
        }
        .clipShape(shape)
    }

    /// A square render, sized like the Now Playing cover the effect was
    /// tuned on so its edge widths and corner wear keep their proportions.
    @MainActor static let image: NSImage? = {
        let renderer = ImageRenderer(content: VinylSleeveGloss().frame(width: 340, height: 340))
        renderer.scale = 2
        return renderer.nsImage
    }()
}
