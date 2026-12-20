import CoreGraphics
import Foundation

/// Single-responsibility Use Case orchestrating still captures, cropping, multi-window layouts, and clipboard defaults.
public struct CaptureScreenUseCase: Sendable {
    private let captureEngine: ScreenCaptureEngineProtocol
    private let exportService: ClipboardAndExportServiceProtocol
    private let settingsRepository: SettingsRepositoryProtocol

    /// A failed automatic copy must still leave the capture available for preview or saving.
    public var onAutomaticCopyFailure: (@Sendable (Error) -> Void)?

    public init(
        captureEngine: ScreenCaptureEngineProtocol,
        exportService: ClipboardAndExportServiceProtocol,
        settingsRepository: SettingsRepositoryProtocol
    ) {
        self.captureEngine = captureEngine
        self.exportService = exportService
        self.settingsRepository = settingsRepository
    }

    public func prepareFreezeFrame() async throws -> FrozenDisplaySnapshot {
        try await captureEngine.prepareFrozenDisplaySnapshot()
    }

    public func listOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] {
        try await captureEngine.fetchOpenWindowsWithThumbnails()
    }

    public func captureFullscreen() async throws -> CapturedArtifact {
        let artifact = try await captureEngine.captureActiveDisplay()
        applyPostCaptureDefaults(to: artifact)
        return artifact
    }

    /// Crops directly from the already-frozen GPU/CGImage texture in < 1ms without re-querying ScreenCaptureKit.
    /// Pass `copyToClipboard = false` when cropping specifically for OCR so the image never overwrites extracted text!
    public func cropArea(
        from snapshot: FrozenDisplaySnapshot,
        selectionRectInPoints: CGRect,
        copyToClipboard: Bool = true
    ) throws -> CapturedArtifact {
        let scale = snapshot.scaleFactor
        let pixelRect = CGRect(
            x: (selectionRectInPoints.origin.x * scale).rounded(.down),
            y: (selectionRectInPoints.origin.y * scale).rounded(.down),
            width: max(1, (selectionRectInPoints.size.width * scale).rounded(.up)),
            height: max(1, (selectionRectInPoints.size.height * scale).rounded(.up))
        )

        let imageBounds = CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height)
        let clampedRect = pixelRect.intersection(imageBounds)

        guard !clampedRect.isNull, !clampedRect.isEmpty,
              let cropped = snapshot.image.cropping(to: clampedRect) else {
            throw LakeshotError.captureFailed(reason: "Selected area is outside display bounds.")
        }

        let artifact = CapturedArtifact(
            image: cropped,
            mode: .area,
            scaleFactor: snapshot.scaleFactor
        )
        if copyToClipboard {
            applyPostCaptureDefaults(to: artifact)
        }
        return artifact
    }

    public func captureSingleWindow(windowID: UInt32) async throws -> CapturedArtifact {
        let settings = settingsRepository.loadSettings()
        let artifact = try await captureEngine.captureWindow(
            windowID: windowID,
            includeShadow: settings.includeWindowShadow
        )
        applyPostCaptureDefaults(to: artifact)
        return artifact
    }

    public func captureMultipleWindows(
        windowIDs: [UInt32],
        layout: MultiWindowLayoutStyle = .sideBySide
    ) async throws -> CapturedArtifact {
        let settings = settingsRepository.loadSettings()
        let artifact = try await captureEngine.captureMultipleWindows(
            windowIDs: windowIDs,
            layout: layout,
            includeShadow: settings.includeWindowShadow
        )
        applyPostCaptureDefaults(to: artifact)
        return artifact
    }

    private func applyPostCaptureDefaults(to artifact: CapturedArtifact) {
        let settings = settingsRepository.loadSettings()
        if settings.copyToClipboardAutomatically {
            do { try exportService.copyImageToClipboard(artifact) }
            catch { onAutomaticCopyFailure?(error) }
        }
    }
}
