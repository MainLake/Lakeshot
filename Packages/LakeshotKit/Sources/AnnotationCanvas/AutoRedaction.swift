import CoreDomain
import CoreGraphics
import LakeshotDesignSystem
import SwiftUI

/// Injected analysis function (OCR + detection) so `AnnotationCanvas` stays free of system adapters.
public typealias SensitiveRegionScanner = @Sendable (CGImage) async throws -> [SensitiveRegion]

/// Turns detected sensitive regions into opaque `.redact` annotation items.
public enum AutoRedactionPlanner {
    /// - Parameters:
    ///   - imageSize: pixel size of the analysed image (margins are proportional to the text height).
    ///   - existingItems: regions already fully covered by one of these `.redact` items are skipped,
    ///     so pressing Auto-Redact twice does not stack duplicates.
    /// - Returns: the new items plus the regions they cover (for the summary).
    public static func plan(
        regions: [SensitiveRegion],
        imageSize: CGSize,
        existingItems: [AnnotationItem] = [],
        color: RGBAColor = .inkBlack
    ) -> (items: [AnnotationItem], covered: [SensitiveRegion]) {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        var covers = existingItems.filter { $0.tool == .redact }.map(\.boundingRect)
        var items: [AnnotationItem] = []
        var covered: [SensitiveRegion] = []

        for region in regions {
            // Small margin so ascenders/descenders and OCR box slack are covered too.
            let textHeightPx = region.normalizedRect.height * imageSize.height
            let marginX = imageSize.width > 0 ? (textHeightPx * 0.30) / imageSize.width : 0
            let marginY = region.normalizedRect.height * 0.22
            let rect = region.normalizedRect.insetBy(dx: -marginX, dy: -marginY).intersection(unit)
            guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
            if covers.contains(where: { $0.insetBy(dx: -0.0005, dy: -0.0005).contains(rect) }) { continue }

            items.append(
                AnnotationItem(
                    tool: .redact,
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY),
                    color: color
                )
            )
            covers.append(rect)
            covered.append(region)
        }
        return (items, covered)
    }
}

/// "Auto-Redact" control for the Annotation Studio inspector bar: scans the original capture,
/// hands the new redaction items to the studio and shows a one-line summary.
struct AutoRedactButton: View {
    let image: CGImage
    let existingItems: [AnnotationItem]
    let scanner: SensitiveRegionScanner
    let onRedactions: ([AnnotationItem]) -> Void

    @State private var isScanning = false
    @State private var statusMessage: String?

    var body: some View {
        HStack(spacing: 7) {
            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(statusMessage)
            }

            Button {
                runScan()
            } label: {
                HStack(spacing: 5) {
                    if isScanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "eye.slash.fill")
                            .foregroundStyle(LakeshotTheme.accentPrimary)
                    }
                    Text("Auto-Redact")
                }
            }
            .controlSize(.small)
            .disabled(isScanning)
            .help("Find emails, phone numbers, card numbers, IP addresses, passwords and tokens with on-device OCR and cover them with opaque boxes. Each box can be undone or moved.")
        }
    }

    private func runScan() {
        isScanning = true
        statusMessage = nil
        let image = image
        let scanner = scanner
        Task { @MainActor in
            defer { isScanning = false }
            do {
                let regions = try await scanner(image)
                let plan = AutoRedactionPlanner.plan(
                    regions: regions,
                    imageSize: CGSize(width: image.width, height: image.height),
                    existingItems: existingItems
                )
                if plan.items.isEmpty {
                    statusMessage = regions.isEmpty ? "Nothing sensitive found" : "Nothing new to redact"
                } else {
                    onRedactions(plan.items)
                    statusMessage = plan.covered.redactionSummary
                }
            } catch {
                statusMessage = "Text recognition failed"
            }
        }
    }
}
