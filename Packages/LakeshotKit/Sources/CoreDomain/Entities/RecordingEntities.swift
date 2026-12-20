import CoreGraphics
import Foundation

/// Audio routing options for screen recording (meetings, lectures, tutorials).
public enum SystemAudioFilter: Sendable, Equatable, Codable {
    case muted
    case entireSystem
    case specificApplication(bundleIdentifier: String, displayName: String)
}

/// Audio track layout inside recorded video files.
public enum AudioTrackMixMode: String, Sendable, CaseIterable, Codable {
    case smartMixSingleTrack
    case separateTracks

    public var displayName: String {
        switch self {
        case .smartMixSingleTrack:
            return "Smart Mix (Ready-to-Play Audio)"
        case .separateTracks:
            return "Pro Multi-Track (Separate System & Mic Tracks)"
        }
    }
}

/// Output strategy when recording two or more windows simultaneously.
public enum MultiWindowRecordingOutputMode: String, Sendable, CaseIterable, Codable {
    case composedSingleVideo
    case separateISOVideos
    case bothComposedAndSeparate

    public var displayName: String {
        switch self {
        case .composedSingleVideo:
            return "Composed Studio Video (1 Ready-to-Share File)"
        case .separateISOVideos:
            return "Separate ISO Files (1 Independent File per Window for Video Editors)"
        case .bothComposedAndSeparate:
            return "Both (Composed Studio File + Separate ISO Window Files)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .composedSingleVideo: return "Composed Layout (1 File)"
        case .separateISOVideos: return "Separate Files (For Editing)"
        case .bothComposedAndSeparate: return "Both (Composed + Separate)"
        }
    }
}

/// Screen position for the live Keystroke & Typing HUD banner during video recording.
public enum KeystrokeHUDPosition: String, Sendable, CaseIterable, Codable {
    case bottomCenter
    case bottomLeft
    case bottomRight
    case topCenter

    public var displayName: String {
        switch self {
        case .bottomCenter: return "Bottom Center"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .topCenter: return "Top Center"
        }
    }
}

/// Hardware video codec powered by Apple Silicon VideoToolbox Media Engines.
public enum HardwareVideoCodec: String, Sendable, CaseIterable, Codable {
    case hevc
    case h264

    public var displayName: String {
        switch self {
        case .hevc: return "HEVC / H.265 (Compact Size, Apple Silicon Optimized)"
        case .h264: return "H.264 (Universal Compatibility)"
        }
    }
}

/// Target scope for a screen recording session.
public enum RecordingTarget: Sendable, Equatable {
    case fullDisplay
    case area(CGRect)
    case singleWindow(UInt32)
    case multipleWindows(
        windowIDs: [UInt32],
        layout: MultiWindowLayoutStyle,
        outputMode: MultiWindowRecordingOutputMode
    )
}

/// Discovered microphone hardware descriptor.
public struct AudioInputDevice: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    public let isDefault: Bool

    public init(id: String, name: String, isDefault: Bool) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

/// Discovered running application eligible for per-app audio capture.
public struct CapturableApplication: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let processID: Int32

    public init(bundleIdentifier: String, name: String, processID: Int32) {
        self.id = bundleIdentifier
        self.name = name
        self.processID = processID
    }
}

/// Recording session configuration combining intuitive defaults and pro studio controls.
public struct RecordingConfiguration: Sendable, Equatable, Codable {
    public var codec: HardwareVideoCodec
    public var framesPerSecond: Int
    public var systemAudioFilter: SystemAudioFilter
    public var selectedMicrophoneID: String?
    public var captureMicrophone: Bool
    public var audioMixMode: AudioTrackMixMode
    public var includeCursor: Bool
    public var animateMouseClicks: Bool
    public var showKeystrokeHUD: Bool
    public var keystrokeHUDPosition: KeystrokeHUDPosition
    public var multiWindowOutputMode: MultiWindowRecordingOutputMode

    public init(
        codec: HardwareVideoCodec = .hevc,
        framesPerSecond: Int = 60,
        systemAudioFilter: SystemAudioFilter = .entireSystem,
        selectedMicrophoneID: String? = nil,
        captureMicrophone: Bool = true,
        audioMixMode: AudioTrackMixMode = .smartMixSingleTrack,
        includeCursor: Bool = true,
        animateMouseClicks: Bool = true,
        showKeystrokeHUD: Bool = false,
        keystrokeHUDPosition: KeystrokeHUDPosition = .bottomCenter,
        multiWindowOutputMode: MultiWindowRecordingOutputMode = .composedSingleVideo
    ) {
        self.codec = codec
        self.framesPerSecond = framesPerSecond
        self.systemAudioFilter = systemAudioFilter
        self.selectedMicrophoneID = selectedMicrophoneID
        self.captureMicrophone = captureMicrophone
        self.audioMixMode = audioMixMode
        self.includeCursor = includeCursor
        self.animateMouseClicks = animateMouseClicks
        self.showKeystrokeHUD = showKeystrokeHUD
        self.keystrokeHUDPosition = keystrokeHUDPosition
        self.multiWindowOutputMode = multiWindowOutputMode
    }
}
