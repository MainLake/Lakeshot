import AVFoundation
import CoreDomain
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// AVFoundation + ImageIO adapter for post-recording work: lossless passthrough trimming and animated GIF export.
/// Stateless, so a single instance can serve concurrent requests.
public struct VideoPostProcessor: VideoPostProcessingServiceProtocol {
    /// Approximate ceiling for the uncompressed frames ImageIO holds while encoding one GIF segment.
    private let gifWorkingMemoryBudgetBytes: Int

    public init() {
        self.init(gifWorkingMemoryBudgetBytes: 256 * 1_048_576)
    }

    init(gifWorkingMemoryBudgetBytes: Int) {
        self.gifWorkingMemoryBudgetBytes = gifWorkingMemoryBudgetBytes
    }

    // MARK: - Inspection

    public func loadSummary(of videoURL: URL) async throws -> RecordedVideoSummary {
        let asset = AVURLAsset(url: videoURL)
        let facts = try await Self.loadVideoFacts(of: asset)
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let fileSize = (try? videoURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

        return RecordedVideoSummary(
            fileURL: videoURL,
            durationSeconds: facts.durationSeconds,
            pixelWidth: facts.pixelWidth,
            pixelHeight: facts.pixelHeight,
            fileSizeBytes: Int64(fileSize),
            audioTrackCount: audioTracks.count
        )
    }

    public func generateThumbnail(of videoURL: URL, atSeconds seconds: Double, maxPixelSize: Int) async throws -> CGImage {
        let asset = AVURLAsset(url: videoURL)
        let facts = try await Self.loadVideoFacts(of: asset)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)

        let clampedSeconds = min(max(0, seconds), max(0, facts.durationSeconds - 0.05))
        do {
            return try await generator.image(at: CMTime(seconds: clampedSeconds, preferredTimescale: 600)).image
        } catch {
            throw VideoPostProcessingError.unreadableVideo
        }
    }

    // MARK: - Lossless Trim

    public func trimVideo(at sourceURL: URL, to range: VideoTimeRange) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let facts = try await Self.loadVideoFacts(of: asset)
        let selection = range.clamped(toDuration: facts.durationSeconds)
        guard selection.durationSeconds >= Self.minimumSelectionSeconds else {
            throw VideoPostProcessingError.emptySelection
        }

        // Passthrough copies the compressed samples of every track (video + all audio tracks) untouched.
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw VideoPostProcessingError.trimFailed(reason: "This video format cannot be trimmed without re-encoding.")
        }

        let fileExtension = sourceURL.pathExtension.isEmpty ? "mov" : sourceURL.pathExtension
        let preferredType: AVFileType
        switch fileExtension.lowercased() {
        case "mp4": preferredType = .mp4
        case "m4v": preferredType = .m4v
        default: preferredType = .mov
        }
        guard session.supportedFileTypes.contains(preferredType) else {
            throw VideoPostProcessingError.trimFailed(reason: "The .\(fileExtension) container is not supported for trimming.")
        }

        let outputURL = Self.uniqueSiblingURL(of: sourceURL, nameSuffix: " (Trimmed)", fileExtension: fileExtension)
        session.outputURL = outputURL
        session.outputFileType = preferredType
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: selection.startSeconds, preferredTimescale: 600),
            end: CMTime(seconds: selection.endSeconds, preferredTimescale: 600)
        )

        let box = ExportSessionBox(session)
        await withTaskCancellationHandler {
            await box.session.export()
        } onCancel: {
            box.session.cancelExport()
        }

        if Task.isCancelled || box.session.status == .cancelled {
            try? FileManager.default.removeItem(at: outputURL)
            throw CancellationError()
        }
        guard box.session.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            let reason = box.session.error?.localizedDescription ?? "The export session did not complete."
            throw VideoPostProcessingError.trimFailed(reason: reason)
        }
        return outputURL
    }

    // MARK: - Animated GIF Export

    public func exportGIF(
        from sourceURL: URL,
        range: VideoTimeRange?,
        options: GIFExportOptions,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let facts = try await Self.loadVideoFacts(of: asset)

        let wholeVideo = VideoTimeRange(startSeconds: 0, endSeconds: facts.durationSeconds)
        let selection = (range ?? wholeVideo).clamped(toDuration: facts.durationSeconds)
        guard selection.durationSeconds >= Self.minimumSelectionSeconds else {
            throw VideoPostProcessingError.emptySelection
        }
        let limit = GIFExportOptions.maximumDurationSeconds
        guard selection.durationSeconds <= limit + 0.05 else {
            throw VideoPostProcessingError.gifDurationLimitExceeded(
                requestedSeconds: selection.durationSeconds,
                limitSeconds: limit
            )
        }

        let fps = max(1, options.framesPerSecond)
        let frameCount = options.frameCount(forDuration: selection.durationSeconds)
        let targetSize = options.outputPixelSize(sourceWidth: facts.pixelWidth, sourceHeight: facts.pixelHeight)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: targetSize.width, height: targetSize.height)
        // Half a GIF frame of tolerance keeps frames in order while letting the decoder skip needless seeks.
        let tolerance = CMTime(seconds: 0.5 / Double(fps), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        // Encode into a temporary folder so cancellation or failure never leaves a half-written GIF next to the video.
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Lakeshot-GIF-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        } catch {
            throw VideoPostProcessingError.gifExportFailed(reason: error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: workingDirectory) }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0] as [CFString: Any]
        ]
        let frameDelay = 1.0 / Double(fps)
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay
            ] as [CFString: Any]
        ]

        // ImageIO keeps every frame of a GIF uncompressed until it finalizes the file, so long or large exports
        // are encoded as several bounded segments and stitched together afterwards.
        let segmentFrameLimit = Self.framesPerSegment(
            width: targetSize.width,
            height: targetSize.height,
            memoryBudgetBytes: gifWorkingMemoryBudgetBytes
        )
        var segmentURLs: [URL] = []
        var openSegment: (destination: CGImageDestination, url: URL, capacity: Int, added: Int)?

        onProgress(0)
        let lastReadableSecond = max(selection.startSeconds, facts.durationSeconds - 0.001)
        for frameIndex in 0..<frameCount {
            try Task.checkCancellation()
            let seconds = min(selection.startSeconds + Double(frameIndex) * frameDelay, lastReadableSecond)
            let frame: CGImage
            do {
                frame = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw VideoPostProcessingError.gifExportFailed(reason: error.localizedDescription)
            }

            if openSegment == nil {
                let capacity = min(segmentFrameLimit, frameCount - frameIndex)
                let url = workingDirectory.appendingPathComponent("segment-\(segmentURLs.count).gif")
                guard let destination = CGImageDestinationCreateWithURL(
                    url as CFURL,
                    UTType.gif.identifier as CFString,
                    capacity,
                    nil
                ) else {
                    throw VideoPostProcessingError.gifExportFailed(reason: "Could not create the GIF file.")
                }
                CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
                openSegment = (destination, url, capacity, 0)
            }

            let fitted = Self.resized(frame, width: targetSize.width, height: targetSize.height)
            if var segment = openSegment {
                CGImageDestinationAddImage(segment.destination, fitted, frameProperties as CFDictionary)
                segment.added += 1
                if segment.added == segment.capacity {
                    guard CGImageDestinationFinalize(segment.destination) else {
                        throw VideoPostProcessingError.gifExportFailed(reason: "Could not write the GIF file.")
                    }
                    segmentURLs.append(segment.url)
                    openSegment = nil
                } else {
                    openSegment = segment
                }
            }
            onProgress(0.97 * Double(frameIndex + 1) / Double(frameCount))
        }
        try Task.checkCancellation()

        let finishedURL: URL
        if segmentURLs.count == 1 {
            finishedURL = segmentURLs[0]
        } else {
            finishedURL = workingDirectory.appendingPathComponent("merged.gif")
            do {
                try GIFSegmentMerger.merge(segmentURLs: segmentURLs, into: finishedURL)
            } catch let error as VideoPostProcessingError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw VideoPostProcessingError.gifExportFailed(reason: error.localizedDescription)
            }
        }
        try Task.checkCancellation()

        let outputURL = Self.uniqueSiblingURL(of: sourceURL, nameSuffix: "", fileExtension: "gif")
        do {
            try FileManager.default.moveItem(at: finishedURL, to: outputURL)
        } catch {
            throw VideoPostProcessingError.gifExportFailed(reason: error.localizedDescription)
        }
        onProgress(1)
        return outputURL
    }

    // MARK: - Helpers

    private static let minimumSelectionSeconds = 0.05

    /// How many frames one GIF segment may hold. Measured ImageIO overhead is ~1.75x the raw RGBA frame size.
    static func framesPerSegment(width: Int, height: Int, memoryBudgetBytes: Int) -> Int {
        let bytesPerFrame = Double(max(1, width * height * 4)) * 1.75
        return max(8, Int(Double(memoryBudgetBytes) / bytesPerFrame))
    }

    private struct VideoFacts {
        let durationSeconds: Double
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private static func loadVideoFacts(of asset: AVURLAsset) async throws -> VideoFacts {
        do {
            let duration = try await asset.load(.duration)
            guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw VideoPostProcessingError.unreadableVideo
            }
            let (naturalSize, transform) = try await videoTrack.load(.naturalSize, .preferredTransform)
            let displayRect = CGRect(origin: .zero, size: naturalSize).applying(transform)
            let seconds = duration.seconds
            guard seconds.isFinite, seconds > 0 else {
                throw VideoPostProcessingError.unreadableVideo
            }
            return VideoFacts(
                durationSeconds: seconds,
                pixelWidth: Int(abs(displayRect.width).rounded()),
                pixelHeight: Int(abs(displayRect.height).rounded())
            )
        } catch let error as VideoPostProcessingError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw VideoPostProcessingError.unreadableVideo
        }
    }

    /// `Recording.mov` + " (Trimmed)" -> `Recording (Trimmed).mov`, then `Recording (Trimmed) 2.mov`, ... if taken.
    static func uniqueSiblingURL(of sourceURL: URL, nameSuffix: String, fileExtension: String) -> URL {
        let directory = sourceURL.deletingLastPathComponent()
        let baseName = sourceURL.deletingPathExtension().lastPathComponent + nameSuffix
        var candidate = directory.appendingPathComponent(baseName).appendingPathExtension(fileExtension)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName) \(counter)").appendingPathExtension(fileExtension)
            counter += 1
        }
        return candidate
    }

    /// AVAssetImageGenerator may round one dimension differently; every GIF frame must share the exact canvas size.
    private static func resized(_ image: CGImage, width: Int, height: Int) -> CGImage {
        guard image.width != width || image.height != height else { return image }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}

/// AVAssetExportSession is not Sendable, but `cancelExport()` is documented as safe to call while exporting.
private final class ExportSessionBox: @unchecked Sendable {
    let session: AVAssetExportSession
    init(_ session: AVAssetExportSession) { self.session = session }
}
