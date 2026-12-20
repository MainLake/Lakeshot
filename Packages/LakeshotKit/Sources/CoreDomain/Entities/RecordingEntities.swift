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
            return "Smart Mix (Single Ready-to-Play Track)"
        case .separateTracks:
            return "Pro Multi-Track (Separate System & Mic Tracks)"
        }
    }
}

/// Hardware video codec powered by Apple Silicon VideoToolbox Media Engines.
public enum HardwareVideoCodec: String, Sendable, CaseIterable, Codable {
    case hevc
    case h264

    public var displayName: String {
        switch self {
        case .hevc: return "HEVC / H.265 (Smallest Size, Apple Silicon Optimized)"
        case .h264: return "H.264 (Universal Compatibility)"
        }
    }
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
    public let id: String // bundleIdentifier
    public let name: String
    public let processID: Int32

    public init(bundleIdentifier: String, name: String, processID: Int32) {
        self.id = bundleIdentifier
        self.name = name
        self.processID = processID
    }
}

/// Recording session configuration combining simple defaults and advanced overrides.
public struct RecordingConfiguration: Sendable, Equatable, Codable {
    public var codec: HardwareVideoCodec
    public var framesPerSecond: Int
    public var systemAudioFilter: SystemAudioFilter
    public var selectedMicrophoneID: String?
    public var captureMicrophone: Bool
    public var audioMixMode: AudioTrackMixMode
    public var highlightCursorClicks: Bool

    public init(
        codec: HardwareVideoCodec = .hevc,
        framesPerSecond: Int = 60,
        systemAudioFilter: SystemAudioFilter = .entireSystem,
        selectedMicrophoneID: String? = nil,
        captureMicrophone: Bool = true,
        audioMixMode: AudioTrackMixMode = .smartMixSingleTrack,
        highlightCursorClicks: Bool = true
    ) {
        self.codec = codec
        self.framesPerSecond = framesPerSecond
        self.systemAudioFilter = systemAudioFilter
        self.selectedMicrophoneID = selectedMicrophoneID
        self.captureMicrophone = captureMicrophone
        self.audioMixMode = audioMixMode
        self.highlightCursorClicks = highlightCursorClicks
    }
}
