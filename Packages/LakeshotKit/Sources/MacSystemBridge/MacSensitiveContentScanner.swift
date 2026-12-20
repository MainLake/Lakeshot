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
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = ["en-US", "es-ES"]

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])

            let fragments: [SensitiveTextFragment] = (request.results ?? []).compactMap { observation in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                return SensitiveTextFragment(
                    text: candidate.string,
                    normalizedRect: Self.topLeftRect(fromVision: observation.boundingBox),
                    rectResolver: { range in
                        guard let box = try? candidate.boundingBox(for: range)?.boundingBox else { return nil }
                        return Self.topLeftRect(fromVision: box)
                    }
                )
            }
            return SensitiveDataDetector().detect(in: fragments)
        }.value
    }

    /// Vision uses a bottom-left normalized origin; the editor uses top-left.
    private static func topLeftRect(fromVision box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1.0 - box.maxY, width: box.width, height: box.height)
    }
}
