import CoreDomain
import CoreGraphics
import Foundation
import Testing

@Suite("CaptureScreenUseCase Domain Tests")
struct CaptureScreenUseCaseTests {
    @Test("Cropping frozen Retina display snapshot scales point selection to exact Retina pixel bounds")
    func cropAreaScalesPointsToRetinaPixels() async throws {
        let engine = StubCaptureEngine()
        let exporter = SpyExportService()
        let repo = InMemorySettingsRepo(settings: LakeshotSettings(copyToClipboardAutomatically: true))

        let useCase = CaptureScreenUseCase(
            captureEngine: engine,
            exportService: exporter,
            settingsRepository: repo
        )

        let snapshot = try await useCase.prepareFreezeFrame()
        let cropped = try useCase.cropArea(
            from: snapshot,
            selectionRectInPoints: CGRect(x: 10, y: 20, width: 120, height: 80)
        )

        #expect(cropped.pixelWidth == 240)
        #expect(cropped.pixelHeight == 160)
        #expect(cropped.mode == .area)
        #expect(exporter.clipboardCopyCount == 1)
    }

    @Test("Rejects out-of-bounds area selection cleanly with typed domain error")
    func cropAreaRejectsOutOfBoundsSelection() async throws {
        let engine = StubCaptureEngine()
        let exporter = SpyExportService()
        let repo = InMemorySettingsRepo(settings: LakeshotSettings(copyToClipboardAutomatically: false))

        let useCase = CaptureScreenUseCase(
            captureEngine: engine,
            exportService: exporter,
            settingsRepository: repo
        )

        let snapshot = try await useCase.prepareFreezeFrame()
        #expect(throws: LakeshotError.self) {
            _ = try useCase.cropArea(
                from: snapshot,
                selectionRectInPoints: CGRect(x: 9000, y: 9000, width: 50, height: 50)
            )
        }
        #expect(exporter.clipboardCopyCount == 0)
    }

    @Test("Fractional Retina selection clips against the bottom and right edges")
    func clippedCrop() async throws {
        let exporter = SpyExportService()
        let useCase = CaptureScreenUseCase(captureEngine: StubCaptureEngine(), exportService: exporter,
            settingsRepository: InMemorySettingsRepo(settings: LakeshotSettings(copyToClipboardAutomatically: false)))
        let snapshot = try await useCase.prepareFreezeFrame()
        let crop = try useCase.cropArea(from: snapshot,
            selectionRectInPoints: CGRect(x: 398.75, y: 296.25, width: 10, height: 20))
        #expect(crop.pixelWidth == 3)
        #expect(crop.pixelHeight == 8)
        #expect(exporter.clipboardCopyCount == 0)
    }

    @Test("An automatic clipboard failure is reported once and preserves the screenshot")
    func copyFailure() async throws {
        let exporter = SpyExportService()
        exporter.failCopy = true
        var useCase = CaptureScreenUseCase(captureEngine: StubCaptureEngine(), exportService: exporter,
            settingsRepository: InMemorySettingsRepo(settings: LakeshotSettings(copyToClipboardAutomatically: true)))
        try await confirmation("Copy error") { confirmed in
            useCase.onAutomaticCopyFailure = { error in
                if case LakeshotError.exportFailed = error { confirmed() }
            }
            let result = try await useCase.captureFullscreen()
            #expect(result.pixelWidth == 800)
        }
    }

    @Test("Multi-window capture forwards layout style and copies result when configured")
    func multiWindowCaptureUsesLayoutStyle() async throws {
        let engine = StubCaptureEngine()
        let exporter = SpyExportService()
        let repo = InMemorySettingsRepo(settings: LakeshotSettings(copyToClipboardAutomatically: true))

        let useCase = CaptureScreenUseCase(
            captureEngine: engine,
            exportService: exporter,
            settingsRepository: repo
        )

        let artifact = try await useCase.captureMultipleWindows(
            windowIDs: [101, 202],
            layout: .sideBySide
        )
        #expect(artifact.mode == .multiWindow)
        #expect(engine.lastRequestedLayout == .sideBySide)
        #expect(exporter.clipboardCopyCount == 1)
    }
}

// MARK: - Pure Swift Test Doubles (Zero Framework Coupling)

private final class StubCaptureEngine: ScreenCaptureEngineProtocol, @unchecked Sendable {
    var lastRequestedLayout: MultiWindowLayoutStyle?

    func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot {
        FrozenDisplaySnapshot(
            displayID: 1,
            image: Self.makeTestImage(width: 800, height: 600),
            displayFrame: CGRect(x: 0, y: 0, width: 400, height: 300),
            scaleFactor: 2.0,
            visibleWindows: []
        )
    }

    func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] {
        [
            WindowDescriptor(
                id: 101,
                title: "Document",
                ownerName: "Notes",
                bundleIdentifier: "com.apple.Notes",
                frame: CGRect(x: 0, y: 0, width: 500, height: 400),
                layer: 0,
                thumbnail: Self.makeTestImage(width: 200, height: 150)
            )
        ]
    }

    func captureActiveDisplay() async throws -> CapturedArtifact {
        CapturedArtifact(image: Self.makeTestImage(width: 800, height: 600), mode: .activeDisplay)
    }

    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact {
        CapturedArtifact(image: Self.makeTestImage(width: 400, height: 300), mode: .singleWindow)
    }

    func captureMultipleWindows(
        windowIDs: [UInt32],
        layout: MultiWindowLayoutStyle,
        includeShadow: Bool
    ) async throws -> CapturedArtifact {
        lastRequestedLayout = layout
        return CapturedArtifact(image: Self.makeTestImage(width: 900, height: 450), mode: .multiWindow)
    }

    func listCapturableApplications() async throws -> [CapturableApplication] {
        []
    }

    private static func makeTestImage(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }
}

private final class SpyExportService: ClipboardAndExportServiceProtocol, @unchecked Sendable {
    var clipboardCopyCount = 0

    var failCopy = false

    func copyImageToClipboard(_ artifact: CapturedArtifact) throws {
        if failCopy { throw LakeshotError.exportFailed(reason: "test") }
        clipboardCopyCount += 1
    }

    func copyPlainTextToClipboard(_ text: String) {}

    func saveArtifact(_ artifact: CapturedArtifact, format: ImageExportFormat, directoryURL: URL) throws -> URL {
        directoryURL.appendingPathComponent("test.png")
    }

    func writeTemporaryDragFile(_ artifact: CapturedArtifact, format: ImageExportFormat) throws -> URL {
        URL(fileURLWithPath: "/tmp/test.png")
    }

    func recognizeTextOffline(in image: CGImage) async throws -> String {
        "Sample OCR"
    }

    func recognizeTextBlocksOffline(in image: CGImage) async throws -> [OCRTextBlock] {
        [OCRTextBlock(text: "Sample OCR", normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.1))]
    }

    func locateSensitiveRegions(in image: CGImage) async throws -> [SensitiveRegion] {
        []
    }
}

private final class InMemorySettingsRepo: SettingsRepositoryProtocol, @unchecked Sendable {
    var settings: LakeshotSettings

    init(settings: LakeshotSettings) {
        self.settings = settings
    }

    func loadSettings() -> LakeshotSettings { settings }
    func saveSettings(_ settings: LakeshotSettings) { self.settings = settings }
}
