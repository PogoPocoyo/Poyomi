import CoreGraphics
import ImageIO
import UIKit

/// How a chapter's pages pair up into two-page spreads for paged reading.
/// Page indices stay the reader's unit everywhere else; spreads only decide what sits side by side.
struct SpreadLayout: Equatable {
    /// Each spread's pages in page order: one page, or two facing pages.
    let spreads: [[Int]]
    /// The spread index of every page.
    private let spreadOfPage: [Int]

    /// Page 0 (the cover) stays alone when `coverAlone`, as do wide pages, which are already a double page.
    /// Other pages pair with the next one; a page with nothing left to pair with stays alone.
    init(pageCount: Int, isWide: (Int) -> Bool, coverAlone: Bool = true) {
        let count = max(0, pageCount)
        var spreads: [[Int]] = []
        var spreadOfPage: [Int] = []
        spreads.reserveCapacity(count / 2 + 1)
        spreadOfPage.reserveCapacity(count)
        var page = 0
        while page < count {
            let alone = (coverAlone && page == 0) || page + 1 >= count || isWide(page) || isWide(page + 1)
            let spread = alone ? [page] : [page, page + 1]
            spreadOfPage.append(contentsOf: Array(repeating: spreads.count, count: spread.count))
            spreads.append(spread)
            page += spread.count
        }
        self.spreads = spreads
        self.spreadOfPage = spreadOfPage
    }

    var pageCount: Int { spreadOfPage.count }

    /// The spread showing `page`. Pages past the end map to `spreads.count`, the chapter-end slot after the last spread.
    func spreadIndex(containing page: Int) -> Int {
        let page = max(page, 0)
        guard page < spreadOfPage.count else { return spreads.count }
        return spreadOfPage[page]
    }

    /// The first page of `spread`; `pageCount` for the chapter-end slot.
    func firstPage(of spread: Int) -> Int {
        guard !spreads.isEmpty, spread < spreads.count else { return pageCount }
        return spreads[max(spread, 0)].first ?? 0
    }

    /// The last page of `spread`; `pageCount` for the chapter-end slot.
    func lastPage(of spread: Int) -> Int {
        guard !spreads.isEmpty, spread < spreads.count else { return pageCount }
        return spreads[max(spread, 0)].last ?? 0
    }

    // MARK: Page images

    /// Wider than tall: a scan of two facing pages, shown on its own.
    static func isWide(_ size: CGSize) -> Bool { size.height > 0 && size.width > size.height }

    /// An image's pixel size from its header, without decoding it. Accounts for EXIF rotation.
    static func pixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        // Orientations 5–8 are rotated a quarter turn, so the displayed image is the other way round.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 && orientation <= 8 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// Draws `images` left to right at a shared height, with no gap, as one image that zooms as a whole.
    /// Taller images are scaled down to the shortest one's height rather than scaling anything up.
    static func compose(_ images: [UIImage]) -> UIImage? {
        let sizes = images.map { CGSize(width: $0.size.width * $0.scale, height: $0.size.height * $0.scale) }
        guard !sizes.isEmpty, sizes.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { return nil }
        let height = (sizes.map(\.height).min() ?? 0).rounded()
        // Whole-pixel widths so the halves meet without a blended seam.
        let widths = sizes.map { max(1, ($0.width * height / $0.height).rounded()) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: widths.reduce(0, +), height: height), format: format)
        return renderer.image { _ in
            var x: CGFloat = 0
            for (image, width) in zip(images, widths) {
                image.draw(in: CGRect(x: x, y: 0, width: width, height: height))
                x += width
            }
        }
    }
}
