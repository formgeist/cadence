import AppKit
import CoreImage
import SceneKit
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
/// - the tonearm, a live 3D model seen through the render's own camera
///   (`TurntableArmScene`), walking inward with the track and lifting off
///   the record when playback stops.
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
    /// Called when the lamp is clicked, to flip between day and night. Nil
    /// leaves the lamp as part of the picture.
    var onToggleLamp: (() -> Void)?
    /// Called when the cover on the ledge is clicked.
    var onOpenSleeve: (() -> Void)?
    /// Called with the slot of a clicked record in the bin, 0 at the front.
    var onOpenBin: ((Int) -> Void)?
    /// Called as the wheel or trackpad scrolls over the bin: +1 to go deeper
    /// into the crate, -1 to come back.
    var onScrollBin: ((Int) -> Void)?

    /// The lamp's footprint in scene pixels: the shade, stem and foot.
    private static let lampRect = CGRect(x: 1940, y: 535, width: 350, height: 545)

    /// Everything the bin's records cover.
    private static func binRect(in layout: TurntableScene.Layout) -> CGRect {
        layout.bin.map(\.rect).reduce(CGRect.null) { $0.union($1) }
            .intersection(CGRect(origin: .zero, size: layout.size))
    }

    /// The record under `point`: the front-most one whose face holds it, as
    /// the ones behind show only above those in front.
    private static func binSlot(at point: CGPoint, in layout: TurntableScene.Layout) -> Int? {
        layout.bin.indices.first { Polygon.contains(point, in: layout.bin[$0].quad) }
    }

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
                .overlay(alignment: .topLeading) {
                    if let onToggleLamp {
                        Color.clear
                            .frame(width: Self.lampRect.width, height: Self.lampRect.height)
                            .contentShape(Rectangle())
                            .onTapGesture(perform: onToggleLamp)
                            .pointingHandCursor()
                            .offset(x: Self.lampRect.minX, y: Self.lampRect.minY)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let onOpenSleeve {
                        // Sized and placed to the cover's own bounds rather
                        // than the whole scene: a tap gesture makes its whole
                        // frame clickable, and a scene-sized one would sit
                        // over the lamp.
                        let quad = scene.layout.sleeve
                        let bounds = Quad(quad).bounds
                        let local = quad.map { CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY) }
                        Polygon(points: local)
                            .fill(Color.clear)
                            .frame(width: bounds.width, height: bounds.height)
                            .contentShape(Polygon(points: local))
                            .onTapGesture(perform: onOpenSleeve)
                            .pointingHandCursor()
                            .offset(x: bounds.minX, y: bounds.minY)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let onOpenBin {
                        let rect = Self.binRect(in: scene.layout)
                        Color.clear
                            .frame(width: rect.width, height: rect.height)
                            .contentShape(Rectangle())
                            .onTapGesture { location in
                                let point = CGPoint(x: location.x + rect.minX, y: location.y + rect.minY)
                                if let slot = Self.binSlot(at: point, in: scene.layout) { onOpenBin(slot) }
                            }
                            // A hand only over a record, not the empty wall
                            // inside the crate's bounding box.
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    let point = CGPoint(x: location.x + rect.minX, y: location.y + rect.minY)
                                    (Self.binSlot(at: point, in: scene.layout) == nil
                                        ? NSCursor.arrow : NSCursor.pointingHand).set()
                                case .ended:
                                    NSCursor.arrow.set()
                                }
                            }
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .scaleEffect(scale)
                .frame(width: geometry.size.width, height: geometry.size.height)
                // The scroll catcher is an AppKit view, which SwiftUI's scale
                // doesn't reach, so it is placed in view coordinates.
                .overlay(alignment: .topLeading) {
                    if let onScrollBin {
                        let rect = Self.binRect(in: scene.layout)
                        BinScrollCatcher(onStep: onScrollBin)
                            .frame(width: rect.width * scale, height: rect.height * scale)
                            .offset(x: (geometry.size.width - size.width * scale) / 2 + rect.minX * scale,
                                    y: (geometry.size.height - size.height * scale) / 2 + rect.minY * scale)
                    }
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel ?? "Turntable")
            .accessibilityAddTraits(.isImage)
            .accessibilityAction(named: isNight ? "Switch to day" : "Switch to night") {
                onToggleLamp?()
            }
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

// MARK: - Hit testing

private struct Polygon: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }

    /// Even-odd ray cast.
    static func contains(_ point: CGPoint, in polygon: [CGPoint]) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > point.y) != (b.y > point.y),
               point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }
}

/// Reports scrolling over its frame as whole steps, one per wheel notch or
/// per stretch of trackpad travel, and lets every other event through to the
/// views beneath.
private struct BinScrollCatcher: NSViewRepresentable {
    var onStep: (Int) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onStep = onStep
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.onStep = onStep }

    final class CatcherView: NSView {
        var onStep: (Int) -> Void = { _ in }
        private var travel: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
        }

        override func scrollWheel(with event: NSEvent) {
            // Down the page is deeper into the crate.
            let notch: CGFloat = event.hasPreciseScrollingDeltas ? 28 : 1
            travel -= event.scrollingDeltaY / notch
            if event.phase == .ended || event.momentumPhase == .ended { travel = 0 }
            while abs(travel) >= 1 {
                let step = travel > 0 ? 1 : -1
                onStep(step)
                travel -= CGFloat(step)
            }
        }
    }
}

// MARK: - Layers

private struct SceneLayers: View {
    @Environment(ArtworkLoader.self) private var loader
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(VisualEffects.realisticKey) private var realisticEffects = true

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

    /// Where the arm sits across the record. It stays over the record
    /// throughout: paused or stopped it lifts in place rather than swinging
    /// back to its rest.
    private var armAngle: Double {
        let angles = layout.angles
        return angles.start + min(max(progress, 0), 1) * (angles.end - angles.start)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            image(lighting.background, size: layout.size)

            // The bin, back to front so each record's map already leaves out
            // what the ones in front of it hide.
            // Every slot is drawn: one with no album yet, or none to give
            // it, is black card rather than the render's placeholder sleeve.
            ForEach(Array(zip(layout.bin, lighting.bin).enumerated().reversed()), id: \.offset) { index, pair in
                lit(by: pair.1, in: pair.0.rect) {
                    ZStack(alignment: .topLeading) {
                        warped(binArtworkIDs.indices.contains(index) ? binArtworkIDs[index] : nil,
                               onto: pair.0.quad, displaySize: 200)
                        // Shrink-wrap over the sleeve, in the same
                        // perspective, lit by the room like the cover.
                        gloss(onto: pair.0.quad)
                    }
                }
            }

            // The print in the frame. Covers stand in for artists with no
            // photo, which suits a print as well.
            lit(by: lighting.posterLight, in: layout.posterLight) {
                warped(posterArtworkID, onto: layout.poster, displaySize: 400)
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
                    ZStack {
                        if let image = loader.image(for: artworkID, size: 200) {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .id(artworkID)
                                .transition(.opacity)
                        } else {
                            Self.blankCard
                        }
                    }
                    .animation(Self.coverFade, value: CoverState(
                        id: artworkID, loaded: loader.image(for: artworkID, size: 200) != nil))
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

            if let arm = lighting.arm {
                ArmView(arm: arm, rect: layout.arm.rect, angle: armAngle,
                        lifted: !isPlaying, animated: !reduceMotion)
                    .frame(width: layout.arm.rect.width, height: layout.arm.rect.height)
                    .offset(x: layout.arm.rect.minX, y: layout.arm.rect.minY)
                    .allowsHitTesting(false)
            }
        }
    }

    /// A cover pinned by its corners to `quad`, perspective and all. A new
    /// cover, or one that has just loaded, fades in over the old one rather
    /// than landing in a single frame.
    private func warped(_ id: Artwork.ID?, onto points: [CGPoint], displaySize: Int) -> some View {
        // A little past the edges: the light map's outline is anti-aliased
        // and the white sleeve it was rendered from shows as a rim if the
        // cover stops exactly on it. The map's mask trims the overhang.
        let quad = Quad(points).outset(by: 3)
        let warped = id.flatMap { id in
            loader.image(for: id, size: displaySize).flatMap {
                PerspectiveWarp.image($0, key: "\(id)-\(displaySize)", onto: quad)
            }
        }
        return ZStack(alignment: .topLeading) {
            if let warped {
                Image(nsImage: warped)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: quad.bounds.width, height: quad.bounds.height)
                    .offset(x: quad.bounds.minX, y: quad.bounds.minY)
                    .id(CoverState(id: id, loaded: true))
                    .transition(.opacity)
            } else {
                // Not loaded yet, or no art: plain black card, lit by the
                // room like the cover would be. The app's striped
                // placeholder reads as grey here.
                Self.blankCard
                    .frame(width: quad.bounds.width, height: quad.bounds.height)
                    .offset(x: quad.bounds.minX, y: quad.bounds.minY)
                    .id(CoverState(id: id, loaded: false))
                    .transition(.opacity)
            }
        }
        .animation(Self.coverFade, value: CoverState(id: id, loaded: warped != nil))
    }

    /// The sleeve's gloss pinned to `points` the way `warped` pins a cover.
    @ViewBuilder
    private func gloss(onto points: [CGPoint]) -> some View {
        let quad = Quad(points).outset(by: 3)
        if realisticEffects, let source = VinylSleeveGloss.image,
           let warped = PerspectiveWarp.image(source, key: "gloss", onto: quad) {
            Image(nsImage: warped)
                .resizable()
                .interpolation(.high)
                .frame(width: quad.bounds.width, height: quad.bounds.height)
                .offset(x: quad.bounds.minX, y: quad.bounds.minY)
        }
    }

    /// How long a cover takes to fade in when the record, the artist or the
    /// bin changes.
    static let coverFade = Animation.easeInOut(duration: 0.7)

    /// What stands in for art that hasn't loaded or doesn't exist: black
    /// card, just light enough that the room's light still falls on it.
    static let blankCard = Color(white: 0.09)

    private struct CoverState: Hashable {
        var id: Artwork.ID?
        var loaded: Bool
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

/// The live tonearm, cropped to `rect` of the room. SceneKit animates the
/// arm itself, frame by frame on the display's clock, so SwiftUI only
/// passes on where it should be.
private struct ArmView: NSViewRepresentable {
    let arm: TurntableArmScene
    let rect: CGRect
    var angle: Double
    var lifted: Bool
    var animated: Bool

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: CGRect(origin: .zero, size: rect.size))
        view.scene = arm.scene
        view.pointOfView = arm.cameraNode
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 120
        view.rendersContinuously = false
        arm.crop(to: rect)
        arm.show(angle: angle, lifted: lifted, animated: false)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        arm.show(angle: angle, lifted: lifted, animated: animated)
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

        /// Where the live arm is drawn: everything it and its shadow reach,
        /// lifted or down, anywhere across the record.
        struct Arm: Decodable {
            private var rectValues: [Double]
            var rect: CGRect { rectFrom(rectValues) }

            enum CodingKeys: String, CodingKey {
                case rectValues = "rect"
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
    @MainActor
    final class Lighting {
        let background: NSImage
        let sleeveLight: NSImage
        let labelLight: NSImage
        let posterLight: NSImage
        let spindle: NSImage
        let bin: [NSImage]
        /// The live tonearm, lit for this lighting. Built the first time
        /// the arm is drawn in it.
        private(set) lazy var arm: TurntableArmScene? = TurntableArmScene(
            folder: folder.deletingLastPathComponent(), night: folder.lastPathComponent == "night")
        private let folder: URL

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
            self.folder = folder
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

    /// Each corner pushed `distance` further out on both axes.
    func outset(by distance: CGFloat) -> Quad {
        let centre = centre
        return Quad(points.map { point in
            CGPoint(x: point.x + (point.x < centre.x ? -distance : distance),
                    y: point.y + (point.y < centre.y ? -distance : distance))
        })
    }
}
