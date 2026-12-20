import CoreGraphics
import Foundation

/// Pure, capture-independent stitcher that turns a sequence of equally sized frames of a region being
/// scrolled downwards into one tall image.
///
/// For every new frame it compares coarse per-row signatures against the last accepted frame to find the
/// vertical scroll offset, skips frames without movement, keeps fixed headers/footers only once and
/// appends just the newly revealed rows. Frames that cannot be aligned (scrolling up, scrolling further
/// than one viewport between frames, mid-animation content) are skipped without losing the anchor frame,
/// so stitching resumes as soon as a later frame overlaps the last accepted one again.
public struct ScrollingImageStitcher: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// Hard cap for the stitched image height in pixels.
        public var maximumOutputPixelHeight: Int
        /// Hard cap for the stitched bitmap size in bytes (protects against very wide regions).
        public var maximumOutputBytes: Int
        /// Per-bin luminance difference (0...255) still considered "the same" (absorbs dithering noise).
        public var binTolerance: Int
        /// Fraction of rows inside the overlap allowed to differ (blinking carets, hover states).
        public var maximumMismatchedRowFraction: Double

        public init(
            maximumOutputPixelHeight: Int = 30_000,
            maximumOutputBytes: Int = 480 * 1024 * 1024,
            binTolerance: Int = 6,
            maximumMismatchedRowFraction: Double = 0.08
        ) {
            self.maximumOutputPixelHeight = maximumOutputPixelHeight
            self.maximumOutputBytes = maximumOutputBytes
            self.binTolerance = binTolerance
            self.maximumMismatchedRowFraction = maximumMismatchedRowFraction
        }
    }

    public enum FrameOutcome: Sendable, Equatable {
        /// First frame: it becomes the top of the stitched image.
        case started
        /// The content scrolled down by `rows` pixels, which were appended.
        case appended(rows: Int)
        /// Nothing moved since the last accepted frame.
        case unchanged
        /// No reliable downward overlap with the last accepted frame was found; the frame was skipped.
        case unmatched
        /// The height cap is reached; the frame was ignored (or only partially appended).
        case heightLimitReached
        /// The frame could not be used (different size than the first frame, or undecodable).
        case rejected
    }

    public let configuration: Configuration

    /// Width of the stitched image in pixels (0 until the first frame arrives).
    public private(set) var pixelWidth = 0
    /// Height of a single frame in pixels (0 until the first frame arrives).
    public private(set) var framePixelHeight = 0
    /// Current height of the stitched image in pixels.
    public private(set) var stitchedPixelHeight = 0
    /// Number of frames that contributed pixels (the first frame included).
    public private(set) var acceptedFrameCount = 0
    public private(set) var hasReachedHeightLimit = false

    private var canvas: [UInt8] = []
    private var anchorSignature: [UInt8] = []
    private var binCount = 0
    private var colorSpace: CGColorSpace?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Convenience for a complete, already captured sequence.
    public static func stitch(
        _ frames: [CGImage],
        configuration: Configuration = Configuration()
    ) -> CGImage? {
        var stitcher = ScrollingImageStitcher(configuration: configuration)
        for frame in frames {
            stitcher.append(frame)
        }
        return stitcher.makeImage()
    }

    // MARK: - Feeding frames

    @discardableResult
    public mutating func append(_ frame: CGImage) -> FrameOutcome {
        guard frame.width > 0, frame.height > 0 else { return .rejected }

        if acceptedFrameCount == 0 {
            let space = Self.workingColorSpace(for: frame)
            guard let pixels = Self.rgbaPixels(of: frame, colorSpace: space) else { return .rejected }
            pixelWidth = frame.width
            framePixelHeight = frame.height
            colorSpace = space
            binCount = Self.binCount(forWidth: frame.width)
            anchorSignature = Self.rowSignatures(pixels: pixels, width: pixelWidth, height: framePixelHeight, bins: binCount)
            canvas = pixels
            stitchedPixelHeight = framePixelHeight
            acceptedFrameCount = 1
            hasReachedHeightLimit = stitchedPixelHeight >= maximumHeight
            return .started
        }

        guard frame.width == pixelWidth, frame.height == framePixelHeight, let colorSpace else {
            return .rejected
        }
        if hasReachedHeightLimit {
            return .heightLimitReached
        }
        guard let pixels = Self.rgbaPixels(of: frame, colorSpace: colorSpace) else { return .rejected }
        let signature = Self.rowSignatures(pixels: pixels, width: pixelWidth, height: framePixelHeight, bins: binCount)

        let height = framePixelHeight
        let noisyBins = max(1, binCount / 16)

        // Fixed bands: rows that did not change at the same position, counted from the top and the bottom.
        var header = 0
        while header < height, rowsMatch(anchorSignature, header, signature, header, noisyBins) {
            header += 1
        }
        if header == height {
            return .unchanged
        }
        var footer = 0
        while footer < height - header,
              rowsMatch(anchorSignature, height - 1 - footer, signature, height - 1 - footer, noisyBins) {
            footer += 1
        }

        guard let offset = bestDownwardOffset(
            previous: anchorSignature,
            current: signature,
            regionStart: header,
            regionEnd: height - footer,
            noisyBins: noisyBins
        ) else {
            return .unmatched
        }

        // The canvas currently ends with the anchor frame. Everything from the footer on is replaced by
        // the newly revealed rows followed by the (single) footer of the new frame.
        let rowBytes = pixelWidth * 4
        let room = maximumHeight - stitchedPixelHeight
        let appendedRows = min(offset, room)
        guard appendedRows > 0 else {
            hasReachedHeightLimit = true
            return .heightLimitReached
        }

        canvas.removeLast(footer * rowBytes)
        let newContentStart = height - footer - offset
        canvas.append(contentsOf: pixels[(newContentStart * rowBytes)..<((newContentStart + appendedRows) * rowBytes)])
        canvas.append(contentsOf: pixels[((height - footer) * rowBytes)..<(height * rowBytes)])

        stitchedPixelHeight += appendedRows
        acceptedFrameCount += 1
        anchorSignature = signature

        if appendedRows < offset || stitchedPixelHeight >= maximumHeight {
            hasReachedHeightLimit = true
            return appendedRows < offset ? .heightLimitReached : .appended(rows: appendedRows)
        }
        return .appended(rows: appendedRows)
    }

    // MARK: - Output

    /// Renders the stitched result. Returns `nil` until at least one frame has been appended.
    public func makeImage() -> CGImage? {
        guard acceptedFrameCount > 0, let colorSpace,
              let provider = CGDataProvider(data: Data(canvas) as CFData) else {
            return nil
        }
        return CGImage(
            width: pixelWidth,
            height: stitchedPixelHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: pixelWidth * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - Alignment

    private var maximumHeight: Int {
        let byBytes = configuration.maximumOutputBytes / max(1, pixelWidth * 4)
        return max(framePixelHeight, min(configuration.maximumOutputPixelHeight, byBytes))
    }

    private func rowsMatch(_ a: [UInt8], _ rowA: Int, _ b: [UInt8], _ rowB: Int, _ noisyBins: Int) -> Bool {
        let tolerance = configuration.binTolerance
        var differing = 0
        var indexA = rowA * binCount
        var indexB = rowB * binCount
        for _ in 0..<binCount {
            if abs(Int(a[indexA]) - Int(b[indexB])) > tolerance {
                differing += 1
                if differing > noisyBins { return false }
            }
            indexA += 1
            indexB += 1
        }
        return true
    }

    /// Finds `d > 0` such that `current[row] == previous[row + d]` inside the scrolling region, i.e. the
    /// content moved up by `d` pixels. Returns the offset with the fewest mismatching rows (the smallest
    /// one on ties, which is the most constrained), or `nil` if none is good enough.
    private func bestDownwardOffset(
        previous: [UInt8],
        current: [UInt8],
        regionStart: Int,
        regionEnd: Int,
        noisyBins: Int
    ) -> Int? {
        let regionLength = regionEnd - regionStart
        let minimumOverlap = max(8, regionLength / 8)
        guard regionLength > minimumOverlap else { return nil }

        var bestOffset: Int?
        var bestFraction = Double.infinity

        for offset in 1...(regionLength - minimumOverlap) {
            let overlap = regionLength - offset
            let allowed = Int(Double(overlap) * configuration.maximumMismatchedRowFraction)
            var mismatched = 0
            var row = 0
            while row < overlap {
                if !rowsMatch(previous, regionStart + offset + row, current, regionStart + row, noisyBins) {
                    mismatched += 1
                    if mismatched > allowed { break }
                }
                row += 1
            }
            guard mismatched <= allowed else { continue }
            let fraction = Double(mismatched) / Double(overlap)
            if fraction < bestFraction {
                bestFraction = fraction
                bestOffset = offset
                if mismatched == 0 { break }
            }
        }
        return bestOffset
    }

    // MARK: - Pixel helpers

    private static func binCount(forWidth width: Int) -> Int {
        min(48, max(1, width / 8))
    }

    private static func workingColorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb, space.supportsOutput {
            return space
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Top-to-bottom RGBA8 pixels of `image`, rendered without colour conversion or resampling.
    private static func rgbaPixels(of image: CGImage, colorSpace: CGColorSpace) -> [UInt8]? {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// One coarse luminance value per horizontal bin for every row (`bins` bytes per row).
    private static func rowSignatures(pixels: [UInt8], width: Int, height: Int, bins: Int) -> [UInt8] {
        var signature = [UInt8](repeating: 0, count: height * bins)
        // Bin boundaries shared by all rows.
        let edges = (0...bins).map { $0 * width / bins }
        pixels.withUnsafeBufferPointer { source in
            signature.withUnsafeMutableBufferPointer { output in
                for row in 0..<height {
                    let rowBase = row * width * 4
                    for bin in 0..<bins {
                        let start = edges[bin]
                        let end = edges[bin + 1]
                        var sum = 0
                        var index = rowBase + start * 4
                        for _ in start..<end {
                            sum += Int(source[index]) + 2 * Int(source[index + 1]) + Int(source[index + 2])
                            index += 4
                        }
                        output[row * bins + bin] = UInt8(sum / (4 * max(1, end - start)))
                    }
                }
            }
        }
        return signature
    }
}
