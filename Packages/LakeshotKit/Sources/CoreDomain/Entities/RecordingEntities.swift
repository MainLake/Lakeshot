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

/// Selectable video recording resolution presets giving users full control over clarity vs file size.
public enum RecordingResolutionPreset: String, Sendable, CaseIterable, Codable {
    case nativeRetina
    case uhd4K
    case qhd1440p
    case fhd1080p
    case hd720p
    case compact540p
    case logical1x
    case customDimensions

    public var displayName: String {
        switch self {
        case .nativeRetina: return "Native Retina (Full 100% Display Pixels)"
        case .uhd4K: return "4K UHD (Up to 3840 × 2160)"
        case .qhd1440p: return "2K QHD (Up to 2560 × 1440)"
        case .fhd1080p: return "1080p Full HD (Up to 1920 × 1080)"
        case .hd720p: return "720p HD (Up to 1280 × 720 · Meetings)"
        case .compact540p: return "540p Compact (Up to 960 × 540 · Ultra Light)"
        case .logical1x: return "Standard 1x (50% Retina Point Size)"
        case .customDimensions: return "Custom Resolution (User Defined W × H)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .nativeRetina: return "Retina"
        case .uhd4K: return "4K"
        case .qhd1440p: return "1440p"
        case .fhd1080p: return "1080p"
        case .hd720p: return "720p"
        case .compact540p: return "540p"
        case .logical1x: return "1x"
        case .customDimensions: return "Custom"
        }
    }

    public var maxBoundingDimensions: (width: Int, height: Int)? {
        switch self {
        case .nativeRetina, .logical1x, .customDimensions:
            return nil
        case .uhd4K:
            return (3840, 2160)
        case .qhd1440p:
            return (2560, 1440)
        case .fhd1080p:
            return (1920, 1080)
        case .hd720p:
            return (1280, 720)
        case .compact540p:
            return (960, 540)
        }
    }
}

/// Bitrate / compression quality tiers for Apple Silicon VideoToolbox encoding.
public enum RecordingQualityPreset: String, Sendable, CaseIterable, Codable {
    case studioUltra
    case balancedHigh
    case standardMedium
    case meetingEconomy

    public var displayName: String {
        switch self {
        case .studioUltra: return "Studio Ultra (Maximum Crispness)"
        case .balancedHigh: return "Balanced High (Recommended Default)"
        case .standardMedium: return "Standard (Balanced File Size)"
        case .meetingEconomy: return "Meeting Saver (Smallest File Size for Long Calls)"
        }
    }

    public var bitsPerPixelFactor: Double {
        switch self {
        case .studioUltra: return 2.6
        case .balancedHigh: return 1.6
        case .standardMedium: return 0.95
        case .meetingEconomy: return 0.48
        }
    }
}

/// Output video file container format.
public enum VideoContainerFormat: String, Sendable, CaseIterable, Codable {
    case mov
    case mp4

    public var fileExtension: String { rawValue }

    public var displayName: String {
        switch self {
        case .mov: return "QuickTime (.mov — Best for macOS & Multi-Track Editors)"
        case .mp4: return "MPEG-4 (.mp4 — Universal Web, Windows & Mobile)"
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
    /// `rect` is in points relative to the top-left of the display identified by `displayID`
    /// (nil = the display under the pointer when recording starts).
    case area(CGRect, displayID: UInt32? = nil)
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

/// Recording session configuration combining intuitive defaults and rich pro studio controls.
public struct RecordingConfiguration: Sendable, Equatable, Codable {
    public static let supportedFrameRates: [Int] = [15, 24, 30, 60, 120]

    public var resolutionPreset: RecordingResolutionPreset
    public var customMaxWidth: Int
    public var customMaxHeight: Int
    public var qualityPreset: RecordingQualityPreset
    public var containerFormat: VideoContainerFormat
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
        resolutionPreset: RecordingResolutionPreset = .nativeRetina,
        customMaxWidth: Int = 1920,
        customMaxHeight: Int = 1080,
        qualityPreset: RecordingQualityPreset = .balancedHigh,
        containerFormat: VideoContainerFormat = .mov,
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
        self.resolutionPreset = resolutionPreset
        self.customMaxWidth = customMaxWidth
        self.customMaxHeight = customMaxHeight
        self.qualityPreset = qualityPreset
        self.containerFormat = containerFormat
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

    /// Computes exact hardware-safe (even-pixel, aspect-ratio-preserving) video dimensions for any screen, area, or window.
    public func resolveOutputDimensions(
        sourcePointSize: CGSize,
        scaleFactor: CGFloat
    ) -> (width: Int, height: Int) {
        let safeScale = max(1.0, scaleFactor)
        let nativeW = max(64.0, sourcePointSize.width * safeScale)
        let nativeH = max(64.0, sourcePointSize.height * safeScale)

        let rawW: CGFloat
        let rawH: CGFloat

        switch resolutionPreset {
        case .nativeRetina:
            rawW = nativeW
            rawH = nativeH

        case .logical1x:
            rawW = max(64.0, sourcePointSize.width)
            rawH = max(64.0, sourcePointSize.height)

        case .customDimensions:
            let boundW = CGFloat(max(128, customMaxWidth))
            let boundH = CGFloat(max(128, customMaxHeight))
            let fitScale = min(boundW / nativeW, boundH / nativeH)
            rawW = nativeW * fitScale
            rawH = nativeH * fitScale

        case .uhd4K, .qhd1440p, .fhd1080p, .hd720p, .compact540p:
            let (maxW, maxH) = resolutionPreset.maxBoundingDimensions ?? (1920, 1080)
            // Support both landscape and portrait windows/areas without distorting aspect ratio
            let isPortrait = nativeH > nativeW
            let boxW = CGFloat(isPortrait ? maxH : maxW)
            let boxH = CGFloat(isPortrait ? maxW : maxH)
            // Cap down to preset bounding box; never artificially bloat smaller windows above native Retina
            let fitScale = min(1.0, min(boxW / nativeW, boxH / nativeH))
            rawW = nativeW * fitScale
            rawH = nativeH * fitScale
        }

        let evenW = Self.makeEven(Int(rawW.rounded()))
        let evenH = Self.makeEven(Int(rawH.rounded()))
        return (evenW, evenH)
    }

    /// Computes exact Studio Canvas dimensions for composed multi-window recordings.
    public func resolveStudioCanvasDimensions(layout: MultiWindowLayoutStyle) -> (width: Int, height: Int) {
        let baseLandscape: (Int, Int) = switch resolutionPreset {
        case .uhd4K: (3840, 2160)
        case .nativeRetina, .qhd1440p: (2560, 1440)
        case .fhd1080p, .logical1x: (1920, 1080)
        case .hd720p: (1280, 720)
        case .compact540p: (960, 540)
        case .customDimensions: (max(320, customMaxWidth), max(240, customMaxHeight))
        }

        if layout == .topAndBottom && resolutionPreset != .customDimensions {
            // Balanced 6:5 studio frame for vertically stacked windows
            let w = Self.makeEven(Int(Double(baseLandscape.0) * 0.75))
            let h = Self.makeEven(Int(Double(baseLandscape.1) * 1.12))
            return (w, h)
        }
        return (Self.makeEven(baseLandscape.0), Self.makeEven(baseLandscape.1))
    }

    /// Computes target average bitrate in bits/sec based on pixel area, FPS, and quality preset.
    public func targetBitrate(width: Int, height: Int) -> Int {
        let fpsMultiplier = max(0.75, min(1.85, Double(framesPerSecond) / 60.0))
        let raw = Double(width * height) * qualityPreset.bitsPerPixelFactor * fpsMultiplier
        return max(900_000, Int(raw))
    }

    private static func makeEven(_ value: Int) -> Int {
        let clamped = max(64, value)
        return clamped - (clamped % 2)
    }
}

/// Reserve each transition synchronously before scheduling work or suspending.
package enum RecordingPhase: Sendable {
    case idle, starting, recording, stopping

    package mutating func beginStart() -> Bool {
        guard self == .idle else { return false }
        self = .starting
        return true
    }

    package mutating func beginStop() -> Bool {
        guard self == .recording else { return false }
        self = .stopping
        return true
    }
}
