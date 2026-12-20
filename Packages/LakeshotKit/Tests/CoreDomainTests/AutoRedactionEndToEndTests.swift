import AnnotationCanvas
import AppKit
import CoreDomain
import CoreGraphics
import Foundation
import MacSystemBridge
import Testing
import Vision

@Suite("Auto-Redact end-to-end (OCR + detector + renderer)")
struct AutoRedactionEndToEndTests {
    static let email = "maria.lopez@lakeshot.dev"
    static let token = "ghp_R8kT2mQ9xW4vB7nL3pZ6sD1fH5jC0aYeUiOq"

    @Test("Email, token and large-font password are unreadable after Auto-Redact; the rest of each line survives")
    func redactsSensitiveTextAndKeepsTheRest() async throws {
        let image = Self.makeImage(width: 2000, height: 1000, entries: [
            ("Quarterly report ready", CGPoint(x: 80, y: 860), 44),
            ("Contact \(Self.email) today", CGPoint(x: 80, y: 700), 44),
            ("Deploy \(Self.token)", CGPoint(x: 80, y: 540), 36),
            ("password: Tr0ub4dor", CGPoint(x: 80, y: 330), 120),
            ("Build 2026-12-19 v0.2.3 at 1920x1080", CGPoint(x: 80, y: 120), 44)
        ])
        let service = MacClipboardAndExportService(pasteboardName: NSPasteboard.Name("com.mainlake.lakeshot.test.redact.\(UUID().uuidString)"))

        // Sanity: before redaction the OCR really does read the secrets.
        let before = try Self.ocr(image).joined(separator: "\n")
        #expect(before.contains(Self.email))
        #expect(before.contains("ub4dor"))

        let regions = try await service.locateSensitiveRegions(in: image)
        #expect(regions.map(\.category).sorted { $0.rawValue < $1.rawValue } == [.email, .password, .secretToken])
        #expect(regions.redactionSummary == "Redacted 1 email, 1 token, 1 password")

        // Regions hug the match instead of the whole OCR line.
        let emailRegion = try #require(regions.first { $0.category == .email })
        #expect(emailRegion.normalizedRect.minX > 0.12)
        #expect(emailRegion.normalizedRect.width < 0.42)

        let plan = AutoRedactionPlanner.plan(
            regions: regions,
            imageSize: CGSize(width: image.width, height: image.height)
        )
        #expect(plan.items.count == 3)
        #expect(plan.items.allSatisfy { $0.tool == .redact })
        let redacted = AnnotationRenderer().render(baseImage: image, items: plan.items)

        // Irreversible: every pixel inside each redaction box is the same opaque ink colour.
        for item in plan.items {
            #expect(Self.distinctColors(in: redacted, normalizedRect: item.boundingRect.insetBy(dx: 0.002, dy: 0.004)) == 1)
        }

        // Neither the accurate pass nor the app's regular fast OCR can read the data any more.
        let accurate = try Self.ocr(redacted).joined(separator: "\n")
        let fast = try await service.recognizeTextOffline(in: redacted)
        for text in [accurate, fast] {
            let lowered = text.lowercased()
            for secret in ["maria", "lopez", "@", "lakeshot.dev", "ghp", "r8kt2", "h5jc0", "tr0ub", "troub", "4dor"] {
                #expect(!lowered.contains(secret), "\"\(secret)\" is still readable in: \(text)")
            }
        }
        for kept in ["Quarterly report ready", "Contact", "today", "Deploy", "password", "2026-12-19", "1920x1080"] {
            #expect(accurate.contains(kept), "\"\(kept)\" should still be readable in: \(accurate)")
        }

        // A second pass over the same capture adds nothing new.
        let again = AutoRedactionPlanner.plan(
            regions: regions,
            imageSize: CGSize(width: image.width, height: image.height),
            existingItems: plan.items
        )
        #expect(again.items.isEmpty)
    }

    @Test("A capture without sensitive text produces no redactions")
    func nothingSensitiveFound() async throws {
        let image = Self.makeImage(width: 1600, height: 500, entries: [
            ("Release notes for version 0.3.0", CGPoint(x: 80, y: 360), 44),
            ("Updated 2026-12-19 at 10:30:45", CGPoint(x: 80, y: 220), 44),
            ("Resolution 1920x1080 at 60 FPS", CGPoint(x: 80, y: 80), 44)
        ])
        let regions = try await MacClipboardAndExportService().locateSensitiveRegions(in: image)
        #expect(regions.isEmpty, "unexpected: \(regions)")
        #expect(regions.redactionSummary == "Nothing sensitive found")
    }

    /// Guards the reason Auto-Redact uses opaque boxes: the Pixel tool leaves large text machine-readable.
    @Test("Opaque redaction hides large text that the Pixel tool leaves readable")
    func opaqueRedactionBeatsPixelateOnLargeText() throws {
        let image = Self.makeImage(width: 1200, height: 700, entries: [
            ("HELLO WORLD", CGPoint(x: 60, y: 560), 40),
            ("SECRET 4829", CGPoint(x: 60, y: 250), 120)
        ])
        let area = (start: CGPoint(x: 0.0, y: 0.35), end: CGPoint(x: 1.0, y: 1.0))
        let redacted = AnnotationRenderer().render(
            baseImage: image,
            items: [AnnotationItem(tool: .redact, startPoint: area.start, endPoint: area.end, color: .inkBlack)]
        )
        #expect(try Self.ocr(redacted) == ["HELLO WORLD"])
        #expect(Self.distinctColors(in: redacted, normalizedRect: CGRect(x: 0, y: 0.36, width: 1, height: 0.63)) == 1)
    }

    // MARK: - Helpers

    static func ocr(_ image: CGImage) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = ["en-US", "es-ES"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    /// Number of distinct RGBA values inside a top-left normalized rect of `image`.
    static func distinctColors(in image: CGImage, normalizedRect: CGRect) -> Int {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Bitmap rows are stored top-down, matching the normalized top-left rect.
        let x0 = max(0, Int((normalizedRect.minX * CGFloat(width)).rounded(.up)))
        let x1 = min(width, Int(normalizedRect.maxX * CGFloat(width)))
        let y0 = max(0, Int((normalizedRect.minY * CGFloat(height)).rounded(.up)))
        let y1 = min(height, Int(normalizedRect.maxY * CGFloat(height)))
        var seen = Set<UInt32>()
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * width + x) * 4
                seen.insert(UInt32(pixels[i]) << 24 | UInt32(pixels[i + 1]) << 16 | UInt32(pixels[i + 2]) << 8 | UInt32(pixels[i + 3]))
            }
        }
        return seen.count
    }

    static func makeImage(width: Int, height: Int, entries: [(String, CGPoint, CGFloat)]) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (text, position, fontSize) in entries {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: NSColor.black
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            ctx.textPosition = position
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()!
    }
}
