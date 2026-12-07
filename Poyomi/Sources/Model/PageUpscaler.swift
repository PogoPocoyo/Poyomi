import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation
import UIKit

/// How big an upscaled page comes out, and how the source is cut into model-sized tiles. Pure maths, so it's testable.
struct UpscalePlan: Equatable {
    var outputWidth: Int
    var outputHeight: Int

    /// The model's own factor; anything less is drawn down from its output.
    static let maxFactor = 4.0
    /// Below this the page is already at least as big as it will be shown. Just above 1 the model still pays off:
    /// it is drawn back down from 4×, which cleans up blur and JPEG noise.
    static let minFactor = 1.05
    /// About 32 MB as a bitmap. Long webtoon strips get a smaller factor rather than a huge image.
    static let maxOutputPixels = 8_000_000

    /// The output for a `sourceWidth` × `sourceHeight` page shown `targetWidth` pixels wide, or nil when it shouldn't be upscaled.
    static func make(sourceWidth: Int, sourceHeight: Int, targetWidth: Int) -> UpscalePlan? {
        guard sourceWidth > 0, sourceHeight > 0, targetWidth > 0 else { return nil }
        var factor = min(maxFactor, Double(targetWidth) / Double(sourceWidth))
        factor = min(factor, (Double(maxOutputPixels) / (Double(sourceWidth) * Double(sourceHeight))).squareRoot())
        guard factor >= minFactor else { return nil }
        return UpscalePlan(outputWidth: Int((Double(sourceWidth) * factor).rounded()),
                           outputHeight: Int((Double(sourceHeight) * factor).rounded()))
    }

    struct Rect: Equatable {
        var x: Int, y: Int, width: Int, height: Int
        var maxX: Int { x + width }
        var maxY: Int { y + height }
    }

    struct Tile: Equatable {
        /// The part of the source this tile writes, in source pixels from the top left.
        var region: Rect
        /// Top-left corner of the `size` × `size` window fed to the model. It reaches `overlap` pixels past the region
        /// where it can, so seams get real neighbouring pixels, and stays inside the page when the page is big enough.
        var windowX: Int
        var windowY: Int
    }

    /// Tiles covering a `width` × `height` source exactly once.
    static func tiles(width: Int, height: Int, size: Int, overlap: Int) -> [Tile] {
        guard width > 0, height > 0, size > 2 * overlap else { return [] }
        let step = size - 2 * overlap
        var tiles: [Tile] = []
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let region = Rect(x: x, y: y, width: min(step, width - x), height: min(step, height - y))
                tiles.append(Tile(region: region,
                                  windowX: min(max(0, x - overlap), max(0, width - size)),
                                  windowY: min(max(0, y - overlap), max(0, height - size))))
            }
        }
        return tiles
    }
}

/// Sharpens low-resolution comic pages with Real-ESRGAN's anime model, run on the device by Core ML (the Neural Engine where
/// there is one). Work runs one page at a time on its own queue and stops between tiles when the caller's task is cancelled.
final class PageUpscaler: @unchecked Sendable {
    static let shared = PageUpscaler()

    static let modelName = "AnimeUpscaler"
    /// The model's fixed input and output sizes.
    static let tileSize = 256
    static let modelFactor = 4
    static let overlap = 12

    /// The app was built with the model.
    static let isAvailable: Bool = {
        Bundle.main.url(forResource: modelName, withExtension: "mlmodelc") != nil
            || Bundle.main.url(forResource: modelName, withExtension: "mlpackage") != nil
    }()

    /// What became of a request, so the reader can say why a page wasn't sharpened.
    enum Outcome {
        case sharpened(UIImage)
        /// The page is already as big as it will be shown.
        case alreadySharp
        case lowPowerMode
        /// The phone is running hot; sharpening waits until it cools down.
        case tooHot
        /// The model couldn't load or run; the message says why.
        case failed(String)
        case cancelled
    }

    private let queue = DispatchQueue(label: "Poyomi.PageUpscaler", qos: .userInitiated)
    // Everything below is only touched on `queue`.
    private var model: MLModel?
    private var modelError: String?
    private var input: CVPixelBuffer?
    private lazy var ciContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// `image` upscaled to about `targetWidth` pixels wide.
    func upscale(_ image: UIImage, toWidth targetWidth: CGFloat) async -> UIImage? {
        if case .sharpened(let sharp) = await sharpen(image, toWidth: targetWidth) { return sharp }
        return nil
    }

    /// `image` upscaled to about `targetWidth` pixels wide, or why it wasn't.
    func sharpen(_ image: UIImage, toWidth targetWidth: CGFloat) async -> Outcome {
        guard Self.isAvailable else { return .failed("The upscaling model isn't in this build.") }
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return .lowPowerMode }
        guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return .tooHot }
        guard image.imageOrientation == .up, let source = image.cgImage else { return .failed("The page image couldn't be read.") }
        guard let plan = UpscalePlan.make(sourceWidth: source.width, sourceHeight: source.height, targetWidth: Int(targetWidth)) else {
            return .alreadySharp
        }
        let flag = CancelFlag()
        let result: Result<CGImage, RunError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: self.run(source, plan: plan, flag: flag)) }
            }
        } onCancel: {
            flag.cancel()
        }
        guard !Task.isCancelled else { return .cancelled }
        switch result {
        case .success(let image): return .sharpened(UIImage(cgImage: image))
        case .failure(.cancelled): return .cancelled
        case .failure(.message(let message)): return .failed(message)
        }
    }

    private enum RunError: Error {
        case cancelled
        case message(String)
    }

    // MARK: On the queue

    private func run(_ source: CGImage, plan: UpscalePlan, flag: CancelFlag) -> Result<CGImage, RunError> {
        guard !flag.isCancelled else { return .failure(.cancelled) }
        let model: MLModel
        switch loadModel() {
        case .success(let loaded): model = loaded
        case .failure(let message): return .failure(message)
        }
        guard let input = inputBuffer() else { return .failure(.message("Couldn't make the model's input buffer.")) }
        guard let canvas = CGContext(data: nil, width: plan.outputWidth, height: plan.outputHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return .failure(.message("Not enough memory for a \(plan.outputWidth)×\(plan.outputHeight) page."))
        }
        canvas.interpolationQuality = .high
        let fx = Double(plan.outputWidth) / Double(source.width)
        let fy = Double(plan.outputHeight) / Double(source.height)
        let factor = Self.modelFactor
        let tiles = UpscalePlan.tiles(width: source.width, height: source.height, size: Self.tileSize, overlap: Self.overlap)
        for tile in tiles {
            if flag.isCancelled { return .failure(.cancelled) }
            let problem = autoreleasepool { () -> String? in
                guard fill(input, from: source, x: tile.windowX, y: tile.windowY) else { return "Couldn't prepare a tile." }
                let prediction: MLFeatureProvider
                do {
                    let provider = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)])
                    prediction = try model.prediction(from: provider)
                } catch {
                    return "The model failed: \(error.localizedDescription)"
                }
                guard let buffer = prediction.featureValue(for: "upscaled")?.imageBufferValue else { return "The model returned no image." }
                guard let output = cgImage(from: buffer) else {
                    return "Couldn't read the model's output (format \(CVPixelBufferGetPixelFormatType(buffer)))."
                }
                let region = tile.region
                // `cropping(to:)` counts from the top left, like the tile maths.
                let part = CGRect(x: (region.x - tile.windowX) * factor, y: (region.y - tile.windowY) * factor,
                                  width: region.width * factor, height: region.height * factor)
                guard let piece = output.cropping(to: part) else { return "Couldn't cut the model's output." }
                // Edges rounded the same way on both sides of a seam, so neighbouring tiles meet exactly.
                let x0 = (Double(region.x) * fx).rounded(), x1 = (Double(region.maxX) * fx).rounded()
                let y0 = (Double(region.y) * fy).rounded(), y1 = (Double(region.maxY) * fy).rounded()
                // Core Graphics counts from the bottom left.
                canvas.draw(piece, in: CGRect(x: x0, y: Double(plan.outputHeight) - y1, width: x1 - x0, height: y1 - y0))
                return nil
            }
            if let problem { return .failure(.message(problem)) }
        }
        if flag.isCancelled { return .failure(.cancelled) }
        guard let image = canvas.makeImage() else { return .failure(.message("Couldn't finish the page.")) }
        return .success(image)
    }

    private func loadModel() -> Result<MLModel, RunError> {
        if let model { return .success(model) }
        if let modelError { return .failure(.message(modelError)) }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        do {
            let loaded = try MLModel(contentsOf: try compiledModelURL(), configuration: configuration)
            model = loaded
            return .success(loaded)
        } catch {
            let message = "The model couldn't load: \(error.localizedDescription)"
            modelError = message
            return .failure(.message(message))
        }
    }

    /// Xcode normally ships the model compiled; if a build copied the package as it is, compile it once and keep the result.
    private func compiledModelURL() throws -> URL {
        if let url = Bundle.main.url(forResource: Self.modelName, withExtension: "mlmodelc") { return url }
        guard let package = Bundle.main.url(forResource: Self.modelName, withExtension: "mlpackage") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let cached = caches.appendingPathComponent("\(Self.modelName)-\(build).mlmodelc", isDirectory: true)
        if FileManager.default.fileExists(atPath: cached.path) { return cached }
        let compiled = try MLModel.compileModel(at: package)
        try? FileManager.default.removeItem(at: cached)
        try FileManager.default.moveItem(at: compiled, to: cached)
        return cached
    }

    private func inputBuffer() -> CVPixelBuffer? {
        if let input { return input }
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                                           kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, Self.tileSize, Self.tileSize, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        input = buffer
        return buffer
    }

    /// Copies the model-sized window at (`x`, `y`) of `source` into `buffer`. Past the page's edge is white paper.
    private func fill(_ buffer: CVPixelBuffer, from source: CGImage, x: Int, y: Int) -> Bool {
        let size = Self.tileSize
        let window = CGRect(x: x, y: y, width: min(size, source.width - x), height: min(size, source.height - y))
        guard let piece = source.cropping(to: window) else { return false }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colorSpace,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else {
            return false
        }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.interpolationQuality = .none
        // The window's top-left corner goes to the buffer's top-left corner.
        context.draw(piece, in: CGRect(x: 0, y: size - piece.height, width: piece.width, height: piece.height))
        return true
    }

    /// A copy of the model's output, so its pixel buffer can be reused for the next tile.
    private func cgImage(from buffer: CVPixelBuffer) -> CGImage? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let bitmapInfo: UInt32
        switch format {
        case kCVPixelFormatType_32BGRA:
            bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        case kCVPixelFormatType_32ARGB:
            bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        case kCVPixelFormatType_32RGBA:
            bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        default:
            let image = CIImage(cvPixelBuffer: buffer)
            return ciContext.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace)
        }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard let provider = CGDataProvider(data: Data(bytes: base, count: bytesPerRow * height) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Lets a cancelled Swift task stop work running on a dispatch queue.
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
