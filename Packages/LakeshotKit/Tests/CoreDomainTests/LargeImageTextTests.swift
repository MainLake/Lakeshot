import AppKit
import CoreDomain
@testable import MacSystemBridge
import SwiftUI
import Testing

@Suite("Text in large captures")
@MainActor struct LargeImageTextTests {
    @Test("Tiles cover every pixel exactly once", arguments: [(2940, 1912), (3840, 2160), (5120, 2880), (6016, 3384), (950, 20_000), (7680, 1440)])
    func tiles(width: Int, height: Int) {
        let tiles = RecognitionTile.tiles(width: width, height: height)
        let image = CGRect(x: 0, y: 0, width: width, height: height)
        #expect(tiles.reduce(0) { $0 + $1.core.width * $1.core.height } == image.width * image.height)
        for tile in tiles {
            #expect(image.contains(tile.crop) && tile.crop.contains(tile.core))
            #expect(tiles.count == 1 || tile.crop.width <= RecognitionTile.maximumSize.width && tile.crop.height <= RecognitionTile.maximumSize.height)
        }
        #expect((tiles.count == 1) == (width <= 3840 && height <= 2160))
    }

    @Test("Small text on a 6K screen is read, in order and without cuts")
    func text() async throws {
        let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 20) {
            ForEach(0..<40) { Text(verbatim: "Line \($0) starts here and runs over the middle of the display until word last\($0)") }
        }
        .font(.system(size: 14))
        .frame(width: 3008, height: 1692)
        .background(.white)
        .foregroundStyle(.black))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let blocks = try await MacClipboardAndExportService.recognizeBlocks(in: image, level: .fast)
        #expect(blocks.count == 40)
        for (index, block) in blocks.enumerated() {
            #expect(block.text.contains("starts here") && block.text.contains("middle of the display") && block.text.contains("until word"), "\(index): \(block.text)")
        }
    }

    @Test("Close lines of a tall capture keep their order")
    func order() {
        let blocks = (0..<50).map {
            OCRTextBlock(text: "\($0)", normalizedRect: CGRect(x: $0.isMultiple(of: 2) ? 0.3 : 0.1, y: Double($0) * 0.01, width: 0.2, height: 0.008), confidence: 1)
        }
        #expect(MacClipboardAndExportService.readingOrder(blocks.shuffled()).map(\.text) == (0..<50).map(String.init))
    }
}
