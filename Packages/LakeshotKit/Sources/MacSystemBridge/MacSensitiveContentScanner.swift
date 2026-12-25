import CoreDomain
import CoreGraphics
import Foundation
import Vision

extension MacClipboardAndExportService {
    /// Offline OCR tuned for Auto-Redact, followed by `SensitiveDataDetector`.
    ///
    /// Differs from `recognizeTextBlocksOffline` on purpose: `.accurate` without language correction,
    /// because `.fast` misreads random tokens and correction "fixes" them into words; and every match
    /// is mapped through `VNRecognizedText.boundingBox(for:)` so only the match is covered, not the line.
    public func locateSensitiveRegions(in image: CGImage) async throws -> [SensitiveRegion] {
        try await Task.detached(priority: .userInitiated) {
            let parts = try TextRecognizer.observations(in: image) { request in
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                request.automaticallyDetectsLanguage = false
                request.recognitionLanguages = ["en-US", "es-ES"]
            }
            let size = CGSize(width: image.width, height: image.height)
            // Each tile is scanned completely: covering something twice is harmless, missing it is not.
            let regions = parts.flatMap { part in
                let normalized: (CGRect) -> CGRect = { box in
                    let rect = TextRecognizer.pixelRect(box, in: part.tile)
                    return CGRect(
                        x: rect.minX / size.width, y: rect.minY / size.height,
                        width: rect.width / size.width, height: rect.height / size.height
                    )
                }
                return SensitiveDataDetector().detect(in: zip(part.texts, part.boxes).map { text, box in
                    SensitiveTextFragment(
                        text: text.string,
                        normalizedRect: normalized(box),
                        rectResolver: { range in (try? text.boundingBox(for: range)?.boundingBox).map(normalized) }
                    )
                })
            }
            return parts.count > 1 ? Self.withoutRepeats(regions) : regions
        }.value
    }

    /// Keeps the larger region when neighbor tiles found the same data.
    static func withoutRepeats(_ regions: [SensitiveRegion]) -> [SensitiveRegion] {
        var kept: [SensitiveRegion] = []
        for region in regions.sorted(by: { $0.normalizedRect.width > $1.normalizedRect.width }) {
            let rect = region.normalizedRect
            let isRepeat = kept.contains { other in
                let shared = other.normalizedRect.intersection(rect)
                return other.category == region.category && !shared.isNull
                    && shared.width * shared.height > 0.7 * rect.width * rect.height
            }
            if !isRepeat { kept.append(region) }
        }
        return kept
    }
}
