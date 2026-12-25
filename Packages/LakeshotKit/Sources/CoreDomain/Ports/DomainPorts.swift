import CoreGraphics
import Foundation

/// Frozen display snapshot used for zero-latency 120Hz area/window selection.
public struct FrozenDisplaySnapshot: Sendable {
    public let displayID: UInt32
    public let image: CGImage
    public let displayFrame: CGRect
    public let scaleFactor: CGFloat
    public let visibleWindows: [WindowDescriptor]

    public init(
        displayID: UInt32,
        image: CGImage,
        displayFrame: CGRect,
        scaleFactor: CGFloat,
        visibleWindows: [WindowDescriptor]
    ) {
        self.displayID = displayID
        self.image = image
        self.displayFrame = displayFrame
        self.scaleFactor = scaleFactor
        self.visibleWindows = visibleWindows
    }
}

// MARK: - Driven Ports (Implemented by Infrastructure Adapters)

public protocol ScreenCaptureEngineProtocol: Sendable {
    /// Instant snapshot of the active display along with window geometry for freeze-frame selection.
    func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot
    /// Snapshots of every connected display, active display first, so a selection can start on any of them.
    func prepareFrozenDisplaySnapshots() async throws -> [FrozenDisplaySnapshot]
    /// Lists all capturable windows (even those covered behind full-screen/maximized apps) with live preview thumbnails.
    func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor]
    /// Captures the entire active display directly via GPU-backed ScreenCaptureKit.
    func captureActiveDisplay() async throws -> CapturedArtifact
    /// Captures a specific single window with optional macOS shadow (works even if covered by other windows).
    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact
    /// Captures and arranges multiple windows simultaneously using the chosen studio layout.
    func captureMultipleWindows(
        windowIDs: [UInt32],
        layout: MultiWindowLayoutStyle,
        includeShadow: Bool
    ) async throws -> CapturedArtifact
    /// Lists running applications that can emit audio for per-app audio recording.
    func listCapturableApplications() async throws -> [CapturableApplication]
}

public extension ScreenCaptureEngineProtocol {
    func prepareFrozenDisplaySnapshots() async throws -> [FrozenDisplaySnapshot] {
        [try await prepareFrozenDisplaySnapshot()]
    }
}

public protocol ScreenRecordingEngineProtocol: Sendable {
    var isRecording: Bool { get async }
    func availableMicrophones() async -> [AudioInputDevice]
    func startRecording(
        target: RecordingTarget,
        configuration: RecordingConfiguration,
        outputDirectoryURL: URL
    ) async throws
    /// Stops recording and returns all produced video file URLs (1 file for single/composed, 2+ files for separate ISO recording).
    func stopRecording() async throws -> [URL]
    /// `handler` runs when macOS ends the capture by itself (display unplugged, sharing stopped by the user).
    /// The recorded part is still available through `stopRecording()`.
    func setInterruptionHandler(_ handler: @escaping @Sendable () -> Void) async
    /// Call after opening or closing effect overlays while recording, so the video includes the current ones.
    func refreshRecordedOverlays() async
}

public extension ScreenRecordingEngineProtocol {
    func setInterruptionHandler(_ handler: @escaping @Sendable () -> Void) async {}
    func refreshRecordedOverlays() async {}
}

public protocol ClipboardAndExportServiceProtocol: Sendable {
    func copyImageToClipboard(_ artifact: CapturedArtifact) throws
    func copyPlainTextToClipboard(_ text: String)
    func saveArtifact(_ artifact: CapturedArtifact, format: ImageExportFormat, directoryURL: URL) throws -> URL
    func writeTemporaryDragFile(_ artifact: CapturedArtifact, format: ImageExportFormat) throws -> URL
    func recognizeTextOffline(in image: CGImage) async throws -> String
    func recognizeTextBlocksOffline(in image: CGImage) async throws -> [OCRTextBlock]
    /// Offline OCR + `SensitiveDataDetector`: regions tight to each sensitive match, for Auto-Redact.
    func locateSensitiveRegions(in image: CGImage) async throws -> [SensitiveRegion]
}

public protocol PermissionServiceProtocol: Sendable {
    func currentStatus() async -> PermissionStatus
    func requestScreenCaptureAccess() async -> Bool
    func requestMicrophoneAccess() async -> Bool
    func requestAccessibilityAccessIfNeeded() -> Bool
}

public protocol SettingsRepositoryProtocol: Sendable {
    func loadSettings() -> LakeshotSettings
    func saveSettings(_ settings: LakeshotSettings)
}

/// Post-recording operations on a finished video file: inspection, lossless trimming and GIF export.
/// Long-running calls honor Swift task cancellation and leave no partial output file behind.
public protocol VideoPostProcessingServiceProtocol: Sendable {
    func loadSummary(of videoURL: URL) async throws -> RecordedVideoSummary
    /// Still frame near `seconds`, fitted inside a `maxPixelSize` square.
    func generateThumbnail(of videoURL: URL, atSeconds seconds: Double, maxPixelSize: Int) async throws -> CGImage
    /// Saves `range` as a new file next to the original without re-encoding, keeping every audio track.
    func trimVideo(at sourceURL: URL, to range: VideoTimeRange) async throws -> URL
    /// Saves an animated GIF next to the original. `range == nil` exports the whole video.
    /// Throws `VideoPostProcessingError.gifDurationLimitExceeded` when the range is longer than
    /// `GIFExportOptions.maximumDurationSeconds`. `onProgress` receives values from 0 to 1.
    func exportGIF(
        from sourceURL: URL,
        range: VideoTimeRange?,
        options: GIFExportOptions,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL
}

/// "Open at Login" registration with the operating system.
public protocol LoginItemServiceProtocol: Sendable {
    func currentState() -> LoginItemState
    func setEnabled(_ enabled: Bool) throws
}
