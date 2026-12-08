import Testing
import SwiftUI
import CadenceDesign

@Suite("Record shelf geometry")
struct RecordShelfGeometryTests {
    let geometry = RecordShelfGeometry(size: CGSize(width: 1200, height: 700))

    /// Where `ProjectionTransform` sends a point, the way SwiftUI applies it:
    /// a row vector times the matrix, then divided by w.
    private func apply(_ t: ProjectionTransform, _ p: CGPoint) -> CGPoint {
        let w = p.x * t.m13 + p.y * t.m23 + t.m33
        return CGPoint(x: (p.x * t.m11 + p.y * t.m21 + t.m31) / w,
                       y: (p.x * t.m12 + p.y * t.m22 + t.m32) / w)
    }

    private func close(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01
    }

    @Test("The transform puts a view's corners on the quad's", arguments: [-1.1, -0.4, 0.3, 1.2])
    func transformHitsCorners(angle: Double) {
        let size = CGSize(width: geometry.coverSize, height: geometry.coverSize)
        let quad = geometry.cover(angle: angle)
        let t = quad.transform(from: size)
        #expect(close(apply(t, .zero), quad.topLeft))
        #expect(close(apply(t, CGPoint(x: size.width, y: 0)), quad.topRight))
        #expect(close(apply(t, CGPoint(x: size.width, y: size.height)), quad.bottomRight))
        #expect(close(apply(t, CGPoint(x: 0, y: size.height)), quad.bottomLeft))
    }

    @Test("The middle record shows its spine square on, centred")
    func middleSpine() {
        let spine = geometry.spine(angle: 0)
        #expect(abs((spine.topLeft.x + spine.topRight.x) / 2 - 600) < 0.01)
        #expect(abs(spine.topRight.x - spine.topLeft.x - geometry.thickness) < 0.01)
    }

    @Test("Covers turn toward the middle and shrink with distance")
    func coversFaceTheMiddle() {
        let left = geometry.cover(angle: -0.6), right = geometry.cover(angle: 0.6)
        // Spine edge outermost on both sides.
        #expect(left.topLeft.x < left.topRight.x)
        #expect(right.topLeft.x < right.topRight.x)
        #expect(left.topLeft.x < 600 && right.topRight.x > 600)
        // The far edge of a turned cover is shorter than its spine edge.
        #expect(left.bottomRight.y - left.topRight.y < left.bottomLeft.y - left.topLeft.y)
    }

    @Test("Scrolling one pitch moves the middle on by one record")
    func centering() {
        #expect(geometry.centeredIndex(at: geometry.offset(centering: 7), count: 20) == 7)
        #expect(geometry.angle(of: 7, offset: geometry.offset(centering: 7)) == 0)
        #expect(geometry.visibleRange(offset: 0, count: 20).contains(0))
        #expect(geometry.centeredIndex(at: -500, count: 20) == 0)
    }

    @Test("A point inside a quad is inside, and one outside is not")
    func containment() {
        let quad = geometry.spine(angle: 0)
        let middle = CGPoint(x: (quad.topLeft.x + quad.bottomRight.x) / 2,
                             y: (quad.topLeft.y + quad.bottomRight.y) / 2)
        #expect(quad.contains(middle))
        #expect(!quad.contains(CGPoint(x: middle.x + 200, y: middle.y)))
    }
}

@Suite("Record shelf hit testing")
struct RecordShelfHitTests {
    let geometry = RecordShelfGeometry(size: CGSize(width: 1064, height: 678))

    @Test("A turned cover contains its own middle", arguments: [-0.9, -0.3, -0.05, 0.05, 0.3, 0.9])
    func coverContainsMiddle(angle: Double) {
        let quad = geometry.cover(angle: angle)
        let middle = CGPoint(
            x: (quad.topLeft.x + quad.topRight.x + quad.bottomRight.x + quad.bottomLeft.x) / 4,
            y: (quad.topLeft.y + quad.topRight.y + quad.bottomRight.y + quad.bottomLeft.y) / 4)
        #expect(quad.contains(middle), "\(quad)")
    }

    @Test("An opened record turns its cover flat to you, inside the shelf",
          arguments: [-1.2, -0.5, 0.0, 0.4, 1.2])
    func opensFlat(angle: Double) {
        let opened = geometry.cover(geometry.pose(angle: angle, reveal: 1))
        let width = opened.maxX - opened.minX
        let height = opened.bottomLeft.y - opened.topLeft.y
        #expect(abs(width - height) < 1, "\(opened)")
        #expect(abs(opened.topLeft.y - opened.topRight.y) < 1)
        #expect(opened.minX >= 0 && opened.maxX <= geometry.size.width)
    }

    @Test("The records beside an opened one stand clear of its cover",
          arguments: [-1.0, -0.4, -0.05, 0.0, 0.3, 0.9])
    func neighboursClear(angle: Double) {
        let opened = geometry.cover(geometry.pose(angle: angle, reveal: 1))
        let step = Double(geometry.pitch / geometry.radius)
        for (index, side) in [(4, -1.0), (6, 1.0)] {
            let shift = geometry.parting(of: index, from: 5, openedAngle: angle)
            let at = angle + side * step + shift
            guard abs(at) <= geometry.maxAngle else { continue }
            let pose = geometry.pose(angle: at, fold: 1)
            let xs = geometry.cover(pose).xs + geometry.spine(pose).xs
            if side > 0 { #expect(xs.min()! >= opened.maxX, "right of \(angle)") }
            else { #expect(xs.max()! <= opened.minX, "left of \(angle)") }
        }
        #expect(geometry.parting(of: 5, from: 5, openedAngle: angle) == 0)
    }

    @Test("Tilt tips an opened cover without moving its centre far")
    func tilt() {
        let flat = geometry.cover(geometry.pose(angle: 0.2, reveal: 1))
        let tipped = geometry.cover(geometry.pose(angle: 0.2, reveal: 1, tilt: CGPoint(x: 1, y: 0)))
        #expect(flat != tipped)
        let centre = { (q: RecordShelfGeometry.Quad) in (q.minX + q.maxX) / 2 }
        #expect(abs(centre(flat) - centre(tipped)) < geometry.coverSize * 0.05)
    }
}
