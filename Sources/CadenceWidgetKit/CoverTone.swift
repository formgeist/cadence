import CoreGraphics
import Foundation
import ImageIO

/// How bright a cover is where the widget puts its text: the lower half, as
/// relative luminance. Worked out once by the app when the cover arrives, so
/// the widget does no image work of its own.
public enum CoverTone {
    public static func luminance(ofImageData data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return luminance(of: image)
    }

    public static func luminance(of image: CGImage) -> Double? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        // CGContext rows run top to bottom in memory: the lower half of the
        // picture is the second half of the buffer.
        var total = 0.0
        var count = 0
        for row in (side / 2)..<side {
            for column in 0..<side {
                let i = (row * side + column) * 4
                let r = linear(pixels[i]), g = linear(pixels[i + 1]), b = linear(pixels[i + 2])
                total += 0.2126 * r + 0.7152 * g + 0.0722 * b
                count += 1
            }
        }
        return total / Double(count)
    }

    private static func linear(_ value: UInt8) -> Double {
        let c = Double(value) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// How dark the scrim under the text gets, and where its fade starts (a
    /// share of the height from the top). Pale covers fade sooner and darker.
    public static func scrim(forLuminance luminance: Double?) -> (opacity: Double, fadeStart: Double) {
        guard let luminance else { return (0.55, 0.42) }
        if luminance > 0.45 { return (0.8, 0.28) }
        if luminance > 0.25 { return (0.68, 0.35) }
        return (0.55, 0.42)
    }
}
