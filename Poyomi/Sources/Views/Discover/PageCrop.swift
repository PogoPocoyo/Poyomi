import CoreGraphics
import UIKit

/// Finds plain white or black margins around a scanned page so the reader can trim them.
enum PageCrop {
    /// Never trim more than this fraction of the page from any one side: a mostly blank page is content, not margin.
    static let maxFraction = 0.25
    /// Margins only need coarse detection, so the scan runs on a copy no larger than this on its long side.
    private static let scanSize = 200.0

    private enum Margin { case white, black }

    /// The part of `image` inside its uniform margins, in pixel coordinates with a top-left origin
    /// (what `CGImage.cropping(to:)` expects). `nil` when there is nothing worth trimming.
    static func contentRect(of image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        guard width >= 16, height >= 16 else { return nil }
        let scale = min(1, scanSize / Double(max(width, height)))
        let w = max(8, Int((Double(width) * scale).rounded()))
        let h = max(8, Int((Double(height) * scale).rounded()))

        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                return false
            }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            // Transparent areas count as white paper.
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
            context.interpolationQuality = .medium
            context.draw(image, in: rect)
            return true
        }
        guard drawn else { return nil }

        // Bitmap rows are stored top row first.
        func kind(_ value: UInt8) -> Margin? { value >= 225 ? .white : (value <= 30 ? .black : nil) }
        // A few stray pixels (JPEG noise, dust on a scan) shouldn't stop a margin.
        func rowMatches(_ y: Int, _ margin: Margin) -> Bool {
            var misses = 0
            for x in 0..<w where kind(pixels[y * w + x]) != margin {
                misses += 1
                if misses > w / 100 { return false }
            }
            return true
        }
        func columnMatches(_ x: Int, _ margin: Margin, rows: Range<Int>) -> Bool {
            var misses = 0
            for y in rows where kind(pixels[y * w + x]) != margin {
                misses += 1
                if misses > rows.count / 100 { return false }
            }
            return true
        }

        let maxRows = Int(Double(h) * maxFraction), maxColumns = Int(Double(w) * maxFraction)
        var top = 0, bottom = 0, left = 0, right = 0
        if let margin = [Margin.white, .black].first(where: { rowMatches(0, $0) }) {
            while top < maxRows, rowMatches(top, margin) { top += 1 }
        }
        if let margin = [Margin.white, .black].first(where: { rowMatches(h - 1, $0) }) {
            while bottom < maxRows, rowMatches(h - 1 - bottom, margin) { bottom += 1 }
        }
        let rows = top..<(h - bottom)
        guard !rows.isEmpty else { return nil }
        if let margin = [Margin.white, .black].first(where: { columnMatches(0, $0, rows: rows) }) {
            while left < maxColumns, columnMatches(left, margin, rows: rows) { left += 1 }
        }
        if let margin = [Margin.white, .black].first(where: { columnMatches(w - 1, $0, rows: rows) }) {
            while right < maxColumns, columnMatches(w - 1 - right, margin, rows: rows) { right += 1 }
        }
        guard top + bottom + left + right > 0 else { return nil }

        let sx = Double(width) / Double(w), sy = Double(height) / Double(h)
        let rect = CGRect(x: Double(left) * sx, y: Double(top) * sy,
                          width: Double(w - left - right) * sx, height: Double(h - top - bottom) * sy)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        // Trimming a pixel or two isn't worth a new image.
        guard !rect.isNull, Double(rect.width * rect.height) < Double(width * height) * 0.99 else { return nil }
        return rect
    }

    /// `image` with its margins trimmed, or `image` itself when there are none.
    static func cropped(_ image: UIImage) -> UIImage {
        guard image.imageOrientation == .up, let cgImage = image.cgImage, let rect = contentRect(of: cgImage),
              let trimmed = cgImage.cropping(to: rect) else { return image }
        return UIImage(cgImage: trimmed, scale: image.scale, orientation: .up)
    }
}
