// Draws Cadence's app icons: a dark record with a red C, on a dark tile.
//
//     swift Icon/make-icons.swift [ios-assets-dir]
//
// Always writes the Mac iconset into Icon/AppIcon.iconset. Given the iOS
// app's Assets.xcassets (../cadence-ios/CadenceiOS/Assets.xcassets), also
// writes AppIcon.png, the grey AppIconDev.png and the launch screen's
// LaunchLogo there.
//
// Every size is drawn at its own pixel size, not scaled down from 1024, so
// the grooves can thin out as the icon shrinks instead of turning to moiré.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Palette {
    var tileTop, tileBottom: CGColor
    // The vinyl outside the C: darkened, but lighter than the tile.
    var discTop, discBottom: CGColor
    var discGroove: CGColor
    // The C.
    var redTop, redBottom: CGColor
    var redGroove, redGrooveShade: CGColor
    var labelTop, labelBottom: CGColor
    var hole: CGColor
    var spindle: CGColor

    static let red = Palette(
        tileTop: rgb(0x261B16), tileBottom: rgb(0x110D0B),
        discTop: rgb(0x4A2B25), discBottom: rgb(0x2B1814),
        discGroove: rgb(0x8A5047, 0.30),
        redTop: rgb(0xD84737), redBottom: rgb(0xA02D22),
        redGroove: rgb(0xF7826C, 0.55), redGrooveShade: rgb(0x5A140C, 0.22),
        labelTop: rgb(0x3E2520), labelBottom: rgb(0x26150F),
        hole: rgb(0x120D0B),
        spindle: rgb(0xC9311F))

    static let grey = Palette(
        tileTop: rgb(0x1E1E1E), tileBottom: rgb(0x0E0E0E),
        discTop: rgb(0x3E3E3E), discBottom: rgb(0x252525),
        discGroove: rgb(0x777777, 0.30),
        redTop: rgb(0x8E8E8E), redBottom: rgb(0x666666),
        redGroove: rgb(0xC4C4C4, 0.55), redGrooveShade: rgb(0x202020, 0.22),
        labelTop: rgb(0x363636), labelBottom: rgb(0x1F1F1F),
        hole: rgb(0x101010),
        spindle: rgb(0x7A7A7A))
}

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// The disc's radius as a share of the tile's side. The tile is the full
// canvas on iOS and Apple's 824-of-1024 grid square on the Mac.
let discShare: CGFloat = 0.31

func verticalGradient(_ ctx: CGContext, _ top: CGColor, _ bottom: CGColor, from y0: CGFloat, to y1: CGFloat) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                       colors: [top, bottom] as CFArray, locations: [0, 1])!
    // CoreGraphics' y runs up, so the top colour sits at the larger y.
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: y1), end: CGPoint(x: 0, y: y0), options: [])
}

func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect {
    CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
}

// The C: a band of the grooved area, as shares of the disc's radius, open
// to the right by `cGap` degrees. Square ends, so it reads as a slice cut
// out of the record.
var cInner: CGFloat = 0.57
var cOuter: CGFloat = 0.96
var cGap: CGFloat = 60
var cRoundEnds = false

func cPath(center c: CGPoint, radius R: CGFloat) -> CGPath {
    let mid = R * (cInner + cOuter) / 2, width = R * (cOuter - cInner)
    let half = cGap / 2 * .pi / 180
    // Round caps reach past the arc's ends by half the band's width; pull
    // the ends in so the gap stays the size asked for.
    let capAngle = cRoundEnds ? (width / 2) / mid : 0
    let arc = CGMutablePath()
    arc.addArc(center: c, radius: mid, startAngle: half + capAngle,
               endAngle: 2 * .pi - half - capAngle, clockwise: false)
    return arc.copy(strokingWithWidth: width, lineCap: cRoundEnds ? .round : .butt,
                    lineJoin: .round, miterLimit: 10)
}

func grooves(_ ctx: CGContext, center c: CGPoint, radius R: CGFloat, pixels: Int,
             color: CGColor, shade: CGColor? = nil) {
    // From just outside the label to just inside the rim. Their spacing
    // never drops under five pixels; under 40 pixels there are none.
    guard pixels >= 40 else { return }
    let inner = R * 0.57, outer = R * 0.96
    let ideal = 8, minGap: CGFloat = 5
    let count = max(2, min(ideal, Int((outer - inner) / minGap)))
    let width = max(1, R * 0.016)
    for i in 0..<count {
        let r = inner + (outer - inner) * CGFloat(i) / CGFloat(count - 1)
        // A dark line just inside the light one cuts the groove in, as on
        // the original disc.
        if let shade {
            ctx.setStrokeColor(shade); ctx.setLineWidth(width)
            ctx.strokeEllipse(in: circle(c, r - width * 0.9))
        }
        ctx.setStrokeColor(color); ctx.setLineWidth(width)
        ctx.strokeEllipse(in: circle(c, r))
    }
}

func drawDisc(_ ctx: CGContext, center c: CGPoint, radius R: CGFloat, pixels: Int, palette p: Palette) {
    // A soft shadow straight below, so the light reads as coming from above
    // and the disc's weight stays on the tile's vertical axis.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -R * 0.025), blur: R * 0.10,
                  color: CGColor(gray: 0, alpha: 0.6))
    ctx.setFillColor(p.discBottom)
    ctx.fillEllipse(in: circle(c, R))
    ctx.restoreGState()

    // The darkened vinyl.
    ctx.saveGState()
    ctx.addEllipse(in: circle(c, R)); ctx.clip()
    verticalGradient(ctx, p.discTop, p.discBottom, from: c.y - R, to: c.y + R)
    grooves(ctx, center: c, radius: R, pixels: pixels, color: p.discGroove)
    ctx.restoreGState()

    // The red C, with its own grooves.
    ctx.saveGState()
    ctx.addPath(cPath(center: c, radius: R)); ctx.clip()
    verticalGradient(ctx, p.redTop, p.redBottom, from: c.y - R, to: c.y + R)
    grooves(ctx, center: c, radius: R, pixels: pixels, color: p.redGroove, shade: p.redGrooveShade)
    ctx.restoreGState()

    // A faint rim, so the dark vinyl keeps its edge against the tile.
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.08))
    ctx.setLineWidth(max(0.75, R * 0.012))
    ctx.strokeEllipse(in: circle(c, R - max(0.375, R * 0.006)))

    // Label, the dark centre and the spindle.
    let labelR = R * 0.52
    ctx.saveGState()
    ctx.addEllipse(in: circle(c, labelR)); ctx.clip()
    verticalGradient(ctx, p.labelTop, p.labelBottom, from: c.y - labelR, to: c.y + labelR)
    ctx.restoreGState()
    ctx.setFillColor(p.hole)
    ctx.fillEllipse(in: circle(c, R * 0.36))
    ctx.setFillColor(p.spindle)
    ctx.fillEllipse(in: circle(c, max(0.75, R * 0.065)))
}

/// A rounded square with continuous (superellipse-like) corners, close to the
/// shape macOS and iOS mask icons with.
func squircle(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let r = radius, k: CGFloat = 1.28 // how far the curve reaches along each edge
    let (x0, y0, x1, y1) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
    let e = r * k
    path.move(to: CGPoint(x: x0 + e, y: y0))
    path.addLine(to: CGPoint(x: x1 - e, y: y0))
    path.addCurve(to: CGPoint(x: x1, y: y0 + e),
                  control1: CGPoint(x: x1 - e * 0.36, y: y0), control2: CGPoint(x: x1, y: y0 + e * 0.36))
    path.addLine(to: CGPoint(x: x1, y: y1 - e))
    path.addCurve(to: CGPoint(x: x1 - e, y: y1),
                  control1: CGPoint(x: x1, y: y1 - e * 0.36), control2: CGPoint(x: x1 - e * 0.36, y: y1))
    path.addLine(to: CGPoint(x: x0 + e, y: y1))
    path.addCurve(to: CGPoint(x: x0, y: y1 - e),
                  control1: CGPoint(x: x0 + e * 0.36, y: y1), control2: CGPoint(x: x0, y: y1 - e * 0.36))
    path.addLine(to: CGPoint(x: x0, y: y0 + e))
    path.addCurve(to: CGPoint(x: x0 + e, y: y0),
                  control1: CGPoint(x: x0, y: y0 + e * 0.36), control2: CGPoint(x: x0 + e * 0.36, y: y0))
    path.closeSubpath()
    return path
}

func render(pixels n: Int, mac: Bool, palette p: Palette) -> CGImage {
    let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    let s = CGFloat(n)

    let tile: CGRect
    if mac {
        // Apple's macOS grid: an 824 tile centred on the 1024 canvas, with
        // room around it for the shadow.
        tile = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
        let shape = squircle(tile, radius: tile.width * 0.225 / 1.28)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 10 / 1024), blur: s * 20 / 1024,
                      color: CGColor(gray: 0, alpha: 0.35))
        ctx.addPath(shape); ctx.setFillColor(p.tileBottom); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()
        verticalGradient(ctx, p.tileTop, p.tileBottom, from: tile.minY, to: tile.maxY)
        ctx.restoreGState()
        // A faint inner edge, so the tile holds its shape on a dark Dock.
        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()
        ctx.addPath(shape)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.10))
        ctx.setLineWidth(max(1, s * 3 / 1024))
        ctx.strokePath()
        ctx.restoreGState()
    } else {
        // iOS masks the icon itself: draw edge to edge, opaque.
        tile = CGRect(x: 0, y: 0, width: s, height: s)
        verticalGradient(ctx, p.tileTop, p.tileBottom, from: 0, to: s)
    }

    drawDisc(ctx, center: CGPoint(x: tile.midX, y: tile.midY), radius: tile.width * discShare,
             pixels: n, palette: p)
    return ctx.makeImage()!
}

/// The disc alone on transparency, for the iOS launch screen, which lays it
/// on the LaunchBackground colour. The margin leaves room for its shadow.
func renderDisc(pixels n: Int, palette p: Palette) -> CGImage {
    let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    let s = CGFloat(n)
    drawDisc(ctx, center: CGPoint(x: s / 2, y: s / 2), radius: s * 0.44, pixels: n, palette: p)
    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("Could not write \(url.path)") }
    print("wrote \(url.path)")
}

// iOS wants an opaque image; drop the alpha channel.
func opaque(_ image: CGImage) -> CGImage {
    let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return ctx.makeImage()!
}

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let iconset = here.appendingPathComponent("AppIcon.iconset")
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
                   ("128x128", 128), ("128x128@2x", 256), ("256x256", 256),
                   ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    write(render(pixels: px, mac: true, palette: .red), to: iconset.appendingPathComponent("icon_\(name).png"))
}

if CommandLine.arguments.count > 1 {
    let assets = URL(fileURLWithPath: CommandLine.arguments[1])
    write(opaque(render(pixels: 1024, mac: false, palette: .red)),
          to: assets.appendingPathComponent("AppIcon.appiconset/AppIcon.png"))
    write(opaque(render(pixels: 1024, mac: false, palette: .grey)),
          to: assets.appendingPathComponent("AppIconDev.appiconset/AppIconDev.png"))
    // The launch screen shows the logo at 120 points.
    for scale in [2, 3] {
        write(renderDisc(pixels: 120 * scale, palette: .red),
              to: assets.appendingPathComponent("LaunchLogo.imageset/LaunchLogo@\(scale)x.png"))
    }
}
