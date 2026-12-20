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
}

public protocol ClipboardAndExportServiceProtocol: Sendable {
    func copyImageToClipboard(_ artifact: CapturedArtifact) throws
    func copyPlainTextToClipboard(_ text: String)
    func saveArtifact(_ artifact: CapturedArtifact, format: ImageExportFormat, directoryURL: URL) throws -> URL
    func writeTemporaryDragFile(_ artifact: CapturedArtifact, format: ImageExportFormat) throws -> URL
    func recognizeTextOffline(in image: CGImage) async throws -> String
    func recognizeTextBlocksOffline(in image: CGImage) async throws -> [OCRTextBlock]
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

/// "Open at Login" registration with the operating system.
public protocol LoginItemServiceProtocol: Sendable {
    func currentState() -> LoginItemState
    func setEnabled(_ enabled: Bool) throws
}
