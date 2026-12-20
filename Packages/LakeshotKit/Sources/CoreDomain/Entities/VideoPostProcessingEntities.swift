import CoreGraphics
import Foundation

/// Half-open time selection inside a recorded video, expressed in seconds from the start of the file.
public struct VideoTimeRange: Sendable, Equatable {
    public var startSeconds: Double
    public var endSeconds: Double

    public init(startSeconds: Double, endSeconds: Double) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }

    public var durationSeconds: Double {
        max(0, endSeconds - startSeconds)
    }

    /// Returns the range limited to `[0, totalDurationSeconds]` with start <= end.
    public func clamped(toDuration totalDurationSeconds: Double) -> VideoTimeRange {
        let total = max(0, totalDurationSeconds)
        let start = min(max(0, startSeconds), total)
        let end = min(max(start, endSeconds), total)
        return VideoTimeRange(startSeconds: start, endSeconds: end)
    }

    /// Returns the same start with the duration capped to `maximumSeconds`.
    public func limited(toMaximumDuration maximumSeconds: Double) -> VideoTimeRange {
        VideoTimeRange(
            startSeconds: startSeconds,
            endSeconds: min(endSeconds, startSeconds + max(0, maximumSeconds))
        )
    }
}

/// Lightweight facts about a recorded video file shown in the post-recording card and trim window.
public struct RecordedVideoSummary: Sendable, Equatable {
    public let fileURL: URL
    public let durationSeconds: Double
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let fileSizeBytes: Int64
    public let audioTrackCount: Int

    public init(
        fileURL: URL,
        durationSeconds: Double,
        pixelWidth: Int,
        pixelHeight: Int,
        fileSizeBytes: Int64,
        audioTrackCount: Int
    ) {
        self.fileURL = fileURL
        self.durationSeconds = durationSeconds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileSizeBytes = fileSizeBytes
        self.audioTrackCount = audioTrackCount
    }
}

/// User-selectable animated GIF export options.
public struct GIFExportOptions: Sendable, Equatable {
    public static let supportedFrameRates = [10, 15, 20]
    public static let supportedMaxWidths = [480, 720, 960]
    /// Longest stretch of video a single GIF may cover. Beyond this, GIF files become impractically large.
    public static let maximumDurationSeconds: Double = 30

    public var framesPerSecond: Int
    public var maxPixelWidth: Int

    public init(framesPerSecond: Int = 15, maxPixelWidth: Int = 720) {
        self.framesPerSecond = framesPerSecond
        self.maxPixelWidth = maxPixelWidth
    }

    /// Number of frames a GIF covering `durationSeconds` contains (always at least one).
    public func frameCount(forDuration durationSeconds: Double) -> Int {
        // The tiny epsilon keeps exact products such as 0.6s x 15fps from landing just below a whole frame.
        max(1, Int((durationSeconds * Double(framesPerSecond) + 1e-6).rounded()))
    }

    /// Output size preserving aspect ratio. Videos narrower than `maxPixelWidth` are never upscaled.
    public func outputPixelSize(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        guard sourceWidth > 0, sourceHeight > 0 else { return (0, 0) }
        let scale = min(1.0, Double(maxPixelWidth) / Double(sourceWidth))
        let width = max(1, Int((Double(sourceWidth) * scale).rounded()))
        let height = max(1, Int((Double(sourceHeight) * scale).rounded()))
        return (width, height)
    }
}

/// Errors produced while trimming a recording or exporting it as a GIF.
public enum VideoPostProcessingError: Error, LocalizedError, Sendable, Equatable {
    case unreadableVideo
    case emptySelection
    case gifDurationLimitExceeded(requestedSeconds: Double, limitSeconds: Double)
    case trimFailed(reason: String)
    case gifExportFailed(reason: String)

    public var errorDescription: String? {
        switch self {
        case .unreadableVideo:
            return "The recording could not be opened. It may have been moved or deleted."
        case .emptySelection:
            return "The selected range is empty. Move the start and end handles apart."
        case .gifDurationLimitExceeded(let requested, let limit):
            return "GIFs are limited to \(Int(limit)) seconds, but \(Int(requested.rounded())) seconds were selected."
        case .trimFailed(let reason):
            return "Trimming failed: \(reason)"
        case .gifExportFailed(let reason):
            return "GIF export failed: \(reason)"
        }
    }
}
