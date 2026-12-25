import CoreDomain
import CoreGraphics
import Foundation
import Vision

/// Vision shrinks its input, so small text in 5K/6K screens and tall scrolling captures is not found at all.
/// Large images are read in overlapping tiles instead.
struct RecognitionTile: Equatable {
    /// Pixels handed to Vision (top-left origin).
    let crop: CGRect
    /// Part of the crop this tile answers for. The cores of all tiles cover the image exactly once.
    let core: CGRect

    /// Vision reads images up to this size reliably as a whole.
    static let wholeImageLimit = CGSize(width: 3840, height: 2160)
    /// Measured on 5K, 6K and tall captures: larger tiles miss lines, smaller ones only take longer.
    static let maximumSize = CGSize(width: 2048, height: 1536)
    /// Wide enough for a long web address or email to be complete in at least one tile.
    static let overlap: CGFloat = 640

    static func tiles(width: Int, height: Int) -> [RecognitionTile] {
        let size = CGSize(width: width, height: height)
        guard size.width > wholeImageLimit.width || size.height > wholeImageLimit.height else {
            let whole = CGRect(origin: .zero, size: size)
            return [RecognitionTile(crop: whole, core: whole)]
        }
        let columns = spans(length: CGFloat(width), maximum: maximumSize.width)
        let rows = spans(length: CGFloat(height), maximum: maximumSize.height)
        return rows.flatMap { row in
            columns.map { column in
                RecognitionTile(
                    crop: CGRect(x: column.crop.lowerBound, y: row.crop.lowerBound, width: column.crop.length, height: row.crop.length),
                    core: CGRect(x: column.core.lowerBound, y: row.core.lowerBound, width: column.core.length, height: row.core.length)
                )
            }
        }
    }

    private static func spans(length: CGFloat, maximum: CGFloat) -> [(crop: Range<CGFloat>, core: Range<CGFloat>)] {
        guard length > maximum else { return [(0..<length, 0..<length)] }
        let count = Int(((length - overlap) / (maximum - overlap)).rounded(.up))
        let step = (length - maximum) / CGFloat(count - 1)
        let starts = (0..<count).map { (CGFloat($0) * step).rounded(.down) }
        return starts.enumerated().map { index, start in
            let end = min(length, start + maximum)
            let coreStart = index == 0 ? 0 : (start + starts[index - 1] + maximum) / 2
            let coreEnd = index == count - 1 ? length : (starts[index + 1] + end) / 2
            return (start..<end, coreStart..<coreEnd)
        }
    }
}

private extension Range where Bound == CGFloat {
    var length: CGFloat { upperBound - lowerBound }
}

enum TextRecognizer {
    struct Line {
        var text: String
        /// Pixels in the whole image (top-left origin).
        var rect: CGRect
        var confidence: Float
        fileprivate var continuesLeft = false
        fileprivate var continuesRight = false
    }

    /// - Parameter configure: sets level and languages on each request.
    static func observations(
        in image: CGImage, configure: (VNRecognizeTextRequest) -> Void
    ) throws -> [(tile: RecognitionTile, texts: [VNRecognizedText], boxes: [CGRect])] {
        let tiles = RecognitionTile.tiles(width: image.width, height: image.height)
        return try tiles.compactMap { tile in
            try Task.checkCancellation()
            guard let part = tiles.count == 1 ? image : image.cropping(to: tile.crop) else { return nil }
            let request = VNRecognizeTextRequest()
            configure(request)
            try VNImageRequestHandler(cgImage: part, options: [:]).perform([request])
            let found = (request.results ?? []).compactMap { observation in
                observation.topCandidates(1).first.map { ($0, observation.boundingBox) }
            }
            return (tile, found.map(\.0), found.map(\.1))
        }
    }

    static func lines(
        in image: CGImage, configure: (VNRecognizeTextRequest) -> Void
    ) throws -> [Line] {
        let parts = try observations(in: image, configure: configure)
        guard parts.count > 1 else {
            return parts.flatMap { part in
                zip(part.texts, part.boxes).map {
                    Line(text: $0.string, rect: pixelRect($1, in: part.tile), confidence: $0.confidence)
                }
            }
        }
        return join(parts.flatMap { part in
            zip(part.texts, part.boxes).compactMap { ownedPart(of: $0, box: $1, tile: part.tile) }
        })
    }

    /// Bottom-left normalized box of a tile to top-left pixels of the whole image.
    static func pixelRect(_ box: CGRect, in tile: RecognitionTile) -> CGRect {
        CGRect(
            x: tile.crop.minX + box.minX * tile.crop.width,
            y: tile.crop.minY + (1 - box.maxY) * tile.crop.height,
            width: box.width * tile.crop.width,
            height: box.height * tile.crop.height
        )
    }

    /// Words whose center is in the tile's core. Neighbor tiles answer for the rest.
    private static func ownedPart(of text: VNRecognizedText, box: CGRect, tile: RecognitionTile) -> Line? {
        let whole = pixelRect(box, in: tile)
        guard whole.midY >= tile.core.minY, whole.midY < tile.core.maxY else { return nil }
        if whole.minX >= tile.core.minX, whole.maxX <= tile.core.maxX {
            return Line(text: text.string, rect: whole, confidence: text.confidence)
        }
        var line: Line?
        var continuesLeft = false
        for word in text.string.split(whereSeparator: \.isWhitespace) {
            guard let wordBox = (try? text.boundingBox(for: word.startIndex..<word.endIndex))?.boundingBox else { continue }
            let rect = pixelRect(wordBox, in: tile)
            if rect.midX < tile.core.minX {
                continuesLeft = true
            } else if rect.midX >= tile.core.maxX {
                line?.continuesRight = true
                break
            } else if var longer = line {
                longer.text += " " + word
                longer.rect = longer.rect.union(rect)
                line = longer
            } else {
                line = Line(text: String(word), rect: rect, confidence: text.confidence, continuesLeft: continuesLeft)
            }
        }
        return line
    }

    /// Puts back together the lines that cross from one tile to the next.
    private static func join(_ pieces: [Line]) -> [Line] {
        var result: [Line] = []
        for piece in pieces.sorted(by: { $0.rect.minX < $1.rect.minX }) {
            if piece.continuesLeft, let index = result.firstIndex(where: {
                $0.continuesRight && abs($0.rect.midY - piece.rect.midY) < min($0.rect.height, piece.rect.height) / 2
                    && abs(piece.rect.minX - $0.rect.maxX) < 2 * max($0.rect.height, piece.rect.height)
            }) {
                result[index].text += " " + piece.text
                result[index].rect = result[index].rect.union(piece.rect)
                result[index].confidence = min(result[index].confidence, piece.confidence)
                result[index].continuesRight = piece.continuesRight
            } else {
                result.append(piece)
            }
        }
        return result
    }
}
