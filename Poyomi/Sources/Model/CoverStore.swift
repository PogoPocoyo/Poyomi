import CoreImage
import ImageIO
import UIKit

/// Stores cover artwork on disk (Application Support/Covers) with an in-memory cache.
enum CoverStore {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        // Decoded covers are up to about 5 MB each; the cost is their bitmap size.
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()

    struct Saved {
        let file: String
        let tint: RGB?
    }

    /// Downsamples, writes and caches cover data. Returns nil when the data isn't an image.
    static func save(_ data: Data) -> Saved? {
        guard let resized = thumbnail(data, maxDimension: 900), resized.size.width > 8, resized.size.height > 8 else { return nil }
        guard let jpeg = resized.jpegData(compressionQuality: 0.88) else { return nil }
        let name = UUID().uuidString + ".jpg"
        do {
            try jpeg.write(to: directory.appendingPathComponent(name), options: .atomic)
        } catch {
            return nil
        }
        remember(resized, named: name)
        return Saved(file: name, tint: resized.vividAverageColor)
    }

    /// Decodes `data` straight to at most `maxDimension` pixels on its longest side. ImageIO never decodes the full
    /// image, which for large artwork is much quicker and lighter than decoding it and drawing it smaller.
    static func thumbnail(_ data: Data, maxDimension: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? Double(maxDimension)
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? Double(maxDimension)
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(Double(maxDimension), max(width, height)),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: image)
    }

    static func image(named name: String) -> UIImage? {
        if let cached = cachedImage(named: name) { return cached }
        guard let image = UIImage(contentsOfFile: directory.appendingPathComponent(name).path) else { return nil }
        remember(image, named: name)
        return image
    }

    /// The cover if it's already in memory; never touches the disk.
    static func cachedImage(named name: String) -> UIImage? { cache.object(forKey: name as NSString) }

    /// Reads and decodes a cover off the main thread, so scrolling a library doesn't wait on the disk.
    static func loadImage(named name: String) async -> UIImage? {
        if let cached = cachedImage(named: name) { return cached }
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let file = UIImage(contentsOfFile: directory.appendingPathComponent(name).path) else { return nil }
            let image = file.preparingForDisplay() ?? file
            remember(image, named: name)
            return image
        }.value
    }

    static let colorContext = CIContext(options: [.workingColorSpace: NSNull()])

    private static func remember(_ image: UIImage, named name: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: name as NSString, cost: cost)
    }

    static func data(named name: String) -> Data? {
        try? Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func write(_ data: Data, named name: String) {
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
        cache.removeObject(forKey: name as NSString)
    }

    static func delete(named name: String?) {
        guard let name else { return }
        cache.removeObject(forKey: name as NSString)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
}

extension UIImage {
    /// Average colour of the artwork, nudged brighter and more saturated so it works as a glow.
    var vividAverageColor: RGB? {
        guard let input = CIImage(image: self) else { return nil }
        let extent = CIVector(cgRect: input.extent)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: input, kCIInputExtentKey: extent]),
              let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        // One shared context: making a CIContext is slow, and they're safe to use from any thread.
        CoverStore.colorContext.render(output, toBitmap: &pixel, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let base = UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                           blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let vivid = UIColor(hue: h, saturation: min(1, max(0.35, s * 1.35)), brightness: min(1, max(0.62, b * 1.25)), alpha: 1)
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
        vivid.getRed(&r, green: &g, blue: &bl, alpha: &a)
        return RGB(r: Double(r), g: Double(g), b: Double(bl))
    }
}
