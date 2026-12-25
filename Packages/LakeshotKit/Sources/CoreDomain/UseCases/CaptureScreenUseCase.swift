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

    public func prepareFreezeFrames() async throws -> [FrozenDisplaySnapshot] {
        try await captureEngine.prepareFrozenDisplaySnapshots()
    }

    /// One image with every connected display in its real arrangement.
    public func captureAllDisplays() async throws -> CapturedArtifact {
        let snapshots = try await captureEngine.prepareFrozenDisplaySnapshots()
        let artifact = try Self.compose(snapshots)
        applyPostCaptureDefaults(to: artifact)
        return artifact
    }

    /// Displays with different scales are drawn at the highest one, so none loses detail.
    static func compose(_ snapshots: [FrozenDisplaySnapshot]) throws -> CapturedArtifact {
        guard let first = snapshots.first else { throw LakeshotError.noDisplayAvailable }
        let scale = snapshots.map(\.scaleFactor).max() ?? first.scaleFactor
        if snapshots.count == 1 {
            return CapturedArtifact(image: first.image, mode: .allDisplays, scaleFactor: scale)
        }
        let desktop = snapshots.reduce(CGRect.null) { $0.union($1.displayFrame) }
        guard let context = CGContext(
            data: nil,
            width: Int((desktop.width * scale).rounded(.up)),
            height: Int((desktop.height * scale).rounded(.up)),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw LakeshotError.captureFailed(reason: "Not enough memory to combine the displays.")
        }
        context.interpolationQuality = .high
        for snapshot in snapshots {
            // Display frames and CGContext share a bottom-left origin. Gaps between displays stay transparent.
            let frame = snapshot.displayFrame
            context.draw(snapshot.image, in: CGRect(
                x: (frame.minX - desktop.minX) * scale,
                y: (frame.minY - desktop.minY) * scale,
                width: frame.width * scale,
                height: frame.height * scale
            ))
        }
        guard let image = context.makeImage() else {
            throw LakeshotError.captureFailed(reason: "Could not combine the displays.")
        }
        return CapturedArtifact(image: image, mode: .allDisplays, scaleFactor: scale)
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
        // Outward rounding: every pixel touched by the selection is included.
        let pixelRect = CGRect(
            x: selectionRectInPoints.minX * scale,
            y: selectionRectInPoints.minY * scale,
            width: selectionRectInPoints.width * scale,
            height: selectionRectInPoints.height * scale
        ).integral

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
