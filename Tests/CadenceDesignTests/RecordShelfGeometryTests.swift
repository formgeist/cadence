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

    @Test("A shelf laid out at no size still finds its places")
    func zeroSize() {
        let empty = RecordShelfGeometry(size: .zero)
        #expect(empty.pitch > 0)
        #expect(empty.centeredIndex(at: 120, count: 10) >= 0)
        #expect(empty.angle(of: 3, offset: 0).isFinite)
        _ = empty.visibleRange(offset: 0, count: 10)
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
    /// A Mac window, and a phone held upright with bigger records.
    /// Each fanned from spines only to almost flat.
    static let shelves = [0.0, 0.5, 1.0].flatMap { spread in
        [RecordShelfGeometry(size: CGSize(width: 1064, height: 678), spread: spread),
         RecordShelfGeometry(size: CGSize(width: 402, height: 524), coverShare: 0.86, spread: spread)]
    }

    @Test("A turned cover contains its own middle", arguments: [-0.9, -0.3, -0.05, 0.05, 0.3, 0.9])
    func coverContainsMiddle(angle: Double) {
        let quad = geometry.cover(angle: angle)
        let middle = CGPoint(
            x: (quad.topLeft.x + quad.topRight.x + quad.bottomRight.x + quad.bottomLeft.x) / 4,
            y: (quad.topLeft.y + quad.topRight.y + quad.bottomRight.y + quad.bottomLeft.y) / 4)
        #expect(quad.contains(middle), "\(quad)")
    }

    @Test("An opened record turns its cover flat to you, inside the shelf",
          arguments: shelves, [-1.2, -0.5, 0.0, 0.4, 1.2])
    func opensFlat(geometry: RecordShelfGeometry, angle: Double) {
        let opened = geometry.cover(geometry.pose(angle: angle, reveal: 1))
        let width = opened.maxX - opened.minX
        let height = opened.bottomLeft.y - opened.topLeft.y
        #expect(abs(width - height) < 1, "\(opened)")
        #expect(abs(opened.topLeft.y - opened.topRight.y) < 1)
        #expect(opened.minX >= 0 && opened.maxX <= geometry.size.width)
    }

    @Test("The records beside an opened one stand clear of it all through its swing",
          arguments: shelves, [-1.0, -0.4, -0.05, 0.0, 0.3, 0.9])
    func neighboursClear(geometry: RecordShelfGeometry, angle: Double) {
        let step = Double(geometry.pitch / geometry.radius)
        for reveal in stride(from: 0.0, through: 1.0, by: 0.05) {
            let pose = geometry.pose(angle: angle, reveal: reveal)
            let opened = geometry.cover(pose).xs + geometry.spine(pose).xs
            for side in [-1.0, 1.0] {
                let shift = geometry.parting(of: 5 + Int(side), from: 5, openedAngle: angle)
                for k in 1...4 {
                    let at = angle + side * Double(k) * step + shift
                    guard abs(at) <= geometry.maxAngle else { continue }
                    let neighbour = geometry.pose(angle: at, fold: 1)
                    let xs = geometry.cover(neighbour).xs + geometry.spine(neighbour).xs
                    if side > 0 { #expect(xs.min()! >= opened.max()!, "\(angle) +\(k) at \(reveal)") }
                    else { #expect(xs.max()! <= opened.min()!, "\(angle) -\(k) at \(reveal)") }
                }
            }
        }
        #expect(geometry.parting(of: 5, from: 5, openedAngle: angle) == 0)
    }

    @Test("Records at rest never pass through one another, wherever the shelf stops",
          arguments: [(1064.0, 678.0, 0.62), (1200.0, 678.0, 0.62), (800.0, 678.0, 0.62), (402.0, 524.0, 0.86)] as [(Double, Double, Double)],
          [0.0, 0.25, 0.5, 0.6, 0.75, 0.9, 1.0])
    func restingApart(shelf: (Double, Double, Double), spread: Double) {
        let (width, height, share) = shelf
        let geometry = RecordShelfGeometry(size: CGSize(width: width, height: height),
                                           coverShare: share, spread: spread)
        let r = Double(geometry.radius), c = Double(geometry.coverSize)
        // Seen from above: each record a line from its spine back along its cover.
        func segment(_ angle: Double) -> (CGPoint, CGPoint) {
            let turn = geometry.turn(at: angle)
            let spine = CGPoint(x: r * sin(angle) + Double(geometry.restingSlide(turn: turn)),
                                y: r * cos(angle) - r + Double(geometry.restingPull(turn: turn)))
            return (spine, CGPoint(x: spine.x - c * sin(turn), y: spine.y - c * cos(turn)))
        }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        func intersect(_ p: (CGPoint, CGPoint), _ q: (CGPoint, CGPoint)) -> Bool {
            let d1 = cross(q.0, q.1, p.0), d2 = cross(q.0, q.1, p.1)
            let d3 = cross(p.0, p.1, q.0), d4 = cross(p.0, p.1, q.1)
            return d1 * d2 < 0 && d3 * d4 < 0
        }
        for fraction in stride(from: 0.0, to: 1.0, by: 0.05) {
            let angles = (-12...12).map { (Double($0) - fraction) * Double(geometry.pitch) / r }
                .filter { abs($0) <= geometry.maxAngle }
            let lines = angles.map(segment)
            for i in lines.indices {
                for j in lines.indices where j > i {
                    // Fanned part way wide, the record swinging through the
                    // middle comes forward over its neighbours as it turns;
                    // drawn in front, as it is, it may pass them in depth.
                    let swinging = { (angle: Double) in
                        geometry.wide > 0 && abs(angle) < Double(geometry.pitch) / r * (1 - geometry.wide)
                    }
                    guard !swinging(angles[i]), !swinging(angles[j]) else { continue }
                    // And the two either side of the middle meet at their
                    // far edges, like an open book's pages, a little past.
                    let partWide = geometry.wide > 0 && geometry.wide < 1
                    if partWide && (angles[i] < 0) != (angles[j] < 0) { continue }
                    #expect(!intersect(lines[i], lines[j]), "\(angles[i]) and \(angles[j])")
                }
                // Nor reaches across the middle into the covers turned the
                // other way; fanned wide they are centred on their places,
                // and those either side of the middle reach across it.
                if geometry.wide == 0 {
                    if angles[i] > 0 { #expect(lines[i].1.x >= 0) }
                    if angles[i] < 0 { #expect(lines[i].1.x <= 0) }
                }
            }
        }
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

@Suite("Record shelf spread")
struct RecordShelfSpreadTests {
    let size = CGSize(width: 1064, height: 678)

    @Test("Pinched all the way in, every record stands spine-on")
    func spinesOnly() {
        let geometry = RecordShelfGeometry(size: size, spread: 0)
        for k in -6...6 {
            #expect(geometry.turn(at: Double(k) * Double(geometry.pitch / geometry.radius)) == 0)
        }
    }

    @Test("The default is the bin as it was")
    func defaultIsBin() {
        let geometry = RecordShelfGeometry(size: size)
        #expect(geometry.pitch == (geometry.coverSize * 0.24).rounded())
        #expect(geometry.openTurn == 0.28 && geometry.driftTurn == 0.35 && geometry.farSpread == 0.35)
    }

    @Test("Spread wider, the records stand further apart and turn further")
    func widerTurnsFurther() {
        let spreads = stride(from: 0.0, through: 1.0, by: 0.1).map { RecordShelfGeometry(size: size, spread: $0) }
        for (a, b) in zip(spreads, spreads.dropFirst()) {
            #expect(b.pitch >= a.pitch)
            let first = { (g: RecordShelfGeometry) in g.turn(at: Double(g.pitch / g.radius)) }
            #expect(first(b) >= first(a))
        }
        let widest = spreads.last!
        // Almost flat: well past half way from spine-on.
        #expect(widest.turn(at: Double(widest.pitch / widest.radius)) > 1.0)
    }
}
