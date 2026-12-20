import Foundation

/// Global user preferences structured for "Simple Out-of-the-Box" defaults + "Advanced Studio" overrides.
public struct LakeshotSettings: Sendable, Equatable, Codable {
    public var defaultImageFormat: ImageExportFormat
    public var copyToClipboardAutomatically: Bool
    public var showQuickAccessOverlay: Bool
    public var quickOverlayDurationSeconds: Double
    public var includeWindowShadow: Bool
    public var saveDirectoryPath: String
    public var playCaptureSound: Bool
    public var recording: RecordingConfiguration

    public init(
        defaultImageFormat: ImageExportFormat = .png,
        copyToClipboardAutomatically: Bool = true,
        showQuickAccessOverlay: Bool = true,
        quickOverlayDurationSeconds: Double = 7.0,
        includeWindowShadow: Bool = true,
        saveDirectoryPath: String = (NSSearchPathForDirectoriesInDomains(.desktopDirectory, .userDomainMask, true).first ?? NSHomeDirectory()),
        playCaptureSound: Bool = false,
        recording: RecordingConfiguration = RecordingConfiguration()
    ) {
        self.defaultImageFormat = defaultImageFormat
        self.copyToClipboardAutomatically = copyToClipboardAutomatically
        self.showQuickAccessOverlay = showQuickAccessOverlay
        self.quickOverlayDurationSeconds = quickOverlayDurationSeconds
        self.includeWindowShadow = includeWindowShadow
        self.saveDirectoryPath = saveDirectoryPath
        self.playCaptureSound = playCaptureSound
        self.recording = recording
    }
}

/// System permission readiness state.
public struct PermissionStatus: Sendable, Equatable {
    public let screenCaptureGranted: Bool
    public let microphoneGranted: Bool

    public init(screenCaptureGranted: Bool, microphoneGranted: Bool) {
        self.screenCaptureGranted = screenCaptureGranted
        self.microphoneGranted = microphoneGranted
    }
}

/// Domain errors cleanly typed across boundaries.
public enum LakeshotError: Error, LocalizedError, Sendable {
    case screenPermissionDenied
    case microphonePermissionDenied
    case noDisplayAvailable
    case windowNotFound
    case captureFailed(reason: String)
    case encodingFailed(reason: String)
    case exportFailed(reason: String)

    public var errorDescription: String? {
        switch self {
        case .screenPermissionDenied:
            return "Screen Recording permission is required in System Settings > Privacy & Security."
        case .microphonePermissionDenied:
            return "Microphone permission is required to record voice audio."
        case .noDisplayAvailable:
            return "No active display could be found for capture."
        case .windowNotFound:
            return "The target window is no longer available on screen."
        case .captureFailed(let reason):
            return "Capture failed: \(reason)"
        case .encodingFailed(let reason):
            return "Video encoding failed: \(reason)"
        case .exportFailed(let reason):
            return "File export failed: \(reason)"
        }
    }
}
