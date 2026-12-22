#if !os(tvOS)
import SwiftUI

// MARK: - Geometry

/// Where each record on a `RecordShelf` sits, and how it is projected.
///
/// The records stand like cards on a drum seen from the front: each one a
/// thin slab pointing out from an upright axis behind the screen, its spine
/// on the outside. The record in the middle faces you spine-on; the ones to
/// either side turn their covers toward the middle and shrink as they recede
/// round the drum. Scrolling turns the drum.
///
/// Pure arithmetic, kept apart from the view so it can be tested and tuned
/// without drawing anything.
public struct RecordShelfGeometry: Equatable, Sendable {
    /// The viewport the shelf draws into.
    public var size: CGSize
    /// Scroll distance from one record to the next. At the middle of the
    /// shelf the spines move exactly this far, so a drag tracks the finger.
    public var pitch: CGFloat
    /// Cover edge. Records are square, so this is both how tall a slab is
    /// and how far it reaches in toward the axis.
    public var coverSize: CGFloat
    /// How thick a slab is: the width of its spine.
    public var thickness: CGFloat
    /// Radius of the drum the spines sit on.
    public var radius: CGFloat
    /// Distance from the eye to the front of the drum. Smaller is more
    /// dramatic perspective.
    public var eyeDistance: CGFloat
    /// Records further round the drum than this are not drawn.
    public var maxAngle: Double
    /// How far a record swings open as it leaves the middle: the one in
    /// the middle stands spine-on, and its neighbours open by this much
    /// within a record, as when flipping through a bin.
    public var openTurn: Double
    /// How much more a record turns as it goes further round the drum, so
    /// the covers at the edges still show.
    public var driftTurn: Double

    /// `coverShare` is the most of the shelf's width a cover may take. On a
    /// phone the width runs out first: at the default an opened cover
    /// leaves a little of the shelf showing either side, and a larger share
    /// makes bigger records and fewer of them in view.
    ///
    /// `spread` is how far the records fan open, 0 to 1: at 0 they stand
    /// spine-on, packed tight, so only the spines show; at the default, half
    /// way, they open a little as in a bin; at 1 they stand further apart and
    /// turn almost flat to you, to flip through the covers.
    public init(size: CGSize, coverShare: CGFloat = 0.62,
                spread: Double = RecordShelfGeometry.defaultSpread) {
        self.size = size
        self.spread = min(max(spread, 0), 1)
        // Never nothing: a view is laid out at zero size for a moment, as
        // while the screen turns, and every place on the shelf divides by
        // the pitch.
        // As tall as the shelf allows, less room under it for the section
        // strip and over it for an opened cover standing a little proud.
        let tallest = min(size.height * 0.8, size.height - 120)
        coverSize = max(min(tallest, size.width * coverShare, 420), 16)
        // Thick enough for an artist and title to read at a glance.
        thickness = max((coverSize * 0.09).rounded(), 1)
        let fan = Self.fan(self.spread)
        pitch = max((coverSize * fan.pitch).rounded(), 1)
        radius = max(size.width * 0.52, coverSize * 1.5)
        eyeDistance = radius * 2.6
        maxAngle = .pi * 0.47
        openTurn = fan.openTurn
        driftTurn = fan.driftTurn
        farSpread = fan.farSpread
    }

    /// How far the records fan open, 0 to 1.
    public var spread: Double
    /// The bin as it first shows.
    public static let defaultSpread = 0.5

    /// Whether any cover at rest turns far enough from edge on to be seen.
    public var showsCovers: Bool { openTurn > 0.02 || wide > 0 }

    /// How far past the bin the records are fanned, 0 to 1. Fanned past
    /// it, they turn about the middles of their covers rather than their
    /// spines, toward lying flat side by side: the one in the middle flat
    /// to you, the rest turned a little further the further out they are.
    public var wide: Double {
        min(max((spread - Self.defaultSpread) / (1 - Self.defaultSpread), 0), 1)
    }

    /// Whether the record in the middle lies all the way flat to you, as
    /// it does once the shelf is fanned some way past the bin: where its
    /// Play button and caption show in full.
    public var middleLiesFlat: Bool { wide >= 0.4 }

    /// How far round from flat the records fanned all the way turn, per
    /// radian round the drum.
    public var flowFall: Double { 0.35 }

    /// How much the record at `angle` is the one in the middle, fanned
    /// past the bin: 1 in the middle, easing to 0 a record away, and to 0
    /// as the shelf closes back to the bin.
    public func middleness(at angle: Double) -> Double {
        guard wide > 0 else { return 0 }
        let firstRecord = Double(pitch / radius)
        // Eased in over the first part of fanning past the bin, so the
        // record in the middle opens out gradually rather than jumping flat.
        let t = min(wide / 0.4, 1)
        let ease = t * t * (3 - 2 * t)
        return (1 - sin(min(abs(angle) / firstRecord, 1) * .pi / 2)) * ease
    }

    /// How far sideways the record at `angle`, standing at `turn`, moves so
    /// that fanned wide it turns about its cover's middle: its cover
    /// centred on its place in the shelf. The one in the middle is centred
    /// all the way, so it crosses the middle flat, its spine changing
    /// sides behind it, rather than swinging round.
    public func restingSlide(turn: Double, angle: Double) -> CGFloat {
        let middle = middleness(at: angle)
        return coverSize / 2 * CGFloat(sin(turn)) * CGFloat(wide + (1 - wide) * middle)
    }

    /// How far toward you the record at `angle`, standing at `turn`, comes
    /// fanned wide: as far as its cover reaches back, and the one in the
    /// middle a little more, so it stands in front of those beside it.
    public func restingPull(turn: Double, angle: Double) -> CGFloat {
        // In between, the records beside it stand deeper and come forward
        // further, and the one in the middle further still.
        let middle = middleness(at: angle)
        // Where an opened cover would stand further back than usual, to
        // keep within the shelf's width, the whole fanned row goes back
        // with it, so the one in the middle stays the largest.
        let back = (coverSize * 0.12 - openDepth) * CGFloat(wide)
        return coverSize * CGFloat(cos(turn) * wide * (1 - middle)
                                   + (0.12 + 2 * wide * (1 - wide)) * middle) - back
    }

    /// The shelf at `spread`, from three settings: spines only, the bin,
    /// and covers almost flat, with the shelf eased between them.
    static func fan(_ spread: Double)
        -> (pitch: CGFloat, openTurn: Double, driftTurn: Double, farSpread: CGFloat) {
        typealias Fan = (pitch: Double, openTurn: Double, driftTurn: Double, farSpread: Double)
        // Spines only: a spine and a hair, none turned.
        let spines: Fan = (0.12, 0, 0, 0.35)
        let bin: Fan = (0.27, 0.28, 0.35, 0.35)
        // Fanned wide the records turn about their covers' middles, not
        // their spines (see `wide`): a cover and a little apart, so they
        // lie side by side, none behind the next.
        let flat: Fan = (1.04, 0.28, 0.35, 0.35)
        let (from, to, t) = spread < 0.5 ? (spines, bin, spread / 0.5) : (bin, flat, (spread - 0.5) / 0.5)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return (CGFloat(mix(from.pitch, to.pitch)), mix(from.openTurn, to.openTurn),
                mix(from.driftTurn, to.driftTurn), CGFloat(mix(from.farSpread, to.farSpread)))
    }

    /// How far a record under the pointer swings open to show its cover.
    /// Room kept clear around an opened cover, and between it and the
    /// edges of the shelf.
    public var revealMargin: CGFloat { coverSize * 0.05 }
    /// How far an opened cover tips toward the pointer at its edge.
    public var tiltAngle: Double = 0.14
    /// The most of the shelf's width an opened cover takes.
    public var openShare: CGFloat { 0.84 }

    /// Room under an open cover for its caption: title, artist and year.
    public static let captionRoom: CGFloat = 82

    /// How far down the shelf the records' middle stands: halfway, or
    /// higher where an open cover would leave too little room under it
    /// for the caption, though never so high the cover meets the top.
    public var horizon: CGFloat {
        let middle = size.height / 2
        let opened = coverSize * eyeDistance / max(eyeDistance - openDepth, 1) / 2
        let short = Self.captionRoom - (middle - opened)
        return middle - min(max(short, 0), max(middle - opened - 8, 0))
    }

    /// How far in front of the screen plane an opened cover stands: a
    /// little, so it draws a little larger than the records in the bin,
    /// but behind it where a record already as wide as the shelf allows
    /// would otherwise open wider than `openShare` of it.
    public var openDepth: CGFloat {
        let widest = size.width * openShare
        guard coverSize > 0, widest > 0 else { return 0 }
        return min(coverSize * 0.12, eyeDistance * (1 - coverSize / widest))
    }

    /// Where one record stands and how it is turned. `reveal` runs from 0,
    /// standing in the bin, to 1, pulled out to the front and turned to
    /// face you flat.
    public struct Pose: Equatable, Sendable {
        public var angle: Double
        public var turn: Double
        /// Toward you, from the drum.
        public var pull: CGFloat
        public var lift: CGFloat
        /// Sideways, to centre an opened cover on its place in the shelf.
        public var slide: CGFloat
        /// An opened cover's tip toward the pointer, about its own centre:
        /// left and right, then up and down.
        public var yaw: Double
        public var pitch: Double
    }

    /// `tilt` is where the pointer is over an opened cover, -1 to 1 across
    /// and down; it tips the cover a little toward it.
    public func pose(angle: Double, reveal: Double = 0, tilt: CGPoint = .zero,
                     fold: Double = 0) -> Pose {
        // Beside an opened record the others close up toward spine-on, as
        // records in a bin do when you pull one forward, so they take less
        // room and need part less far to clear it.
        let resting = turn(at: angle) * (1 - foldAmount * fold)
        let r = CGFloat(reveal)
        // Flat on to you, the cover still on the side it faced.
        let side: CGFloat = angle < 0 ? -1 : 1
        let flat = Double(side) * .pi / 2
        let spineX = radius * CGFloat(sin(angle))
        let spineZ = radius * CGFloat(cos(angle)) - radius
        // Turned flat about its spine, the cover's centre sits half a cover
        // to one side; bring it back over the record's place, but keep the
        // whole cover inside the shelf.
        let flatCentre = spineX - side * coverSize / 2
        // Opened, the cover stands a little in front of the screen plane and
        // so draws a little larger; measure the reach at that scale.
        let front = eyeDistance / (eyeDistance - openDepth)
        let reach = max((size.width / 2 - revealMargin) / front - coverSize / 2, 0)
        let wanted = min(max(spineX, -reach), reach)
        let restingSlide = restingSlide(turn: resting, angle: angle)
        let restingPull = restingPull(turn: resting, angle: angle)
        return Pose(angle: angle,
                    turn: resting + (flat - resting) * reveal,
                    // To the same depth wherever it stood, a little in front
                    // of the drum, so every opened cover is the same size.
                    pull: restingPull * (1 - r) + (-spineZ + openDepth) * r,
                    lift: coverSize * 0.03 * r,
                    slide: restingSlide * (1 - r) + (wanted - flatCentre) * r,
                    yaw: Double(tilt.x) * tiltAngle * reveal,
                    pitch: -Double(tilt.y) * tiltAngle * 0.8 * reveal)
    }

    /// How far round the drum a record beside an opened one moves, so its
    /// cover lies clear: every record on a side moves as far as the nearest
    /// one has to, keeping the bin's own spacing beyond it.
    public func parting(of index: Int, from opened: Int, openedAngle: Double) -> Double {
        guard index != opened else { return 0 }
        let side: Double = index > opened ? 1 : -1
        return side * clearance(openedAngle: openedAngle, side: side)
    }

    /// The least turn of the drum that takes the records beside an opened
    /// one, on `side`, clear of its cover at every stage of its swing open,
    /// so it can swing out without passing over or through any of them.
    func clearance(openedAngle: Double, side: Double) -> Double {
        let swing = stride(from: 0.0, through: 1.0, by: 0.125).flatMap { reveal in
            let p = pose(angle: openedAngle, reveal: reveal)
            return cover(p).xs + spine(p).xs
        }
        let edge = side > 0 ? swing.max()! + revealMargin : swing.min()! - revealMargin
        let step = Double(pitch / radius)
        func clear(_ shift: Double) -> Bool {
            // The nearest few: the further ones stand further off, but
            // their covers reach back toward the middle behind the nearer.
            for k in 1...4 {
                let angle = openedAngle + side * (Double(k) * step + shift)
                guard abs(angle) <= maxAngle + 0.1 else { break }
                let p = pose(angle: angle, fold: 1)
                let xs = cover(p).xs + spine(p).xs
                if side > 0 ? xs.min()! < edge : xs.max()! > edge { return false }
            }
            return true
        }
        let neighbour = openedAngle + side * step
        if clear(0) { return 0 }
        // Far enough round to be out of sight, at most.
        var low = 0.0, high = max(maxAngle + 0.2 - side * neighbour, 0.05)
        guard clear(high) else { return high }
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if clear(middle) { high = middle } else { low = middle }
        }
        return high
    }

    /// How far apart the back edges of the covers stay, as a share of the
    /// spacing of their spines.
    public var farSpread: CGFloat

    /// How much of their turn the records beside an opened one give up.
    public var foldAmount: Double { 0.7 }

    /// How far the record standing `angle` round the drum is turned from
    /// facing you spine-on.
    public func turn(at angle: Double) -> Double {
        // Opens within the first record's worth of angle, eased so it
        // settles rather than stopping dead.
        let firstRecord = Double(pitch / radius)
        let opening = sin(min(abs(angle) / firstRecord, 1) * .pi / 2)
        var magnitude = openTurn * opening + driftTurn * abs(angle)
        // Never so far that the cover's far edge passes its neighbours': the
        // far edges keep a share of the spines' own spacing, in the same
        // order, so no record cuts through the next or across the middle.
        // Near the middle the records open only as far as that allows.
        let room = (1 - farSpread) * radius * CGFloat(sin(abs(angle))) / coverSize
        magnitude = min(magnitude, asin(Double(min(max(room, 0), 1))))
        // Fanned wide, toward flat: flat in the middle, a little less so
        // further out. A record crossing the middle still swings through
        // spine-on, in less of the way the wider the fan; all the way, it
        // is flat on both sides and centred on its place either way.
        // The record crossing the middle passes through flat, never
        // spine-on: angled one way, flat, angled the other.
        if wide > 0 {
            let flow = max(.pi / 2 - flowFall * abs(angle), 0.6)
            let far = magnitude * (1 - wide) + flow * wide
            let middle = middleness(at: angle)
            magnitude = .pi / 2 * middle + far * (1 - middle)
        }
        return angle < 0 ? -magnitude : magnitude
    }

    /// The scroll offset at which record `index` stands in the middle.
    public func offset(centering index: Int) -> CGFloat { CGFloat(index) * pitch }

    /// The record nearest the middle at `offset`.
    public func centeredIndex(at offset: CGFloat, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(Int((offset / pitch).rounded()), 0), count - 1)
    }

    /// How far round the drum record `index` stands, in radians: negative
    /// to the left of the middle, positive to the right.
    public func angle(of index: Int, offset: CGFloat) -> Double {
        Double((CGFloat(index) * pitch - offset) / radius)
    }

    /// The records worth drawing at `offset`, middle outward is not implied.
    public func visibleRange(offset: CGFloat, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let reach = CGFloat(maxAngle) * radius / pitch
        let center = offset / pitch
        let lower = max(Int((center - reach).rounded(.down)), 0)
        let upper = min(Int((center + reach).rounded(.up)) + 1, count)
        return lower < upper ? lower..<upper : 0..<0
    }

    /// One point of a record in `pose`: `inward` from its spine toward the
    /// axis, `across` its thickness and `y` up from the middle, projected
    /// onto the screen. The spine sits on the drum, or pulled out in front
    /// of it; the record is turned about its spine.
    func project(_ pose: Pose, inward: CGFloat, across: CGFloat, y: CGFloat) -> CGPoint {
        let spineX = radius * CGFloat(sin(pose.angle)) + pose.slide
        // The front of the drum is the screen plane, z = 0; everything else
        // is behind it.
        let spineZ = radius * CGFloat(cos(pose.angle)) - radius + pose.pull
        let sine = CGFloat(sin(pose.turn)), cosine = CGFloat(cos(pose.turn))
        var x = spineX - inward * sine + across * cosine
        var z = spineZ - inward * cosine - across * sine
        var y = y
        if pose.yaw != 0 || pose.pitch != 0 {
            // Tipped about the cover's own centre.
            let centreX = spineX - coverSize / 2 * sine
            let centreZ = spineZ - coverSize / 2 * cosine
            let (dx, dz) = (x - centreX, z - centreZ)
            let yawSine = CGFloat(sin(pose.yaw)), yawCosine = CGFloat(cos(pose.yaw))
            x = centreX + dx * yawCosine - dz * yawSine
            let turnedZ = dx * yawSine + dz * yawCosine
            let pitchSine = CGFloat(sin(pose.pitch)), pitchCosine = CGFloat(cos(pose.pitch))
            (y, z) = (y * pitchCosine - turnedZ * pitchSine,
                      centreZ + y * pitchSine + turnedZ * pitchCosine)
        }
        let scale = eyeDistance / (eyeDistance - z)
        return CGPoint(x: size.width / 2 + x * scale,
                       y: horizon - (y + pose.lift) * scale)
    }

    /// The four screen corners of a record's spine: top-left, top-right,
    /// bottom-right, bottom-left as you read it.
    public func spine(_ pose: Pose) -> Quad {
        let half = thickness / 2, top = coverSize / 2
        return Quad(
            project(pose, inward: 0, across: -half, y: top),
            project(pose, inward: 0, across: half, y: top),
            project(pose, inward: 0, across: half, y: -top),
            project(pose, inward: 0, across: -half, y: -top))
    }

    /// The four screen corners of the cover face that looks toward the
    /// middle of the shelf, ordered so the artwork reads the right way round
    /// on both sides.
    public func cover(_ pose: Pose) -> Quad {
        let top = coverSize / 2
        // Left of the middle the face on the drum's forward side looks at
        // you, and its spine edge is on the left; right of it, the other.
        let side: CGFloat = pose.angle < 0 ? thickness / 2 : -thickness / 2
        let (left, right): (CGFloat, CGFloat) = pose.angle < 0 ? (0, coverSize) : (coverSize, 0)
        return Quad(
            project(pose, inward: left, across: side, y: top),
            project(pose, inward: right, across: side, y: top),
            project(pose, inward: right, across: side, y: -top),
            project(pose, inward: left, across: side, y: -top))
    }

    public func spine(angle: Double) -> Quad { spine(pose(angle: angle)) }
    public func cover(angle: Double) -> Quad { cover(pose(angle: angle)) }

    /// Where the Play button sits on an opened cover: its lower-right
    /// corner, inset a little.
    public func playButton(on cover: Quad) -> CGRect {
        let size = min(max(coverSize * 0.16, 36), 52)
        let inset = coverSize * 0.05
        let bottom = max(cover.bottomLeft.y, cover.bottomRight.y)
        return CGRect(x: cover.maxX - inset - size, y: bottom - inset - size,
                      width: size, height: size)
    }

    /// Four corners on the screen, clockwise from the top left.
    public struct Quad: Equatable, Sendable {
        public var topLeft, topRight, bottomRight, bottomLeft: CGPoint

        public init(_ topLeft: CGPoint, _ topRight: CGPoint,
                    _ bottomRight: CGPoint, _ bottomLeft: CGPoint) {
            self.topLeft = topLeft
            self.topRight = topRight
            self.bottomRight = bottomRight
            self.bottomLeft = bottomLeft
        }

        public var xs: [CGFloat] { [topLeft.x, topRight.x, bottomRight.x, bottomLeft.x] }
        public var minX: CGFloat { xs.min()! }
        public var maxX: CGFloat { xs.max()! }

        /// Whether `point` lies inside. The quads are convex, so the point
        /// is inside when it is on the same side of every edge.
        public func contains(_ point: CGPoint) -> Bool {
            let corners = [topLeft, topRight, bottomRight, bottomLeft]
            var sign: CGFloat = 0
            for i in 0..<4 {
                let a = corners[i], b = corners[(i + 1) % 4]
                let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
                if cross == 0 { continue }
                if sign == 0 { sign = cross } else if (sign > 0) != (cross > 0) { return false }
            }
            return sign != 0
        }

        /// The projective transform that draws a `size` view, laid out at
        /// the origin, onto these corners. SwiftUI applies a
        /// `ProjectionTransform` to row vectors, so this is the transpose
        /// of the usual square-to-quad matrix (Heckbert, 1989), with the
        /// view's own size divided out first.
        public func transform(from size: CGSize) -> ProjectionTransform {
            let (x0, y0) = (topLeft.x, topLeft.y), (x1, y1) = (topRight.x, topRight.y)
            let (x2, y2) = (bottomRight.x, bottomRight.y), (x3, y3) = (bottomLeft.x, bottomLeft.y)
            let dx3 = x0 - x1 + x2 - x3, dy3 = y0 - y1 + y2 - y3
            var a, b, c, d, e, f, g, h: CGFloat
            if abs(dx3) < 1e-9 && abs(dy3) < 1e-9 {
                (a, b, c, d, e, f, g, h) = (x1 - x0, x3 - x0, x0, y1 - y0, y3 - y0, y0, 0, 0)
            } else {
                let dx1 = x1 - x2, dx2 = x3 - x2, dy1 = y1 - y2, dy2 = y3 - y2
                let det = dx1 * dy2 - dx2 * dy1
                g = (dx3 * dy2 - dx2 * dy3) / det
                h = (dx1 * dy3 - dx3 * dy1) / det
                a = x1 - x0 + g * x1
                b = x3 - x0 + h * x3
                c = x0
                d = y1 - y0 + g * y1
                e = y3 - y0 + h * y3
                f = y0
            }
            let w = max(size.width, 1), ht = max(size.height, 1)
            var t = ProjectionTransform()
            t.m11 = a / w;  t.m12 = d / w;  t.m13 = g / w
            t.m21 = b / ht; t.m22 = e / ht; t.m23 = h / ht
            t.m31 = c;      t.m32 = f;      t.m33 = 1
            return t
        }
    }
}

// MARK: - Spine

public enum RecordShelfDefaults {
    /// Touch screens have no hover, so a tap shows the cover first.
    #if os(iOS)
    public static let revealsOnTap = true
    #else
    public static let revealsOnTap = false
    #endif
}

/// What a record's spine says, and its colour.
public struct RecordSpine: Equatable, Sendable {
    public var title: String
    public var subtitle: String
    public var color: Color?
    /// Under the artist in the caption of an open record, not on the
    /// spine: a year.
    public var detail: String?

    public init(title: String, subtitle: String, detail: String? = nil, color: Color? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.color = color
        self.detail = detail
    }
}

// MARK: - Shelf

/// A library flipped through like a record bin: covers on a turning drum,
/// spines out, the one in the middle facing you. See `RecordShelfGeometry`.
///
/// Needs `onScrollGeometryChange` (macOS 15, iOS 18) to follow the scroll.
///
/// Scrolling is a real, invisible `ScrollView` of one empty slot per record,
/// so it gets the platform's momentum, trackpad and scroll-to for free. The
/// records are drawn over it from its offset, nearest the middle on top:
/// something a stack of rotated views inside the scroll view can't do,
/// since a stack always draws its later views over its earlier ones.
@available(macOS 15, iOS 18, *)
public struct RecordShelf<Item: Identifiable, Cover: View>: View {
    var items: [Item]
    var spine: (Item) -> RecordSpine
    /// A label floated over the first record of each run that shares it: a
    /// month for records by date added, a letter for A–Z.
    var section: (Item) -> String?
    var cover: (Item) -> Cover
    var open: (Item) -> Void
    /// Plays a record from its opened cover's Play button; no button when nil.
    var play: ((Item) -> Void)?
    var accessibilityLabel: (Item) -> String
    /// Called as the shelf nears its last record, to load more.
    var onReachEnd: (() -> Void)?
    /// Where there is no pointer to hover with: a tap swings a record open
    /// to show its cover, and a tap on the open cover opens the record.
    var revealsOnTap: Bool
    /// The most of the shelf's width a cover may take.
    var coverShare: CGFloat
    /// How far the records fan open, set by pinching: kept by the caller
    /// when given, else by the shelf for as long as it shows.
    var spreadBinding: Binding<Double>?
    /// Set to scroll a record to the middle; cleared once it is under way.
    @Binding var target: Item.ID?
    /// The record in the middle, kept up to date while scrolling and
    /// returned to when the shelf is built again, as after opening a record
    /// and coming back.
    @Binding var position: Item.ID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.recordShelfPreviewHover) private var previewHover
    @Environment(\.recordShelfTour) private var tour
    @State private var offset: CGFloat = 0
    /// The same offset, for the scroll view's own tap and hover handlers:
    /// SwiftUI keeps the content's closures from an earlier body, which
    /// still see the offset `@State` had then.
    @State private var live = LiveOffset()
    /// The record under the pointer, swung open to show its cover, and
    /// how far through opening or closing it is.
    @State private var motion = HoverMotion()
    /// Bumped once a hover has settled, so the timeline that draws its
    /// motion can stop.
    @State private var settled = 0
    /// While a tour plays: its own clock, stepped a frame at a time.
    @State private var tourTime: Double?
    /// Where the pointer is over the opened cover, -1 to 1 across and down.
    @State private var tilt: CGPoint = .zero
    @State private var ownSpread = RecordShelfGeometry.defaultSpread
    /// The spread a pinch started from, and where the middle stood then,
    /// in records: kept there all through the pinch.
    @State private var pinchStart: (spread: Double, place: Double)?
    /// Set once a pinch has snapped the shelf to or from fanned wide, so
    /// the rest of that pinch does nothing more.
    @State private var pinchSnapped = false
    @State private var spreading: Task<Void, Never>?
    /// The scroll view held still while a pinch or its jump runs: it reads
    /// two fingers moving apart as a drag too, and a quick pinch would
    /// otherwise fling the shelf on past the record it means to keep.
    @State private var scrollLocked = false
    @State private var scrollPosition = ScrollPosition()
    /// The run the section strip stood at when a drag on it began.
    @State private var stripStart: Int?
    /// The shelf has stood still a moment: fanned wide, the record in the
    /// middle then shows its Play button.
    @State private var atRest = true
    @FocusState private var isFocused: Bool

    public init(items: [Item],
                target: Binding<Item.ID?>,
                position: Binding<Item.ID?> = .constant(nil),
                spine: @escaping (Item) -> RecordSpine,
                section: @escaping (Item) -> String? = { _ in nil },
                accessibilityLabel: @escaping (Item) -> String,
                open: @escaping (Item) -> Void,
                play: ((Item) -> Void)? = nil,
                revealsOnTap: Bool = RecordShelfDefaults.revealsOnTap,
                coverShare: CGFloat = 0.62,
                spread: Binding<Double>? = nil,
                onReachEnd: (() -> Void)? = nil,
                @ViewBuilder cover: @escaping (Item) -> Cover) {
        self.revealsOnTap = revealsOnTap
        self.coverShare = coverShare
        self.spreadBinding = spread
        self.onReachEnd = onReachEnd
        self.items = items
        self._target = target
        self._position = position
        self.spine = spine
        self.section = section
        self.accessibilityLabel = accessibilityLabel
        self.open = open
        self.play = play
        self.cover = cover
    }

    public var body: some View {
        GeometryReader { proxy in
            let geometry = RecordShelfGeometry(size: proxy.size, coverShare: coverShare,
                                               spread: spread)
            // For the scroll view's handlers, which keep an earlier body's.
            let _ = live.geometry = geometry
            ScrollViewReader { scroller in
                ZStack {
                    TimelineView(.animation(paused: isStill)) { context in
                        records(geometry, at: tourTime ?? context.date.timeIntervalSinceReferenceDate)
                    }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    scrollSurface(geometry)
                    sectionStrip(geometry, scroller)
                }
                .coordinateSpace(name: Self.space)
                .simultaneousGesture(pinch(geometry, scroller))
                .focusable()
                .focusEffectDisabled()
                .focused($isFocused)
                .onKeyPress(.leftArrow) { step(-1, geometry, scroller); return .handled }
                .onKeyPress(.rightArrow) { step(1, geometry, scroller); return .handled }
                .onKeyPress(.return) { openCentered(geometry); return .handled }
                .onKeyPress(.space) { openCentered(geometry); return .handled }
                .task {
                    // After the first layout: before it, the lazy stack has
                    // no slots to scroll to, and the scroll is dropped.
                    try? await Task.sleep(for: .milliseconds(50))
                    if let position, let index = items.firstIndex(where: { $0.id == position }) {
                        scroller.scrollTo(index, anchor: .center)
                    }
                    if let previewHover {
                        try? await Task.sleep(for: .milliseconds(100))
                        hover(geometry.centeredIndex(at: live.value, count: items.count) + previewHover)
                    }
                    if let tour { await play(tour, geometry) }
                }
                .onChange(of: geometry.centeredIndex(at: offset, count: items.count)) { _, index in
                    if items.indices.contains(index) { position = items[index].id }
                    if index >= items.count - 8 { onReachEnd?() }
                }
                .onChange(of: target) { _, _ in
                    guard let target, let index = items.firstIndex(where: { $0.id == target })
                    else { return }
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.9)) {
                        scroller.scrollTo(index, anchor: .center)
                    }
                    self.target = nil
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Album shelf")
                .accessibilityValue(centeredLabel(geometry))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { openCentered(geometry) }
                .accessibilityActions {
                    if let play, !items.isEmpty {
                        Button("Play") {
                            play(items[geometry.centeredIndex(at: offset, count: items.count)])
                        }
                    }
                }
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: step(1, geometry, scroller)
                    case .decrement: step(-1, geometry, scroller)
                    @unknown default: break
                    }
                }
            }
        }
        .clipped()
    }

    private static var space: String { "RecordShelf" }

    /// Between the bin and fanned wide only on the way from one to the
    /// other: a spread kept from before the shelf jumped reads as wide.
    private var spread: Double {
        let kept = spreadBinding?.wrappedValue ?? ownSpread
        let bin = RecordShelfGeometry.defaultSpread
        return spreading == nil && kept > bin && kept < 1 ? 1 : kept
    }

    // MARK: Pinching

    /// Pinching in closes the records up to their spines; spreading the
    /// fingers opens them out to the bin, and no further. Spread on past
    /// that and the shelf jumps to fanned wide, covers almost flat, as a
    /// pinch back in jumps it back to the bin. The record in the middle
    /// stays there.
    private func pinch(_ geometry: RecordShelfGeometry, _ scroller: ScrollViewProxy) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                guard let old = live.geometry, !items.isEmpty else { return }
                // A pinch that has only just begun was taken for a drag
                // until now: start from where the shelf stood before it.
                var from = live.value
                if let touched = live.touched, Date().timeIntervalSince(touched.time) < 0.4 {
                    from = touched.value
                }
                let start = pinchStart ?? (spread, min(max(Double(from / old.pitch), 0),
                                                       Double(items.count - 1)))
                if pinchStart == nil {
                    pinchStart = start
                    pinchSnapped = false
                    live.pinching = true
                    scrollLocked = true
                    hover(nil)
                }
                guard !pinchSnapped else { return }
                let bin = RecordShelfGeometry.defaultSpread
                // Twice as wide spreads 0.3 of the way.
                let moved = log2(Double(value.magnification)) * 0.3
                if start.spread > bin {
                    // Fanned wide: a firm enough pinch in jumps back.
                    if moved < -Self.snapReach {
                        pinchSnapped = true
                        animateSpread(to: bin, keeping: start.place, scroller)
                    }
                } else if start.spread + moved > bin + Self.snapReach {
                    pinchSnapped = true
                    animateSpread(to: 1, keeping: start.place, scroller)
                } else {
                    setSpread(min(max(start.spread + moved, 0), bin), keeping: start.place, scroller)
                }
            }
            .onEnded { _ in
                pinchStart = nil
                // The scroll view has caught up by now; it leads again.
                // Unless the shelf is still on its way to a snap; that
                // hands back when it lands.
                Task { @MainActor in if spreading == nil { releasePinch(scroller) } }
            }
    }

    /// Hands the shelf back to the scroll view, once the scroll view
    /// stands where the shelf does. A locked scroll view ignores
    /// `scrollTo`, so it is still where the pinch began: unlock it, bring
    /// it to the shelf, and only then let it lead, or the next drag would
    /// move the shelf to wherever the scroll view was left.
    private func releasePinch(_ scroller: ScrollViewProxy) {
        scrollLocked = false
        Task { @MainActor in
            for _ in 0..<10 {
                guard pinchStart == nil, spreading == nil else { return }
                guard let geometry = live.geometry,
                      abs(live.scrolled - offset) > 1 else { break }
                scroll(to: Double(offset / geometry.pitch), geometry, scroller)
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard pinchStart == nil, spreading == nil else { return }
            live.pinching = false
        }
    }

    /// How far past the bin, or back from fanned wide, a pinch goes before
    /// the shelf jumps.
    private static var snapReach: Double { 0.1 }

    /// Fans the records to `target` over a moment, through every spread in
    /// between, settling with the record nearest `place` square in the
    /// middle rather than part way to the next.
    private func animateSpread(to target: Double, keeping place: Double, _ scroller: ScrollViewProxy) {
        spreading?.cancel()
        let from = spread
        let landing = min(max(place.rounded(), 0), Double(max(items.count - 1, 0)))
        live.pinching = true
        spreading = Task { @MainActor in
            defer {
                spreading = nil
                if pinchStart == nil { releasePinch(scroller) }
            }
            let start = Date()
            let duration = 0.38
            while !Task.isCancelled {
                let t = min(Date().timeIntervalSince(start) / duration, 1)
                // Ease in and out.
                let eased = t * t * (3 - 2 * t)
                setSpread(from + (target - from) * eased,
                          keeping: place + (landing - place) * eased, scroller)
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    /// Fans the records to `next`, with record `place` still in the middle.
    private func setSpread(_ next: Double, keeping place: Double, _ scroller: ScrollViewProxy) {
        guard let old = live.geometry,
              next != spread || abs(CGFloat(place) * old.pitch - offset) > 0.5 else { return }
        let new = RecordShelfGeometry(size: old.size, coverShare: coverShare, spread: next)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let spreadBinding { spreadBinding.wrappedValue = next } else { ownSpread = next }
            live.geometry = new
            offset = CGFloat(place) * new.pitch
            live.value = offset
        }
        // Once the slots have their new width, or the scroll lands short.
        Task { @MainActor in scroll(to: place, new, scroller) }
    }

    /// Scrolls record `place` to the middle: the slot nearest, anchored
    /// off its centre by the rest.
    ///
    /// By offset, not by slot: a lazy stack places a slot it has not laid
    /// out yet by estimate, and a scroll to it lands wherever the estimate
    /// says once the slots change width.
    private func scroll(to place: Double, _ geometry: RecordShelfGeometry, _ scroller: ScrollViewProxy) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollPosition.scrollTo(x: CGFloat(place) * geometry.pitch - live.leadingInset)
        }
    }

    /// Marks the shelf moving at once, or still once it has kept still a
    /// moment, so a flick passing through does not flash the Play button.
    private func settle(_ still: Bool) {
        live.restGeneration &+= 1
        guard still else {
            live.atRest = false
            if atRest { withAnimation(.easeOut(duration: 0.12)) { atRest = false } }
            return
        }
        let generation = live.restGeneration
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard live.restGeneration == generation else { return }
            live.atRest = true
            withAnimation(.easeIn(duration: 0.25)) { atRest = true }
        }
    }

    /// Scrolls record `index` to the middle, leaving it open on the way.
    private func center(_ index: Int, _ geometry: RecordShelfGeometry) {
        guard abs(CGFloat(index) * geometry.pitch - live.value) > 0.5 else { return }
        live.centering = index
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            scrollPosition.scrollTo(x: CGFloat(index) * geometry.pitch - live.leadingInset)
        }
    }

    /// The clock hovers run on: the tour's while one plays, else real time.
    private func now() -> Double { tourTime ?? Date().timeIntervalSinceReferenceDate }

    private var isStill: Bool {
        _ = settled
        return tourTime != nil || motion.remaining(at: now()) <= 0
    }

    // MARK: Scrolling

    /// One empty slot per record, padded so the first and last can reach the
    /// middle. Lazy, so a library of thousands builds only a screenful.
    private func scrollSurface(_ geometry: RecordShelfGeometry) -> some View {
        let inset = max(geometry.size.width / 2 - geometry.pitch / 2, 0)
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { index in
                    Color.clear
                        .frame(width: geometry.pitch, height: geometry.size.height)
                        .id(index)
                }
            }
            .padding(.horizontal, inset)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .named(Self.space)) { location in
                isFocused = true
                let geometry = live.geometry ?? geometry
                if let play, let goal = live.motion.goal, items.indices.contains(goal),
                   live.motion.state(at: now()).progress > 0.9 {
                    let pose = geometry.pose(angle: geometry.angle(of: goal, offset: live.value), reveal: 1)
                    if geometry.playButton(on: geometry.cover(pose)).insetBy(dx: -8, dy: -8).contains(location) {
                        play(items[goal])
                        return
                    }
                }
                // Fanned wide and still, the middle record's own Play button.
                if let play, live.atRest, live.motion.goal == nil, geometry.middleLiesFlat, !items.isEmpty {
                    let middle = geometry.centeredIndex(at: live.value, count: items.count)
                    let pose = geometry.pose(angle: geometry.angle(of: middle, offset: live.value))
                    if geometry.playButton(on: geometry.cover(pose)).insetBy(dx: -8, dy: -8).contains(location) {
                        play(items[middle])
                        return
                    }
                }
                let index = index(at: location, geometry)
                if revealsOnTap && index != live.motion.goal {
                    hover(index)
                    // And brought to the middle, so it is plain which
                    // record is open: the scroll there keeps it open.
                    if let index { center(index, geometry) }
                } else if let index {
                    open(items[index])
                }
            }
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                switch phase {
                case .active(let location):
                    let geometry = live.geometry ?? geometry
                    hover(index(at: location, geometry))
                    follow(location, geometry)
                case .ended: hover(nil)
                }
            }
        }
        .scrollPosition($scrollPosition)
        .scrollTargetBehavior(RecordSnap(pitch: geometry.pitch, leadingInset: live.leadingInset,
                                         count: items.count,
                                         enabled: !scrollLocked && spreading == nil && tourTime == nil))
        .scrollDisabled(scrollLocked)
        .onScrollPhaseChange { _, phase in
            switch phase {
            case .tracking:
                settle(false)
                live.touched = (live.value, Date())
                // A finger on the shelf takes over from a tap's centring.
                live.centering = nil
            case .animating:
                settle(false)
                live.touched = nil
            case .idle:
                live.touched = nil
                live.centering = nil
                settle(true)
            case .interacting: settle(false)
            // A flick that has let go is no pinch: a pinch right after it
            // starts from wherever the shelf has got to.
            default:
                settle(false)
                live.touched = nil
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { scroll in
            live.leadingInset = scroll.contentInsets.leading
            return scroll.contentOffset.x + scroll.contentInsets.leading
        } action: { _, new in
            live.scrolled = new
            // Mid pinch the shelf sets where it is; the scroll view follows.
            guard !live.pinching else { return }
            offset = new
            live.value = new
            // A scroll moves the record out from under a still pointer; the
            // next move of the pointer picks up whatever is there now. Not
            // the scroll that brings a tapped record to the middle.
            if live.centering == nil { hover(nil) }
        }
    }

    /// Tips the opened cover toward the pointer as it moves across it.
    private func follow(_ location: CGPoint, _ geometry: RecordShelfGeometry) {
        guard let opened = live.motion.goal else { return }
        let angle = geometry.angle(of: opened, offset: live.value)
        let quad = geometry.cover(geometry.pose(angle: angle, reveal: 1))
        let top = min(quad.topLeft.y, quad.topRight.y)
        let bottom = max(quad.bottomLeft.y, quad.bottomRight.y)
        func unit(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            min(max((value - low) / max(high - low, 1) * 2 - 1, -1), 1)
        }
        let next = CGPoint(x: unit(location.x, quad.minX, quad.maxX),
                           y: unit(location.y, top, bottom))
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
            tilt = reduceMotion ? .zero : next
        }
    }

    private func hover(_ index: Int?) {
        guard index != live.motion.goal else { return }
        let time = now()
        var next = live.motion
        next.aim(at: index, time: time, quick: reduceMotion)
        live.motion = next
        motion = next
        guard tourTime == nil else { return }
        let wait = next.remaining(at: time)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait + 0.05))
            settled &+= 1
        }
    }

    // MARK: Tour

    /// Plays `tour` one frame at a time: sets the shelf exactly as it
    /// stands at that moment, lets it draw, and hands the frame over.
    private func play(_ tour: RecordShelfTour, _ geometry: RecordShelfGeometry) async {
        try? await Task.sleep(for: .milliseconds(300))
        let start = geometry.centeredIndex(at: live.value, count: items.count)
        let frames = Int(tour.duration * tour.fps)
        live.motion = HoverMotion()
        var previous = -1.0
        for frame in 0...frames {
            let time = Double(frame) / tour.fps
            let at = tour.offset(at: time)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                tourTime = time
                offset = geometry.offset(centering: start) + CGFloat(at) * geometry.pitch
                live.value = offset
                tilt = tour.tilt(at: time)
                for place in tour.hovers(after: previous, upTo: time) {
                    hover(place.map { start + $0 })
                }
            }
            previous = time
            await tour.frameReady(frame)
        }
        await tour.finished()
    }

    private func step(_ delta: Int, _ geometry: RecordShelfGeometry, _ scroller: ScrollViewProxy) {
        guard !items.isEmpty else { return }
        let next = min(max(geometry.centeredIndex(at: offset, count: items.count) + delta, 0),
                       items.count - 1)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            scroller.scrollTo(next, anchor: .center)
        }
    }

    private func openCentered(_ geometry: RecordShelfGeometry) {
        guard !items.isEmpty else { return }
        open(items[geometry.centeredIndex(at: offset, count: items.count)])
    }

    private func centeredLabel(_ geometry: RecordShelfGeometry) -> String {
        guard !items.isEmpty else { return "Empty" }
        return accessibilityLabel(items[geometry.centeredIndex(at: offset, count: items.count)])
    }

    /// The front-most record under `point`: an opened record first, then
    /// the one nearest the middle, the order they are drawn in.
    private func index(at point: CGPoint, _ geometry: RecordShelfGeometry) -> Int? {
        // Against the shelf as the hover will settle, not as it stands mid
        // motion: the pointer aims at where things are going.
        let hovered = live.motion.goal
        let layout = ShelfLayout(geometry, offset: live.value, opened: hovered, progress: 1)
        return geometry.visibleRange(offset: live.value, count: items.count)
            .map { index -> (Int, RecordShelfGeometry.Pose) in
                let (angle, reveal, fold) = layout.target(index, geometry, offset: live.value)
                return (index, geometry.pose(angle: angle, reveal: reveal, fold: fold))
            }
            .filter { abs($0.1.angle) <= geometry.maxAngle }
            .sorted { a, b in
                if (a.0 == hovered) != (b.0 == hovered) { return a.0 == hovered }
                return abs(a.1.angle) < abs(b.1.angle)
            }
            .first { _, pose in
                geometry.cover(pose).contains(point) || geometry.spine(pose).contains(point)
            }
            .map(\.0)
    }

    // MARK: Section strip

    /// The runs the records fall into, in order: each month or letter with
    /// the first record under it. Worked out again only when the records
    /// change, not on every frame of a scroll.
    private func sectionList() -> [(label: String, first: Int)] {
        let key: [AnyHashable] = [items.count, AnyHashable(items.first?.id),
                                  AnyHashable(items.last?.id),
                                  AnyHashable(items.isEmpty ? nil : items[items.count / 2].id),
                                  AnyHashable(items.first.flatMap(section))]
        if let cached = live.sections, cached.key == key { return cached.list }
        var list: [(label: String, first: Int)] = []
        for index in items.indices {
            guard let label = section(items[index]), list.last?.label != label else { continue }
            // A few short runs between two of one label, as an Æ and an Ø
            // sorted in among the A's: folded into them, so the strip shows
            // A once.
            if let back = list.suffix(4).dropLast().lastIndex(where: { $0.label == label }) {
                list.removeSubrange((back + 1)...)
                continue
            }
            list.append((label, index))
        }
        live.sections = (key, list)
        return list
    }

    /// Under the spines, the months or letters in a row, the middle
    /// record's in the centre. Drag along it to run through them, a record
    /// shelf's worth at a time, or tap one to jump to it. Gone once the
    /// records fan wide, where the middle record's name takes its place.
    @ViewBuilder
    private func sectionStrip(_ geometry: RecordShelfGeometry, _ scroller: ScrollViewProxy) -> some View {
        let list = sectionList()
        if list.count > 1, geometry.wide < 1 {
            let centered = geometry.centeredIndex(at: offset, count: items.count)
            let current = list.lastIndex { $0.first <= centered } ?? 0
            let longest = list.map(\.label.count).max() ?? 1
            let step = CGFloat(longest) * 11 + 24
            let edge = geometry.spine(angle: 0)
            let reach = Int(geometry.size.width / step / 2) + 1
            let shown = Array(max(current - reach, 0)...min(current + reach, list.count - 1))
            ZStack {
                ForEach(shown, id: \.self) { run in
                    let distance = CGFloat(run - current)
                    Text(list[run].label.uppercased())
                        .font(.system(size: run == current ? 17 : 14, weight: .bold,
                                      design: .monospaced))
                        .tracking(1)
                        .foregroundStyle(.white.opacity(
                            run == current ? 0.95 : max(0.5 - abs(distance) * 0.07, 0.12)))
                        .fixedSize()
                        .offset(x: distance * step)
                }
            }
            .frame(width: geometry.size.width, height: 44)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let start = stripStart ?? current
                        if stripStart == nil { stripStart = start }
                        // Dragged left, the later runs come to the middle.
                        let moved = Int((-value.translation.width / step).rounded())
                        if moved != 0 { jump(to: start + moved, list, from: current, geometry, scroller) }
                    }
                    .onEnded { value in
                        if abs(value.translation.width) < 6 {
                            let tapped = (value.location.x - geometry.size.width / 2) / step
                            jump(to: current + Int(tapped.rounded()), list, from: current, geometry, scroller)
                        }
                        stripStart = nil
                    }
            )
            .animation(.snappy(duration: 0.2), value: current)
            .sensoryFeedback(.selection, trigger: current)
            .position(x: geometry.size.width / 2,
                      y: max(edge.bottomLeft.y, edge.bottomRight.y) + 36)
            // Stepped aside for the open record's name.
            .opacity(motion.goal == nil ? 1 - geometry.wide : 0)
            .animation(.easeOut(duration: 0.2), value: motion.goal == nil)
            .allowsHitTesting(geometry.wide < 0.5)
            .accessibilityHidden(true)
        }
    }

    /// Brings the first record of run `run` to the middle.
    private func jump(to run: Int, _ list: [(label: String, first: Int)], from current: Int,
                      _ geometry: RecordShelfGeometry, _ scroller: ScrollViewProxy) {
        // Past the last run loaded: ask for more, and the drag carries on
        // into them once they come.
        if run >= list.count { onReachEnd?() }
        let run = min(max(run, 0), list.count - 1)
        guard run != current else { return }
        hover(nil)
        scroll(to: Double(list[run].first), geometry, scroller)
    }

    // MARK: Drawing

    private func records(_ geometry: RecordShelfGeometry, at time: Double) -> some View {
        let range = geometry.visibleRange(offset: offset, count: items.count)
        let (opened, progress) = motion.state(at: time)
        let layout = ShelfLayout(geometry, offset: offset, opened: opened, progress: progress)
        return ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(range), id: \.self) { index in
                let resting = geometry.angle(of: index, offset: offset)
                let (angle, reveal, fold) = layout.target(index, geometry, offset: offset)
                if abs(resting) <= geometry.maxAngle {
                    let item = items[index]
                    RecordFace(geometry: geometry, angle: angle, reveal: reveal, fold: fold,
                               tilt: index == layout.opened ? tilt : .zero,
                               spine: spine(item), cover: cover(item))
                        .zIndex(index == layout.opened && layout.swing > 0 ? 100 : -abs(resting))
                }
            }
            // An open record is named under its cover, in place of the
            // section strip, which steps aside while it is open.
            if let opened = layout.opened, items.indices.contains(opened), layout.swing > 0 {
                let (angle, reveal, fold) = layout.target(opened, geometry, offset: offset)
                let face = geometry.cover(geometry.pose(angle: angle, reveal: reveal, fold: fold))
                caption(spine(items[opened]))
                    .frame(width: max(face.maxX - face.minX, 0), height: Self.captionHeight, alignment: .top)
                    .position(x: (face.minX + face.maxX) / 2,
                              y: max(face.bottomLeft.y, face.bottomRight.y) + 12 + Self.captionHeight / 2)
                    .opacity(layout.swing)
                    .zIndex(10)
            }
            // Fanned wide the spines are out of sight, so the record in the
            // middle is named under it instead, unless one is open.
            if geometry.wide > 0, !items.isEmpty, layout.opened == nil {
                let middle = geometry.centeredIndex(at: offset, count: items.count)
                let face = geometry.cover(angle: 0)
                caption(spine(items[middle]))
                    .frame(width: max(face.topRight.x - face.topLeft.x, 0) + geometry.pitch * 0.5,
                           height: Self.captionHeight, alignment: .top)
                    .position(x: geometry.size.width / 2,
                              y: max(face.bottomLeft.y, face.bottomRight.y) + 12 + Self.captionHeight / 2)
                    .opacity(min(geometry.wide / 0.4, 1))
                    .zIndex(10)
            }
            // Fanned wide, the cover in the middle lies flat to you: once
            // the shelf stands still, its Play button comes in.
            if play != nil, layout.opened == nil, atRest, geometry.middleLiesFlat, !items.isEmpty {
                let middle = geometry.centeredIndex(at: offset, count: items.count)
                let rect = geometry.playButton(
                    on: geometry.cover(geometry.pose(angle: geometry.angle(of: middle, offset: offset))))
                playButton(size: rect.width)
                    .position(x: rect.midX, y: rect.midY)
                    .transition(.opacity)
                    .zIndex(200)
            }
            if play != nil, let opened = layout.opened, items.indices.contains(opened) {
                let (angle, reveal, fold) = layout.target(opened, geometry, offset: offset)
                let rect = geometry.playButton(
                    on: geometry.cover(geometry.pose(angle: angle, reveal: reveal, fold: fold)))
                playButton(size: rect.width)
                    .position(x: rect.midX, y: rect.midY)
                    .opacity(min(max((reveal - 0.75) / 0.25, 0), 1))
                    .zIndex(200)
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
    }

    /// Drawn only: taps on it are found by the scroll surface's tap.
    private func playButton(size: CGFloat) -> some View {
        ZStack {
            Circle().fill(Tokens.Palette.accent)
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: size * 0.04)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.35), radius: size * 0.25, y: size * 0.15)
    }


    /// Artist and title, for the record in the middle when fanned wide.
    /// Room for the caption's three lines under a cover.
    private static var captionHeight: CGFloat { RecordShelfGeometry.captionRoom - 12 }

    private func caption(_ spine: RecordSpine) -> some View {
        VStack(spacing: 3) {
            Text(spine.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
            Text(spine.subtitle)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.6))
            if let detail = spine.detail {
                Text(detail)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .lineLimit(1)
        .multilineTextAlignment(.center)
        .accessibilityHidden(true)
    }

}

/// One record: its cover and spine, each mapped onto where they stand.
/// Animatable, so a record swinging open or making room for a neighbour
/// moves through every pose in between rather than jumping.
@available(macOS 15, iOS 18, *)
private struct RecordFace<Cover: View>: View, @preconcurrency Animatable {
    var geometry: RecordShelfGeometry
    var angle: Double
    var reveal: Double
    var fold: Double
    var tilt: CGPoint
    var spine: RecordSpine
    var cover: Cover

    /// Only the tilt eases on its own; the rest is set every frame from
    /// the hover's clock, so no record drifts out of its place mid-move.
    var animatableData: CGPoint.AnimatableData {
        get { tilt.animatableData }
        set { tilt.animatableData = newValue }
    }

    var body: some View {
        let pose = geometry.pose(angle: angle, reveal: reveal, tilt: tilt, fold: fold)
        let coverSize = CGSize(width: geometry.coverSize, height: geometry.coverSize)
        let spineSize = CGSize(width: geometry.thickness, height: geometry.coverSize)
        let turn = abs(sin(pose.turn))

        // A face turned edge-on catches less light, and an opened one
        // catches it all; the far ones fade out into the dark instead of
        // stopping at a hard edge.
        let shade = (0.5 * (1 - turn) + 0.05 + 0.25 * abs(angle) / geometry.maxAngle)
            * (1 - reveal)
        let fade = max(0, min(1, (geometry.maxAngle - abs(angle)) / 0.25))

        ZStack(alignment: .topLeading) {
            // Closed up to their spines the covers stand edge on, out of
            // sight: only one being opened is worth drawing.
            if geometry.showsCovers || reveal > 0 {
                cover
                    .frame(width: coverSize.width, height: coverSize.height)
                    .clipped()
                    .overlay(Color.black.opacity(shade))
                    .projectionEffect(geometry.cover(pose).transform(from: coverSize))
                    .shadow(color: .black.opacity(0.6 * reveal), radius: 24 * reveal, y: 12 * reveal)
            }

            // Opened, or lying flat when fanned wide, the spine stands
            // almost edge on beside the cover, its names squeezed past
            // reading: shaded down to a plain dark edge, the sleeve's
            // thickness.
            SpineFace(spine: spine, size: spineSize)
                .overlay(Color.black.opacity(max(0.35 * turn, reveal, pow(turn, 8))))
                .projectionEffect(geometry.spine(pose).transform(from: spineSize))
        }
        .opacity(max(fade, reveal))
    }
}

/// A spine: the record's colour with its names read top to bottom, and the
/// small print at the foot.
extension EnvironmentValues {
    /// For design review: opens the record this many places from the
    /// middle as if the pointer were on it, so the hover can be checked in
    /// a screenshot. Nil, the default, leaves it to the pointer.
    @Entry public var recordShelfPreviewHover: Int? = nil
    /// For recording a demo: plays the shelf through a scripted tour, one
    /// frame at a time. See `RecordShelfTour`.
    @Entry public var recordShelfTour: RecordShelfTour? = nil
}

/// A hover's progress over time, one record at a time: the record that
/// was open closes all the way before the next one starts to open, so two
/// half-open covers never meet.
struct HoverMotion: Equatable {
    /// The record open or opening, or closing on the way to `goal`.
    var current: Int?
    /// The record the pointer is on.
    var goal: Int?
    /// How far open `current` was at `start`: 0 shut, 1 open.
    var progress = 0.0
    var start = 0.0
    var openTime = 0.38
    var closeTime = 0.25

    func state(at time: Double) -> (index: Int?, progress: Double) {
        let elapsed = max(time - start, 0)
        if current == goal {
            guard let current else { return (nil, 0) }
            return (current, min(progress + elapsed / openTime, 1))
        }
        let closing = progress * closeTime
        if elapsed < closing { return (current, progress - elapsed / closeTime) }
        guard let goal else { return (nil, 0) }
        return (goal, min((elapsed - closing) / openTime, 1))
    }

    /// Seconds until the hover stands still.
    func remaining(at time: Double) -> Double {
        let elapsed = max(time - start, 0)
        let total: Double
        if current == goal {
            total = current == nil ? 0 : (1 - progress) * openTime
        } else {
            total = progress * closeTime + (goal == nil ? 0 : openTime)
        }
        return total - elapsed
    }

    mutating func aim(at index: Int?, time: Double, quick: Bool) {
        let (index0, progress0) = state(at: time)
        current = progress0 > 0 ? index0 : nil
        progress = current == nil ? 0 : progress0
        goal = index
        start = time
        (openTime, closeTime) = quick ? (0.001, 0.001) : (0.38, 0.2)
    }
}

/// Where every record stands while one is opening: first the records on
/// either side part and close up, leaving room for the whole swing; only
/// then does the cover swing out into it.
struct ShelfLayout {
    var opened: Int?
    /// How far the cover has swung open, 0 to 1.
    var swing = 0.0
    /// How far its neighbours have made room, 0 to 1.
    var part = 0.0
    var left = 0.0
    var right = 0.0

    /// The share of the motion spent making room.
    static let parting = 0.4

    init(_ geometry: RecordShelfGeometry, offset: CGFloat, opened: Int?, progress: Double) {
        guard let opened, progress > 0 else { return }
        func ease(_ t: Double) -> Double { let t = min(max(t, 0), 1); return t * t * (3 - 2 * t) }
        self.opened = opened
        part = ease(progress / Self.parting)
        swing = ease((progress - Self.parting) / (1 - Self.parting))
        let angle = geometry.angle(of: opened, offset: offset)
        left = geometry.clearance(openedAngle: angle, side: -1) * part
        right = geometry.clearance(openedAngle: angle, side: 1) * part
    }

    func target(_ index: Int, _ geometry: RecordShelfGeometry,
                offset: CGFloat) -> (angle: Double, reveal: Double, fold: Double) {
        let angle = geometry.angle(of: index, offset: offset)
        guard let opened else { return (angle, 0, 0) }
        if index == opened { return (angle, swing, 0) }
        return index > opened ? (angle + right, 0, part) : (angle - left, 0, part)
    }
}

/// A scripted run through the shelf, for recording it: records opened as
/// if the pointer passed over them, scrolls, and more, at a steady frame
/// rate however fast the machine draws. Places are counted from the record
/// in the middle when the tour starts.
public final class RecordShelfTour: @unchecked Sendable {
    public let fps: Double
    public let duration: Double
    /// Called once the shelf stands as it does on `frame`.
    let frameReady: @MainActor (Int) async -> Void
    let finished: @MainActor () async -> Void

    /// When the pointer arrives on a record (nil: leaves the shelf).
    let hovers: [(time: Double, place: Int?)] = [
        (0.8, -3), (1.5, -2), (2.2, -1), (2.9, 1), (3.6, 2), (4.3, 3), (5.0, nil),
        (8.3, 30), (9.7, nil),
        (12.1, 16), (13.5, 20), (14.9, nil),
    ]
    /// Where the middle of the shelf is, in records from the start.
    let scrolls: [(start: Double, end: Double, from: Double, to: Double)] = [
        (5.5, 7.9, 0, 30),
        (10.1, 11.8, 30, 18),
    ]

    public init(fps: Double = 30, duration: Double = 16,
                frameReady: @escaping @MainActor (Int) async -> Void,
                finished: @escaping @MainActor () async -> Void) {
        self.fps = fps
        self.duration = duration
        self.frameReady = frameReady
        self.finished = finished
    }

    func offset(at time: Double) -> Double {
        var at = 0.0
        for scroll in scrolls where time >= scroll.start {
            let t = min((time - scroll.start) / (scroll.end - scroll.start), 1)
            // Ease in and out, as a flick settles.
            let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            at = scroll.from + (scroll.to - scroll.from) * eased
        }
        return at
    }

    /// The pointer wandering over an opened cover: a slow drift across it.
    func tilt(at time: Double) -> CGPoint {
        CGPoint(x: sin(time * 1.9) * 0.8, y: sin(time * 1.3 + 1) * 0.6)
    }

    /// Where the pointer arrives after `start`, up to and including `end`.
    func hovers(after start: Double, upTo end: Double) -> [Int?] {
        hovers.filter { $0.time > start && $0.time <= end }.map(\.place)
    }
}

/// Lands every scroll that is let go, flick or drag, with a record square
/// in the middle, rather than part way between two where neither reads as
/// the one in front. Off while a pinch moves the shelf: its scrolls stop
/// part way between records on purpose.
private struct RecordSnap: ScrollTargetBehavior {
    var pitch: CGFloat
    var leadingInset: CGFloat
    var count: Int
    var enabled: Bool

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard enabled, pitch > 0, count > 0 else { return }
        let place = ((target.rect.minX + leadingInset) / pitch).rounded()
        let clamped = min(max(place, 0), CGFloat(count - 1))
        target.rect.origin.x = clamped * pitch - leadingInset
    }
}

private final class LiveOffset {
    var value: CGFloat = 0
    var motion = HoverMotion()
    var geometry: RecordShelfGeometry?
    var pinching = false
    /// The record a tap is bringing to the middle, while it scrolls there.
    var centering: Int?
    /// `atRest`, for the scroll view's handlers, and a count that drops a
    /// wait for stillness the shelf moved during.
    var atRest = true
    var restGeneration = 0
    /// Where the shelf stood when a finger came down on it, and when;
    /// kept only while that finger stays down.
    var touched: (value: CGFloat, time: Date)?
    /// Where the scroll view really is, which can lag the shelf's own
    /// offset while a pinch moves it.
    var scrolled: CGFloat = 0
    var leadingInset: CGFloat = 0
    /// The runs the records fall into, and what they were worked out from.
    var sections: (key: [AnyHashable], list: [(label: String, first: Int)])?
}

private struct SpineFace: View {
    // Only the scheme, not the whole environment, so a spine redraws
    // when its own record changes and not on every change around it.
    @Environment(\.colorScheme) private var colorScheme
    var spine: RecordSpine
    var size: CGSize

    /// Dark type on a pale spine, white on the rest.
    private func ink(on color: Color) -> Color {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let c = color.resolve(in: environment)
        let luminance = 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue
        return luminance > 0.6 ? Color(white: 0.1) : .white
    }

    var body: some View {
        let base = spine.color ?? Color(white: 0.18)
        ZStack {
            base
            LinearGradient(colors: [.white.opacity(0.08), .clear, .black.opacity(0.25)],
                           startPoint: .leading, endPoint: .trailing)
            // Laid out along the spine's length, then turned to run down it.
            // Title then artist on one line; a long one cuts the artist
            // short before the title.
            HStack(spacing: 0) {
                Text(spine.title).fontWeight(.bold).layoutPriority(1)
                Text("  •  ").opacity(0.6)
                Text(spine.subtitle).opacity(0.85)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .font(.system(size: size.width * 0.43, weight: .medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(ink(on: base))
            .padding(.horizontal, size.width * 0.35)
            .frame(width: size.height, height: size.width)
            .rotationEffect(.degrees(90))
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

#endif
