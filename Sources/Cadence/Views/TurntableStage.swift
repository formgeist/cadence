import AppKit
import CoreImage
import SwiftUI
import CadenceCore

/// The immersive view's turntable scene: a photographic room with the
/// current cover propped on a ledge, above a record console with the deck
/// playing it, a framed print of the artist and a bin of other records.
///
/// The room is rendered ahead of time in Blender (`Scripts/turntable-scene`)
/// as a handful of layers, once lit by day and once by night, and only the
/// parts that change are composited here:
///
/// - the cover, laid onto the sleeve and multiplied by the sleeve's own
///   lighting so it sits in the room's light rather than on top of it;
/// - the artist's photo in the frame, and covers in the bin, the same way;
/// - the cover again as the record label, spinning at 33⅓ beneath the label's
///   fixed lighting, then the spindle back on top;
/// - the tonearm, one pre-rendered frame per angle with its shadow, swinging
///   onto the record and walking inward with the track.
///
/// The scene fills whatever it is given, cropping the edges of the room
/// rather than letterboxing it.
struct TurntableStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var artworkID: Artwork.ID?
    /// The artist's photo, for the frame on the wall.
    var posterArtworkID: Artwork.ID?
    /// Covers for the bin, front record first. Records past the end of the
    /// list keep the plain sleeves they were rendered with.
    var binArtworkIDs: [Artwork.ID] = []
    var isNight: Bool
    var isPlaying: Bool
    /// 0…1 through the current track.
    var progress: Double
    var accessibilityLabel: String?

    /// Angle at the moment of the last play/pause, and when that was. The
    /// record's angle is derived from these rather than animated, so pausing
    /// freezes it exactly where it is and playing picks up from there. Kept
    /// here, above the day and night layers, so switching between them
    /// leaves the record where it was.
    @State private var restingAngle: Double = 0
    @State private var spinStart: Date = .now

    /// 33⅓ rpm.
    private static let degreesPerSecond = 200.0

    private var spins: Bool { isPlaying && !reduceMotion }

    var body: some View {
        if let scene = TurntableScene.shared {
            GeometryReader { geometry in
                let size = scene.layout.size
                let scale = max(geometry.size.width / size.width,
                                geometry.size.height / size.height)

                ZStack {
                    SceneLayers(
                        scene: scene, lighting: scene.lighting(night: isNight),
                        artworkID: artworkID, posterArtworkID: posterArtworkID,
                        binArtworkIDs: binArtworkIDs,
                        isPlaying: isPlaying, progress: progress, spins: spins,
                        spin: spin(at:))
                        .id(isNight)
                        .transition(.opacity)
                }
                .animation(.easeInOut(duration: 0.9), value: isNight)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .scaleEffect(scale)
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel ?? "Turntable")
            .accessibilityAddTraits(.isImage)
            .onChange(of: spins) { _, nowSpinning in
                let now = Date.now
                if nowSpinning {
                    spinStart = now
                } else {
                    restingAngle += now.timeIntervalSince(spinStart) * Self.degreesPerSecond
                }
            }
            .onAppear { spinStart = .now }
        } else {
            Color.clear
        }
    }

    private func spin(at date: Date) -> Double {
        guard spins else { return restingAngle }
        return restingAngle + date.timeIntervalSince(spinStart) * Self.degreesPerSecond
    }
}

// MARK: - Layers

private struct SceneLayers: View {
    @Environment(ArtworkLoader.self) private var loader

    let scene: TurntableScene
    let lighting: TurntableScene.Lighting
    var artworkID: Artwork.ID?
    var posterArtworkID: Artwork.ID?
    var binArtworkIDs: [Artwork.ID]
    var isPlaying: Bool
    var progress: Double
    var spins: Bool
    var spin: (Date) -> Double

    private var layout: TurntableScene.Layout { scene.layout }

    private var armAngle: Double {
        let angles = layout.angles
        guard isPlaying else { return angles.rest }
        return angles.start + min(max(progress, 0), 1) * (angles.end - angles.start)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            image(lighting.background, size: layout.size)

            // The bin, back to front so each record's map already leaves out
            // what the ones in front of it hide.
            ForEach(Array(zip(layout.bin, lighting.bin).enumerated().reversed()), id: \.offset) { index, pair in
                if index < binArtworkIDs.count {
                    lit(by: pair.1, in: pair.0.rect) {
                        warped(binArtworkIDs[index], onto: pair.0.quad, displaySize: 200)
                    }
                }
            }

            // The print in the frame. Covers stand in for artists with no
            // photo, which suits a print as well.
            if posterArtworkID != nil {
                lit(by: lighting.posterLight, in: layout.posterLight) {
                    warped(posterArtworkID, onto: layout.poster, displaySize: 400)
                }
            }

            // The sleeve on the ledge.
            lit(by: lighting.sleeveLight, in: layout.sleeveLight) {
                warped(artworkID, onto: layout.sleeve, displaySize: 600)
            }

            // The label, turning with the record: a circle spun flat, then
            // squashed to the ellipse the camera sees.
            lit(by: lighting.labelLight, in: layout.labelLight) {
                let label = Quad(layout.label)
                TimelineView(.animation(paused: !spins)) { context in
                    ArtworkView(artworkID: artworkID, displaySize: 200)
                        .frame(width: label.width, height: label.width)
                        .clipShape(Circle())
                        .rotationEffect(.degrees(spin(context.date)))
                }
                .frame(width: label.width, height: label.width)
                .scaleEffect(x: 1, y: label.height / label.width)
                .offset(x: label.centre.x - label.width / 2, y: label.centre.y - label.width / 2)
            }

            image(lighting.spindle, size: layout.spindle.size)
                .offset(x: layout.spindle.minX, y: layout.spindle.minY)

            ArmLayer(scene: scene, lighting: lighting, angle: armAngle)
                .animation(.spring(response: 1.4, dampingFraction: 0.92), value: isPlaying)
                .animation(.linear(duration: 1), value: progress)
        }
    }

    /// A cover pinned by its corners to `quad`, perspective and all.
    @ViewBuilder
    private func warped(_ id: Artwork.ID?, onto points: [CGPoint], displaySize: Int) -> some View {
        let quad = Quad(points)
        if let id, let source = loader.image(for: id, size: displaySize),
           let warped = PerspectiveWarp.image(source, key: "\(id)-\(displaySize)", onto: quad) {
            Image(nsImage: warped)
                .resizable()
                .interpolation(.high)
                .frame(width: quad.bounds.width, height: quad.bounds.height)
                .offset(x: quad.bounds.minX, y: quad.bounds.minY)
        } else {
            // Not loaded yet, or no art: the cover's own placeholder,
            // squared onto the quad's bounds.
            ArtworkView(artworkID: id, displaySize: displaySize)
                .frame(width: quad.bounds.width, height: quad.bounds.height)
                .offset(x: quad.bounds.minX, y: quad.bounds.minY)
        }
    }

    /// `content` multiplied by a pre-rendered light map, so it takes on the
    /// room's light, shadows and falloff, and cut to the map's outline, so it
    /// covers exactly the part of the sleeve, label or print the camera saw.
    private func lit(by light: NSImage, in rect: CGRect,
                     @ViewBuilder content: () -> some View) -> some View {
        let map = image(light, size: rect.size).offset(x: rect.minX, y: rect.minY)
        return ZStack(alignment: .topLeading) {
            content()
            map.blendMode(.multiply)
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .compositingGroup()
        .mask(alignment: .topLeading) { map }
    }

    private func image(_ image: NSImage, size: CGSize) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: size.height)
    }
}

/// The tonearm frame nearest `angle`. Animatable, so a spring on the angle
/// steps through every frame in between instead of jumping to the last.
private struct ArmLayer: View, @preconcurrency Animatable {
    let scene: TurntableScene
    let lighting: TurntableScene.Lighting
    var angle: Double

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let rect = scene.layout.arm.rect
        Image(nsImage: lighting.armFrame(nearest: angle))
            .resizable()
            .interpolation(.high)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }
}

// MARK: - Perspective

/// Pins an image by its corners to a quad in the scene. Done with Core Image
/// rather than `projectionEffect`, which the snapshot renderer drops, and
/// cached, since the same cover lands on the same quad every frame.
@MainActor
private enum PerspectiveWarp {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    /// The image cropped to the quad's proportions, as a print is trimmed to
    /// its frame, then warped onto it. The result covers `quad.bounds`.
    static func image(_ source: NSImage, key: String, onto quad: Quad) -> NSImage? {
        let bounds = quad.bounds
        let cacheKey = "\(key)@\(quad.points.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: ";"))" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }

        guard let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var input = CIImage(cgImage: cg)

        // Aspect-fill crop to the quad's own shape.
        let aspect = quad.width / max(quad.height, 1)
        let extent = input.extent
        var crop = extent
        if extent.width / extent.height > aspect {
            crop.size.width = extent.height * aspect
            crop.origin.x = extent.midX - crop.width / 2
        } else {
            crop.size.height = extent.width / aspect
            crop.origin.y = extent.midY - crop.height / 2
        }
        input = input.cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))

        // Core Image is bottom-left origin; the scene is top-left.
        func point(_ p: CGPoint) -> CIVector {
            CIVector(x: p.x - bounds.minX, y: bounds.maxY - p.y)
        }
        guard let filter = CIFilter(name: "CIPerspectiveTransform") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(point(quad.points[0]), forKey: "inputTopLeft")
        filter.setValue(point(quad.points[1]), forKey: "inputTopRight")
        filter.setValue(point(quad.points[2]), forKey: "inputBottomRight")
        filter.setValue(point(quad.points[3]), forKey: "inputBottomLeft")
        guard let output = filter.outputImage,
              let rendered = context.createCGImage(output, from: CGRect(origin: .zero, size: bounds.size))
        else { return nil }

        let image = NSImage(cgImage: rendered, size: bounds.size)
        cache.setObject(image, forKey: cacheKey)
        return image
    }
}

// MARK: - Assets

/// The rendered layers and where they go, loaded once from the app's
/// resource bundle. `nil` if the bundle is missing, in which case the
/// immersive view falls back to the cover on its own.
@MainActor
final class TurntableScene {
    struct Layout: Decodable {
        struct Angles: Decodable {
            var rest: Double
            var start: Double
            var end: Double
        }

        struct Arm: Decodable {
            struct Frame: Decodable {
                var angle: Double
                var image: String
            }

            private var rectValues: [Double]
            var frames: [Frame]
            var rect: CGRect { rectFrom(rectValues) }

            enum CodingKeys: String, CodingKey {
                case rectValues = "rect"
                case frames
            }
        }

        /// One record in the bin: its light map, where that goes, and the
        /// corners of its front face.
        struct BinRecord: Decodable {
            var image: String
            private var rectValues: [Double]
            private var quadValues: [[Double]]
            var rect: CGRect { rectFrom(rectValues) }
            var quad: [CGPoint] { quadValues.map { CGPoint(x: $0[0], y: $0[1]) } }

            enum CodingKeys: String, CodingKey {
                case image
                case rectValues = "rect"
                case quadValues = "quad"
            }
        }

        private var sizeValues: [Double]
        private var sleeveValues: [[Double]]
        private var labelValues: [[Double]]
        private var posterValues: [[Double]]
        private var sleeveLightValues: [Double]
        private var labelLightValues: [Double]
        private var posterLightValues: [Double]
        private var spindleValues: [Double]
        var angles: Angles
        var arm: Arm
        var bin: [BinRecord]

        var size: CGSize { CGSize(width: sizeValues[0], height: sizeValues[1]) }
        var sleeve: [CGPoint] { sleeveValues.map { CGPoint(x: $0[0], y: $0[1]) } }
        var label: [CGPoint] { labelValues.map { CGPoint(x: $0[0], y: $0[1]) } }
        var poster: [CGPoint] { posterValues.map { CGPoint(x: $0[0], y: $0[1]) } }
        var sleeveLight: CGRect { rectFrom(sleeveLightValues) }
        var labelLight: CGRect { rectFrom(labelLightValues) }
        var posterLight: CGRect { rectFrom(posterLightValues) }
        var spindle: CGRect { rectFrom(spindleValues) }

        enum CodingKeys: String, CodingKey {
            case sizeValues = "size"
            case sleeveValues = "sleeve"
            case labelValues = "label"
            case posterValues = "poster"
            case sleeveLightValues = "sleeveLight"
            case labelLightValues = "labelLight"
            case posterLightValues = "posterLight"
            case spindleValues = "spindle"
            case angles, arm, bin
        }
    }

    /// One lighting of the room: every layer that depends on the light.
    /// Positions are shared, in `Layout`.
    final class Lighting {
        let background: NSImage
        let sleeveLight: NSImage
        let labelLight: NSImage
        let posterLight: NSImage
        let spindle: NSImage
        let bin: [NSImage]
        private let armFrames: [(angle: Double, image: NSImage)]

        init?(folder: URL, layout: Layout) {
            func load(_ name: String) -> NSImage? {
                NSImage(contentsOf: folder.appendingPathComponent(name))
            }
            guard let background = load("background.jpg"),
                  let sleeveLight = load("sleeve-light.png"),
                  let labelLight = load("label-light.png"),
                  let posterLight = load("poster-light.png"),
                  let spindle = load("spindle.png")
            else { return nil }

            let frames = layout.arm.frames.compactMap { frame in
                load("\(frame.image).png").map { (angle: frame.angle, image: $0) }
            }
            guard !frames.isEmpty else { return nil }

            self.background = background
            self.sleeveLight = sleeveLight
            self.labelLight = labelLight
            self.posterLight = posterLight
            self.spindle = spindle
            // Stops at the first record missing a map, so `bin` lines up
            // with `layout.bin` from the front.
            var bin: [NSImage] = []
            for record in layout.bin {
                guard let image = load("\(record.image).png") else { break }
                bin.append(image)
            }
            self.bin = bin
            self.armFrames = frames
        }

        func armFrame(nearest angle: Double) -> NSImage {
            var best = armFrames[0]
            for frame in armFrames where abs(frame.angle - angle) < abs(best.angle - angle) {
                best = frame
            }
            return best.image
        }
    }

    let layout: Layout
    private let day: Lighting?
    private let night: Lighting?

    static let shared: TurntableScene? = TurntableScene()

    private init?() {
        guard let folder = Self.folder,
              let data = try? Data(contentsOf: folder.appendingPathComponent("layout.json")),
              let layout = try? JSONDecoder().decode(Layout.self, from: data)
        else { return nil }

        let day = Lighting(folder: folder.appendingPathComponent("day"), layout: layout)
        let night = Lighting(folder: folder.appendingPathComponent("night"), layout: layout)
        guard day != nil || night != nil else { return nil }
        self.layout = layout
        self.day = day
        self.night = night
    }

    /// The lighting asked for, or the other if only one is bundled.
    func lighting(night isNight: Bool) -> Lighting {
        (isNight ? night ?? day : day ?? night)!
    }

    /// The `Turntable` folder in the app's resource bundle. Searched for the
    /// way `FontLoader` does it, rather than through `Bundle.module`, whose
    /// accessor never looks in an assembled app's `Contents/Resources`.
    private static var folder: URL? {
        let name = "Cadence_Cadence.bundle"
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(name),
            Bundle.main.bundleURL.appendingPathComponent(name),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name),
        ]
        for case let url? in candidates {
            guard let bundle = Bundle(url: url) else { continue }
            let folder = (bundle.resourceURL ?? url).appendingPathComponent("Turntable")
            if FileManager.default.fileExists(atPath: folder.path) { return folder }
        }
        return nil
    }
}

/// `[x0, y0, x1, y1]` in pixels, as `render_layers.py` writes them.
private func rectFrom(_ values: [Double]) -> CGRect {
    CGRect(x: values[0], y: values[1], width: values[2] - values[0], height: values[3] - values[1])
}

// MARK: - Geometry

/// Four corners from `layout.json`: top-left, top-right, bottom-right,
/// bottom-left.
private struct Quad {
    let points: [CGPoint]

    init(_ points: [CGPoint]) { self.points = points }

    var bounds: CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// Mean of the top and bottom edges.
    var width: CGFloat { ((points[1].x - points[0].x) + (points[2].x - points[3].x)) / 2 }

    /// Mean of the left and right edges.
    var height: CGFloat { ((points[3].y - points[0].y) + (points[2].y - points[1].y)) / 2 }

    var centre: CGPoint {
        CGPoint(x: points.map(\.x).reduce(0, +) / 4, y: points.map(\.y).reduce(0, +) / 4)
    }
}
