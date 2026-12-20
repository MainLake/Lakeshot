import CoreDomain
import Foundation

/// Joins several animated GIF files with the same canvas size into one animation without re-encoding pixels.
///
/// ImageIO needs every frame of a GIF in memory until it finalizes the file (it builds one global palette),
/// which costs gigabytes for long exports. Encoding bounded segments and stitching them here keeps memory flat.
/// The first segment is copied as-is; frames of later segments that rely on their own global color table get
/// that table embedded as a per-frame local color table, so colors stay exact.
enum GIFSegmentMerger {
    static func merge(segmentURLs: [URL], into outputURL: URL) throws {
        guard let firstURL = segmentURLs.first else {
            throw VideoPostProcessingError.gifExportFailed(reason: "There were no GIF segments to join.")
        }
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: outputURL)
        defer { try? handle.close() }

        // Segment 1: everything except its trailer byte.
        let first = try SegmentReader(url: firstURL)
        let firstBlocks = try first.blocks()
        try handle.write(contentsOf: Data(first.bytes[0..<first.firstBlockOffset]))
        for block in firstBlocks {
            try handle.write(contentsOf: Data(first.bytes[block.range]))
        }

        for url in segmentURLs.dropFirst() {
            try Task.checkCancellation()
            let segment = try SegmentReader(url: url)
            guard segment.canvasWidth == first.canvasWidth, segment.canvasHeight == first.canvasHeight else {
                throw VideoPostProcessingError.gifExportFailed(reason: "GIF segments have different sizes.")
            }
            for block in try segment.blocks() {
                switch block.kind {
                case .applicationOrComment:
                    // Loop count was already declared by the first segment.
                    continue
                case .otherExtension:
                    try handle.write(contentsOf: Data(segment.bytes[block.range]))
                case .image(let hasLocalColorTable):
                    if hasLocalColorTable || segment.globalColorTable.isEmpty {
                        try handle.write(contentsOf: Data(segment.bytes[block.range]))
                    } else {
                        // 0x2C + position/size (8 bytes) + packed byte, then the pixel data.
                        let start = block.range.lowerBound
                        var descriptor = Array(segment.bytes[start..<(start + 10)])
                        descriptor[9] = (descriptor[9] & 0b0100_0000) | 0b1000_0000 | segment.globalColorTableSizeBits
                        try handle.write(contentsOf: Data(descriptor))
                        try handle.write(contentsOf: Data(segment.globalColorTable))
                        try handle.write(contentsOf: Data(segment.bytes[(start + 10)..<block.range.upperBound]))
                    }
                }
            }
        }

        try handle.write(contentsOf: Data([0x3B]))
    }

    private struct Block {
        enum Kind {
            case applicationOrComment
            case otherExtension
            case image(hasLocalColorTable: Bool)
        }

        let kind: Kind
        let range: Range<Int>
    }

    private struct SegmentReader {
        let bytes: [UInt8]
        let canvasWidth: Int
        let canvasHeight: Int
        let globalColorTable: ArraySlice<UInt8>
        let globalColorTableSizeBits: UInt8
        let firstBlockOffset: Int

        init(url: URL) throws {
            let data = try Data(contentsOf: url)
            bytes = [UInt8](data)
            guard bytes.count > 13, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 else {
                throw Self.malformed
            }
            canvasWidth = Int(bytes[6]) | Int(bytes[7]) << 8
            canvasHeight = Int(bytes[8]) | Int(bytes[9]) << 8
            let packed = bytes[10]
            if packed & 0x80 != 0 {
                let tableLength = 3 * (2 << Int(packed & 0x07))
                guard bytes.count >= 13 + tableLength else { throw Self.malformed }
                globalColorTable = bytes[13..<(13 + tableLength)]
                globalColorTableSizeBits = packed & 0x07
                firstBlockOffset = 13 + tableLength
            } else {
                globalColorTable = []
                globalColorTableSizeBits = 0
                firstBlockOffset = 13
            }
        }

        /// All blocks between the header and the trailer.
        func blocks() throws -> [Block] {
            var result: [Block] = []
            var index = firstBlockOffset
            while index < bytes.count {
                switch bytes[index] {
                case 0x3B:
                    return result
                case 0x21:
                    guard index + 1 < bytes.count else { throw Self.malformed }
                    let label = bytes[index + 1]
                    let end = try endOfSubBlocks(startingAt: index + 2)
                    let kind: Block.Kind = (label == 0xFF || label == 0xFE) ? .applicationOrComment : .otherExtension
                    result.append(Block(kind: kind, range: index..<end))
                    index = end
                case 0x2C:
                    guard index + 10 < bytes.count else { throw Self.malformed }
                    let packed = bytes[index + 9]
                    let hasLocalTable = packed & 0x80 != 0
                    var cursor = index + 10
                    if hasLocalTable {
                        cursor += 3 * (2 << Int(packed & 0x07))
                    }
                    cursor += 1 // LZW minimum code size
                    let end = try endOfSubBlocks(startingAt: cursor)
                    result.append(Block(kind: .image(hasLocalColorTable: hasLocalTable), range: index..<end))
                    index = end
                default:
                    throw Self.malformed
                }
            }
            // A missing trailer is tolerated: every complete block was still read.
            return result
        }

        /// Sub-blocks are `[length][length bytes]...` ending with a zero length. Returns the offset after the terminator.
        private func endOfSubBlocks(startingAt start: Int) throws -> Int {
            var cursor = start
            while true {
                guard cursor < bytes.count else { throw Self.malformed }
                let length = Int(bytes[cursor])
                cursor += 1
                if length == 0 { return cursor }
                cursor += length
            }
        }

        private static var malformed: VideoPostProcessingError {
            .gifExportFailed(reason: "An intermediate GIF segment could not be read.")
        }
    }
}
