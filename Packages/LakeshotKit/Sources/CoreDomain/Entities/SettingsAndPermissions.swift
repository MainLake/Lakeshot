import Foundation

/// Global user preferences structured for "Simple Out-of-the-Box" defaults + "Pro Studio" overrides.
public struct LakeshotSettings: Sendable, Equatable, Codable {
    public var defaultImageFormat: ImageExportFormat
    public var copyToClipboardAutomatically: Bool
    public var showQuickAccessOverlay: Bool
    /// 0 keeps the preview on screen until it is closed.
    public var quickOverlayDurationSeconds: Double
    public var previewCorner: PreviewCornerPosition
    public var includeWindowShadow: Bool
    public var saveDirectoryPath: String
    public var playCaptureSound: Bool
    public var recording: RecordingConfiguration
    /// Keeps recent captures on disk so they can be reopened after the preview card closes.
    public var captureHistoryEnabled: Bool = true
    public var captureHistoryMaxItems: Int = CaptureHistoryLimits.defaultMaxItems
    public var captureHistoryMaxAgeDays: Int = CaptureHistoryLimits.defaultMaxAgeDays
    public var hotkeys: HotkeyBindings
    /// Last "Open at Login" choice; the system's own state (SMAppService) is the source of truth.
    public var launchAtLogin: Bool

    public init(
        defaultImageFormat: ImageExportFormat = .png,
        copyToClipboardAutomatically: Bool = true,
        showQuickAccessOverlay: Bool = true,
        quickOverlayDurationSeconds: Double = 9.0,
        previewCorner: PreviewCornerPosition = .bottomRight,
        includeWindowShadow: Bool = true,
        saveDirectoryPath: String = (NSSearchPathForDirectoriesInDomains(.desktopDirectory, .userDomainMask, true).first ?? NSHomeDirectory()),
        playCaptureSound: Bool = false,
        recording: RecordingConfiguration = RecordingConfiguration(),
        captureHistoryEnabled: Bool = true,
        captureHistoryMaxItems: Int = CaptureHistoryLimits.defaultMaxItems,
        captureHistoryMaxAgeDays: Int = CaptureHistoryLimits.defaultMaxAgeDays,
        hotkeys: HotkeyBindings = HotkeyBindings(),
        launchAtLogin: Bool = false
    ) {
        self.defaultImageFormat = defaultImageFormat
        self.copyToClipboardAutomatically = copyToClipboardAutomatically
        self.showQuickAccessOverlay = showQuickAccessOverlay
        self.quickOverlayDurationSeconds = quickOverlayDurationSeconds
        self.previewCorner = previewCorner
        self.includeWindowShadow = includeWindowShadow
        self.saveDirectoryPath = saveDirectoryPath
        self.playCaptureSound = playCaptureSound
        self.recording = recording
        self.captureHistoryEnabled = captureHistoryEnabled
        self.captureHistoryMaxItems = captureHistoryMaxItems
        self.captureHistoryMaxAgeDays = captureHistoryMaxAgeDays
        self.hotkeys = hotkeys
        self.launchAtLogin = launchAtLogin
    }

    public var captureHistoryLimits: CaptureHistoryLimits {
        CaptureHistoryLimits(maxItems: captureHistoryMaxItems, maxAgeDays: captureHistoryMaxAgeDays)
    }
}

/// System permission readiness state.
public struct PermissionStatus: Sendable, Equatable {
    public let screenCaptureGranted: Bool
    public let microphoneGranted: Bool
    public let accessibilityGranted: Bool

    public init(
        screenCaptureGranted: Bool,
        microphoneGranted: Bool,
        accessibilityGranted: Bool = false
    ) {
        self.screenCaptureGranted = screenCaptureGranted
        self.microphoneGranted = microphoneGranted
        self.accessibilityGranted = accessibilityGranted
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
