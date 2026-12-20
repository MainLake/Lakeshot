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
    /// Captures the entire active display directly via GPU-backed ScreenCaptureKit.
    func captureActiveDisplay() async throws -> CapturedArtifact
    /// Captures a specific single window with optional macOS shadow.
    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact
    /// Captures and composites multiple windows simultaneously into a single transparent canvas.
    func captureMultipleWindows(windowIDs: [UInt32], includeShadow: Bool) async throws -> CapturedArtifact
    /// Lists running applications that can emit audio for per-app audio recording.
    func listCapturableApplications() async throws -> [CapturableApplication]
}

public protocol ScreenRecordingEngineProtocol: Sendable {
    var isRecording: Bool { get async }
    func availableMicrophones() async -> [AudioInputDevice]
    func startRecording(
        cropRect: CGRect?,
        windowID: UInt32?,
        configuration: RecordingConfiguration,
        outputURL: URL
    ) async throws
    func stopRecording() async throws -> URL
}

public protocol ClipboardAndExportServiceProtocol: Sendable {
    func copyImageToClipboard(_ artifact: CapturedArtifact) throws
    func saveArtifact(_ artifact: CapturedArtifact, format: ImageExportFormat, directoryURL: URL) throws -> URL
    func writeTemporaryDragFile(_ artifact: CapturedArtifact, format: ImageExportFormat) throws -> URL
    func recognizeTextOffline(in image: CGImage) async throws -> String
}

public protocol PermissionServiceProtocol: Sendable {
    func currentStatus() async -> PermissionStatus
    func requestScreenCaptureAccess() async -> Bool
    func requestMicrophoneAccess() async -> Bool
}

public protocol SettingsRepositoryProtocol: Sendable {
    func loadSettings() -> LakeshotSettings
    func saveSettings(_ settings: LakeshotSettings)
}
