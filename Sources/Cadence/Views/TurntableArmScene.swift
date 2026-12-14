import AppKit
import SceneKit
import simd

/// The tonearm as a live 3D model, drawn through the same camera Blender
/// rendered the room with, so it lands exactly where the rendered arm would.
/// Only the arm and its shadow are drawn; everything else is the photo
/// underneath. Built from `arm-model.json`, which
/// `Scripts/turntable-scene/export_arm.py` writes.
///
/// Positions are Blender's: metres, Z up. A root node turns them to
/// SceneKit's Y up, so the room's lighting environment sits the right way
/// round.
@MainActor
final class TurntableArmScene {
    struct Model: Decodable {
        struct Camera: Decodable {
            var size: [Double]
            var transform: [Float]
            var projection: [Float]
        }

        struct Mesh: Decodable {
            var name: String
            var positions: [Float]
            var normals: [Float]
        }

        struct Light: Decodable {
            var name: String
            var type: String
            var position: [Float]
            var direction: [Float]
            var color: [CGFloat]
            var energy: Double
            var size: Double
        }

        var camera: Camera
        var pivot: [Float]
        var parts: [Mesh]
        var catchers: [Mesh]
        var occluders: [Mesh]
        var lights: [String: [Light]]
    }

    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let model: Model
    /// Turns about the pillar: the swing across the record.
    private let swing = SCNNode()
    /// Tips the arm up about the pivot: the cue.
    private let lift = SCNNode()
    private var lightNodes: [SCNNode] = []
    private let environments: [Bool: NSImage]

    /// `folder` holds `arm-model.json`, and `day/` and `night/` each an
    /// `environment.jpg`.
    convenience init?(folder: URL, night: Bool) {
        self.init(folder: folder)
        light(night: night)
    }

    init?(folder: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("arm-model.json")),
              let model = try? JSONDecoder().decode(Model.self, from: data)
        else { return nil }
        self.model = model
        environments = [
            false: NSImage(contentsOf: folder.appendingPathComponent("day/environment.jpg")),
            true: NSImage(contentsOf: folder.appendingPathComponent("night/environment.jpg")),
        ].compactMapValues { $0 }

        scene.background.contents = NSColor.clear

        let root = SCNNode()
        root.simdTransform = Self.zUpToYUp
        scene.rootNode.addChildNode(root)

        // The arm: swing about Z, then lift about the arm's own X.
        swing.simdPosition = Self.vector(model.pivot)
        root.addChildNode(swing)
        swing.addChildNode(lift)
        let metal = SCNMaterial()
        metal.lightingModel = .physicallyBased
        metal.diffuse.contents = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.15, alpha: 1)
        metal.metalness.contents = 0.8
        metal.roughness.contents = 0.32
        for part in model.parts {
            let node = SCNNode(geometry: Self.geometry(part, material: metal))
            node.castsShadow = true
            lift.addChildNode(node)
        }

        // Surfaces the shadow falls on, drawn as shadow alone.
        let catcher = SCNMaterial()
        catcher.lightingModel = .shadowOnly
        for mesh in model.catchers {
            let node = SCNNode(geometry: Self.geometry(mesh, material: catcher))
            node.castsShadow = false
            root.addChildNode(node)
        }

        // The pillar stands in front of the arm's root: depth only, so the
        // photo's pillar shows through and hides it.
        let hidden = SCNMaterial()
        hidden.colorBufferWriteMask = []
        hidden.writesToDepthBuffer = true
        for mesh in model.occluders {
            let node = SCNNode(geometry: Self.geometry(mesh, material: hidden))
            node.castsShadow = false
            node.renderingOrder = -1
            root.addChildNode(node)
        }

        let camera = SCNCamera()
        cameraNode.camera = camera
        cameraNode.simdTransform = Self.matrix(model.camera.transform)
        root.addChildNode(cameraNode)
    }

    var size: CGSize { CGSize(width: model.camera.size[0], height: model.camera.size[1]) }

    /// Points the camera at `rect` of the full frame only, so a view the
    /// size of `rect` shows just that part, at the same scale.
    func crop(to rect: CGRect) {
        let w = Float(size.width), h = Float(size.height)
        let sx = Float(rect.width) / w, sy = Float(rect.height) / h
        let cx = Float(rect.midX) / w * 2 - 1
        let cy = 1 - Float(rect.midY) / h * 2
        var t = matrix_identity_float4x4
        t.columns.0.x = 1 / sx
        t.columns.1.y = 1 / sy
        t.columns.3.x = -cx / sx
        t.columns.3.y = -cy / sy
        cameraNode.camera?.projectionTransform = SCNMatrix4(t * Self.matrix(model.camera.projection))
    }

    /// The arm at `angle` degrees in from straight, raised `lift` degrees.
    func pose(angle: Double, lift: Double) {
        swing.simdOrientation = simd_quatf(angle: Float(-angle * .pi / 180), axis: [0, 0, 1])
        self.lift.simdOrientation = simd_quatf(angle: Float(-lift * .pi / 180), axis: [1, 0, 0])
    }

    /// How far the cue raises the arm, in degrees: the stylus about 9 mm
    /// clear of the record.
    static let cueLift = 2.2

    private struct Pose: Equatable {
        var angle: Double
        var lifted: Bool
    }

    private var shown: Pose?
    private var moving = false
    private var pending: Pose?

    /// Moves the arm to `angle`, on the record or raised off it. Lifting
    /// and setting down ease over a moment; creeping inward with the track
    /// glides; a jump, as when the next track starts, raises the arm,
    /// carries it across and sets it down again, as a hand on the cue would.
    func show(angle: Double, lifted: Bool, animated: Bool) {
        let target = Pose(angle: angle, lifted: lifted)
        guard animated, let shown else {
            pose(angle: angle, lift: lifted ? Self.cueLift : 0)
            self.shown = target
            return
        }
        guard !moving else { pending = target; return }
        guard target != shown else { return }
        self.shown = target
        moving = true

        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            moving = false
            if let next = pending {
                pending = nil
                show(angle: next.angle, lifted: next.lifted, animated: true)
            }
        }
        if abs(angle - shown.angle) > 1.5 {
            step(shown.lifted ? 0 : 0.35, angle: shown.angle, lift: Self.cueLift) {
                self.step(1.1, angle: angle, lift: Self.cueLift) {
                    self.step(lifted ? 0 : 0.35, angle: angle, lift: lifted ? Self.cueLift : 0, then: finish)
                }
            }
        } else {
            step(lifted != shown.lifted ? 0.45 : 0.6, angle: angle, lift: lifted ? Self.cueLift : 0, then: finish)
        }
    }

    private func step(_ duration: Double, angle: Double, lift: Double, then next: @escaping @MainActor @Sendable () -> Void) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = duration
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        SCNTransaction.completionBlock = { Task { @MainActor in next() } }
        pose(angle: angle, lift: lift)
        SCNTransaction.commit()
    }

    func light(night: Bool) {
        lightNodes.forEach { $0.removeFromParentNode() }
        lightNodes = []
        scene.lightingEnvironment.contents = environments[night]
        scene.lightingEnvironment.intensity = night ? 0.75 : 1.5

        guard let root = scene.rootNode.childNodes.first else { return }
        for source in model.lights[night ? "night" : "day"] ?? [] {
            let light = SCNLight()
            light.color = NSColor(srgbRed: source.color[0], green: source.color[1], blue: source.color[2], alpha: 1)
            light.castsShadow = true
            light.shadowMode = .forward
            light.shadowSampleCount = 16
            light.shadowMapSize = CGSize(width: 2048, height: 2048)
            light.shadowColor = NSColor(white: 0, alpha: night ? 0.55 : 0.2)
            light.zNear = 0.01
            light.zFar = 4

            let node = SCNNode()
            node.light = light
            let position = Self.vector(source.position)
            switch source.type {
            case "point", "spot":
                // A point light casts no shadow in SceneKit; a wide spot
                // from the same place aimed at the arm does.
                light.type = .spot
                light.spotOuterAngle = 150
                light.spotInnerAngle = 100
                light.intensity = 3
                light.shadowRadius = 6
                node.simdTransform = Self.aim(from: position, at: Self.vector(model.pivot) + [-0.08, -0.08, -0.02])
            default:
                light.type = .directional
                // The window is big and close: light, but no shadow worth
                // the name. The sun throws the one the render shows.
                let sun = source.name == "DaySun"
                light.intensity = 35
                light.castsShadow = sun
                light.shadowRadius = 10
                light.orthographicScale = 0.4
                let direction = Self.vector(source.direction)
                node.simdTransform = Self.aim(from: Self.vector(model.pivot) - direction * 1.5, at: Self.vector(model.pivot))
            }
            root.addChildNode(node)
            lightNodes.append(node)
        }
    }

    // MARK: - Building

    /// Blender's Z up to SceneKit's Y up: a quarter turn about X.
    private static let zUpToYUp = simd_float4x4(simd_quatf(angle: -.pi / 2, axis: [1, 0, 0]))

    /// A light at `position` looking at `target`, in the root's Z-up space.
    private static func aim(from position: SIMD3<Float>, at target: SIMD3<Float>) -> simd_float4x4 {
        let back = simd_normalize(position - target)
        let side = simd_normalize(simd_cross([0, 0, 1], back))
        let up = simd_cross(back, side)
        return simd_float4x4(columns: (SIMD4(side, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(position, 1)))
    }

    private static func vector(_ values: [Float]) -> SIMD3<Float> {
        SIMD3(values[0], values[1], values[2])
    }

    private static func matrix(_ values: [Float]) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4(values[0], values[1], values[2], values[3]),
            SIMD4(values[4], values[5], values[6], values[7]),
            SIMD4(values[8], values[9], values[10], values[11]),
            SIMD4(values[12], values[13], values[14], values[15])))
    }

    private static func geometry(_ mesh: Model.Mesh, material: SCNMaterial) -> SCNGeometry {
        let count = mesh.positions.count / 3
        let positions = (0..<count).map {
            SCNVector3(CGFloat(mesh.positions[$0 * 3]), CGFloat(mesh.positions[$0 * 3 + 1]), CGFloat(mesh.positions[$0 * 3 + 2]))
        }
        let normals = (0..<count).map {
            SCNVector3(CGFloat(mesh.normals[$0 * 3]), CGFloat(mesh.normals[$0 * 3 + 1]), CGFloat(mesh.normals[$0 * 3 + 2]))
        }
        let element = SCNGeometryElement(indices: (0..<UInt32(count)).map { $0 }, primitiveType: .triangles)
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: positions),
                                             SCNGeometrySource(normals: normals)],
                                   elements: [element])
        geometry.materials = [material]
        return geometry
    }
}
