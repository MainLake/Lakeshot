import CaptureEngine
import CoreGraphics
import Foundation
import Testing

@Suite("Scrolling capture stitcher")
struct ScrollingImageStitcherTests {
    private static let width = 160
    private static let frameHeight = 300

    @Test("Overlapping windows with varied scroll steps rebuild the original tall image exactly")
    func rebuildsTallImageFromVariedOffsets() throws {
        let page = Bitmap.syntheticPage(width: Self.width, height: 1_400, seed: 7)
        let offsets = [0, 40, 137, 290, 291, 500, 700, 933, 1_100]
        let frames = try offsets.map { try page.rows($0..<($0 + Self.frameHeight)).makeImage() }

        let stitched = try #require(ScrollingImageStitcher.stitch(frames))

        #expect(try Bitmap(stitched) == page)
    }

    @Test("Frames without movement are reported as unchanged and add nothing")
    func ignoresRepeatedFrames() throws {
        let page = Bitmap.syntheticPage(width: Self.width, height: 900, seed: 11)
        let offsets = [0, 0, 0, 120, 120, 300, 300, 300, 460, 600, 600]
        var stitcher = ScrollingImageStitcher()
        var outcomes: [ScrollingImageStitcher.FrameOutcome] = []
        for offset in offsets {
            outcomes.append(stitcher.append(try page.rows(offset..<(offset + Self.frameHeight)).makeImage()))
        }

        #expect(outcomes == [
            .started, .unchanged, .unchanged,
            .appended(rows: 120), .unchanged,
            .appended(rows: 180), .unchanged, .unchanged,
            .appended(rows: 160), .appended(rows: 140), .unchanged
        ])
        #expect(stitcher.acceptedFrameCount == 5)
        #expect(stitcher.stitchedPixelHeight == 900)
        #expect(try Bitmap(try #require(stitcher.makeImage())) == page)
    }

    @Test("Sticky header and footer are kept once instead of being repeated for every frame")
    func keepsFixedHeaderAndFooterOnce() throws {
        let header = Bitmap.syntheticPage(width: Self.width, height: 44, seed: 101)
        let footer = Bitmap.syntheticPage(width: Self.width, height: 30, seed: 202)
        let content = Bitmap.syntheticPage(width: Self.width, height: 1_200, seed: 303)
        let viewport = Self.frameHeight - header.height - footer.height

        let offsets = [0, 55, 55, 200, 371, 372, 540, 700, 860, 1_200 - viewport]
        let frames = try offsets.map { offset in
            try (header + content.rows(offset..<(offset + viewport)) + footer).makeImage()
        }

        let stitched = try #require(ScrollingImageStitcher.stitch(frames))

        #expect(try Bitmap(stitched) == header + content + footer)
    }

    @Test("Only a sticky header (no footer) is also handled")
    func keepsFixedHeaderOnly() throws {
        let header = Bitmap.syntheticPage(width: Self.width, height: 60, seed: 5)
        let content = Bitmap.syntheticPage(width: Self.width, height: 800, seed: 6)
        let viewport = Self.frameHeight - header.height

        let offsets = [0, 90, 250, 400, 800 - viewport]
        let frames = try offsets.map { offset in
            try (header + content.rows(offset..<(offset + viewport))).makeImage()
        }

        let stitched = try #require(ScrollingImageStitcher.stitch(frames))

        #expect(try Bitmap(stitched) == header + content)
    }

    @Test("Scrolling back up or jumping past the overlap skips the frame without corrupting the result")
    func skipsFramesThatCannotBeAligned() throws {
        let page = Bitmap.syntheticPage(width: Self.width, height: 1_600, seed: 23)
        func frame(_ offset: Int) throws -> CGImage {
            try page.rows(offset..<(offset + Self.frameHeight)).makeImage()
        }

        var stitcher = ScrollingImageStitcher()
        #expect(stitcher.append(try frame(0)) == .started)
        #expect(stitcher.append(try frame(100)) == .appended(rows: 100))
        // Scrolled back up: not supported in this version, must be skipped.
        #expect(stitcher.append(try frame(60)) == .unmatched)
        // Jumped far beyond the last accepted frame: nothing overlaps.
        #expect(stitcher.append(try frame(1_200)) == .unmatched)
        // Back in range of the last accepted frame (offset 100): stitching resumes.
        #expect(stitcher.append(try frame(180)) == .appended(rows: 80))

        #expect(try Bitmap(try #require(stitcher.makeImage())) == page.rows(0..<480))
    }

    @Test("Total height is capped and later frames are ignored")
    func respectsMaximumHeight() throws {
        let page = Bitmap.syntheticPage(width: Self.width, height: 1_200, seed: 31)
        var stitcher = ScrollingImageStitcher(
            configuration: .init(maximumOutputPixelHeight: 500)
        )
        var outcomes: [ScrollingImageStitcher.FrameOutcome] = []
        for offset in [0, 150, 300, 450, 600] {
            outcomes.append(stitcher.append(try page.rows(offset..<(offset + Self.frameHeight)).makeImage()))
        }

        #expect(outcomes == [.started, .appended(rows: 150), .heightLimitReached, .heightLimitReached, .heightLimitReached])
        #expect(stitcher.hasReachedHeightLimit)
        #expect(stitcher.stitchedPixelHeight == 500)
        #expect(try Bitmap(try #require(stitcher.makeImage())) == page.rows(0..<500))
    }

    @Test("A moving scrollbar thumb at the edge does not break alignment")
    func toleratesScrollbarThumb() throws {
        let page = Bitmap.syntheticPage(width: Self.width, height: 1_000, seed: 47)
        let offsets = [0, 110, 260, 430, 560, 700]
        let frames = try offsets.map { offset -> CGImage in
            var frame = page.rows(offset..<(offset + Self.frameHeight))
            // Thumb position tracks the scroll position, like an overlay scroller.
            let thumbTop = offset * (Self.frameHeight - 60) / 700
            frame.fill(x: Self.width - 6, y: thumbTop, width: 5, height: 60, gray: 90)
            return try frame.makeImage()
        }

        let stitched = try Bitmap(try #require(ScrollingImageStitcher.stitch(frames)))

        #expect(stitched.height == page.height)
        // Everything except the scroller strip must match the source page.
        #expect(stitched.columns(0..<(Self.width - 8)) == page.columns(0..<(Self.width - 8)))
    }

    @Test("Frames with a different size than the first one are rejected")
    func rejectsDifferentlySizedFrames() throws {
        let page = Bitmap.syntheticPage(width: Self.width, height: 600, seed: 3)
        var stitcher = ScrollingImageStitcher()
        #expect(stitcher.makeImage() == nil)
        #expect(stitcher.append(try page.rows(0..<300).makeImage()) == .started)
        #expect(stitcher.append(try page.rows(50..<300).makeImage()) == .rejected)
        #expect(stitcher.stitchedPixelHeight == 300)
    }
}

// MARK: - Synthetic bitmaps

/// Minimal top-to-bottom RGBA8 bitmap used to build known content and to compare results pixel by pixel.
private struct Bitmap: Equatable {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    struct ConversionError: Error {}

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init(_ image: CGImage) throws {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let width = image.width
        let height = image.height
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: Self.colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw ConversionError() }
        self.init(width: width, height: height, pixels: pixels)
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Page-like content: horizontal bands 1–6 px tall made of 8 px blocks with pseudo-random colours,
    /// mixed with blank bands (like paragraph spacing), so every vertical offset is distinguishable.
    static func syntheticPage(width: Int, height: Int, seed: UInt64) -> Bitmap {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0xD1B5_4A32_D192_ED03
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }

        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var row = 0
        while row < height {
            let bandHeight = Int(next() % 6) + 1
            let isBlank = next() % 5 == 0
            var blockColors: [(UInt8, UInt8, UInt8)] = []
            for _ in 0..<((width + 7) / 8) {
                let value = next()
                blockColors.append(isBlank
                    ? (250, 250, 250)
                    : (UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF)))
            }
            for y in row..<min(height, row + bandHeight) {
                for x in 0..<width {
                    let color = blockColors[x / 8]
                    let index = (y * width + x) * 4
                    pixels[index] = color.0
                    pixels[index + 1] = color.1
                    pixels[index + 2] = color.2
                }
            }
            row += bandHeight
        }
        return Bitmap(width: width, height: height, pixels: pixels)
    }

    func rows(_ range: Range<Int>) -> Bitmap {
        Bitmap(
            width: width,
            height: range.count,
            pixels: Array(pixels[(range.lowerBound * width * 4)..<(range.upperBound * width * 4)])
        )
    }

    func columns(_ range: Range<Int>) -> Bitmap {
        var result: [UInt8] = []
        result.reserveCapacity(range.count * height * 4)
        for y in 0..<height {
            let base = y * width * 4
            result.append(contentsOf: pixels[(base + range.lowerBound * 4)..<(base + range.upperBound * 4)])
        }
        return Bitmap(width: range.count, height: height, pixels: result)
    }

    mutating func fill(x: Int, y: Int, width fillWidth: Int, height fillHeight: Int, gray: UInt8) {
        for row in max(0, y)..<min(height, y + fillHeight) {
            for column in max(0, x)..<min(width, x + fillWidth) {
                let index = (row * width + column) * 4
                pixels[index] = gray
                pixels[index + 1] = gray
                pixels[index + 2] = gray
            }
        }
    }

    static func + (lhs: Bitmap, rhs: Bitmap) -> Bitmap {
        precondition(lhs.width == rhs.width)
        return Bitmap(width: lhs.width, height: lhs.height + rhs.height, pixels: lhs.pixels + rhs.pixels)
    }

    func makeImage() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: Self.colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            throw ConversionError()
        }
        return image
    }
}
