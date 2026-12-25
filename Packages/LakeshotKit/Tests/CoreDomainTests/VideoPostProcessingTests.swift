import AppKit
import AVFoundation
import CoreDomain
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
@testable import LakeshotUI
import MacSystemBridge
@testable import MediaEncoding
import Testing

@Suite("Post-Recording Trim & GIF Export")
struct VideoPostProcessingTests {
    @Test("Passthrough trim saves a new sibling file with the selected duration, same codec/size and every audio track")
    func trimKeepsCodecDimensionsAndAllAudioTracks() async throws {
        let workspace = try TemporaryWorkspace()
        defer { workspace.remove() }
        let sourceURL = workspace.directory.appendingPathComponent("Synthetic Recording.mov")
        try await SyntheticVideoFactory.write(
            to: sourceURL, width: 640, height: 360, fps: 30, frameCount: 60, audioTrackCount: 2
        )

        let processor = VideoPostProcessor()
        let summary = try await processor.loadSummary(of: sourceURL)
        #expect(abs(summary.durationSeconds - 2.0) < 0.1)
        #expect(summary.pixelWidth == 640 && summary.pixelHeight == 360)
        #expect(summary.audioTrackCount == 2)
        #expect(summary.fileSizeBytes > 0)

        let trimmedURL = try await processor.trimVideo(
            at: sourceURL,
            to: VideoTimeRange(startSeconds: 0.5, endSeconds: 1.5)
        )
        #expect(trimmedURL.lastPathComponent == "Synthetic Recording (Trimmed).mov")
        #expect(trimmedURL.deletingLastPathComponent().path == sourceURL.deletingLastPathComponent().path)
        #expect(FileManager.default.fileExists(atPath: sourceURL.path))

        let trimmed = AVURLAsset(url: trimmedURL)
        let trimmedDuration = try await trimmed.load(.duration).seconds
        #expect(abs(trimmedDuration - 1.0) < 0.1)

        let videoTracks = try await trimmed.loadTracks(withMediaType: .video)
        #expect(videoTracks.count == 1)
        let size = try await videoTracks[0].load(.naturalSize)
        #expect(Int(size.width) == 640 && Int(size.height) == 360)

        // Passthrough means the compressed video is copied as-is, never re-encoded to another codec.
        let sourceCodec = try await Self.videoCodec(of: AVURLAsset(url: sourceURL))
        let trimmedCodec = try await Self.videoCodec(of: trimmed)
        #expect(trimmedCodec == sourceCodec)

        let audioTracks = try await trimmed.loadTracks(withMediaType: .audio)
        #expect(audioTracks.count == 2)
        for track in audioTracks {
            let range = try await track.load(.timeRange)
            #expect(abs(range.duration.seconds - 1.0) < 0.15)
        }

        // A second trim never overwrites the first one.
        let secondURL = try await processor.trimVideo(at: sourceURL, to: VideoTimeRange(startSeconds: 0, endSeconds: 0.5))
        #expect(secondURL.lastPathComponent == "Synthetic Recording (Trimmed) 2.mov")

        await #expect(throws: VideoPostProcessingError.emptySelection) {
            _ = try await processor.trimVideo(at: sourceURL, to: VideoTimeRange(startSeconds: 1.0, endSeconds: 1.0))
        }
    }

    @Test("GIF export of the whole video produces duration x fps frames scaled to the max width")
    func gifExportWholeVideoFrameCountAndDimensions() async throws {
        let workspace = try TemporaryWorkspace()
        defer { workspace.remove() }
        let sourceURL = workspace.directory.appendingPathComponent("Clip.mov")
        try await SyntheticVideoFactory.write(
            to: sourceURL, width: 640, height: 360, fps: 30, frameCount: 60, audioTrackCount: 1
        )

        let progress = ProgressRecorder()
        let gifURL = try await VideoPostProcessor().exportGIF(
            from: sourceURL,
            range: nil,
            options: GIFExportOptions(framesPerSecond: 10, maxPixelWidth: 480),
            onProgress: { progress.record($0) }
        )
        #expect(gifURL.lastPathComponent == "Clip.gif")

        let gif = try GIFInspection(url: gifURL)
        #expect(gif.frameCount == 20)
        #expect(gif.pixelWidth == 480 && gif.pixelHeight == 270)
        #expect(abs(gif.frameDelays.reduce(0, +) - 2.0) < 0.05)
        #expect(gif.loopCount == 0)

        let values = progress.values
        #expect(values.first == 0)
        #expect(values.last == 1)
        #expect(values == values.sorted())
    }

    @Test("GIF export of a trimmed range only covers that range and never upscales small videos")
    func gifExportTrimmedRangeAtEveryFrameRate() async throws {
        let workspace = try TemporaryWorkspace()
        defer { workspace.remove() }
        let sourceURL = workspace.directory.appendingPathComponent("Clip.mp4")
        try await SyntheticVideoFactory.write(
            to: sourceURL, width: 640, height: 360, fps: 30, frameCount: 60, audioTrackCount: 0
        )
        let processor = VideoPostProcessor()
        let range = VideoTimeRange(startSeconds: 0.5, endSeconds: 1.5)

        for fps in GIFExportOptions.supportedFrameRates {
            let gifURL = try await processor.exportGIF(
                from: sourceURL,
                range: range,
                options: GIFExportOptions(framesPerSecond: fps, maxPixelWidth: 960),
                onProgress: { _ in }
            )
            let gif = try GIFInspection(url: gifURL)
            #expect(gif.frameCount == fps)
            #expect(gif.pixelWidth == 640 && gif.pixelHeight == 360)
        }

        // The synthetic video is red in its first half and blue in its second: a GIF of the tail must start blue.
        let tailURL = try await processor.exportGIF(
            from: sourceURL,
            range: VideoTimeRange(startSeconds: 1.2, endSeconds: 1.8),
            options: GIFExportOptions(framesPerSecond: 10, maxPixelWidth: 480),
            onProgress: { _ in }
        )
        let tail = try GIFInspection(url: tailURL)
        #expect(tail.frameCount == 6)
        let pixel = try tail.centerPixelOfFirstFrame()
        #expect(pixel.blue > 150 && pixel.red < 100)
    }

    @Test("GIF export refuses ranges longer than the duration limit and leaves no file behind")
    func gifExportEnforcesDurationLimit() async throws {
        let workspace = try TemporaryWorkspace()
        defer { workspace.remove() }
        let sourceURL = workspace.directory.appendingPathComponent("Long.mov")
        // 33 seconds at 2 fps: longer than the 30 second GIF limit but cheap to synthesize.
        try await SyntheticVideoFactory.write(
            to: sourceURL, width: 320, height: 180, fps: 2, frameCount: 66, audioTrackCount: 0
        )
        let processor = VideoPostProcessor()

        do {
            _ = try await processor.exportGIF(from: sourceURL, range: nil, options: GIFExportOptions(), onProgress: { _ in })
            Issue.record("Expected the duration limit to be enforced")
        } catch let error as VideoPostProcessingError {
            guard case .gifDurationLimitExceeded(let requested, let limit) = error else {
                Issue.record("Unexpected error \(error)")
                return
            }
            #expect(limit == GIFExportOptions.maximumDurationSeconds)
            #expect(requested > limit)
            #expect(error.errorDescription?.contains("30 seconds") == true)
        }
        #expect(workspace.files(withExtension: "gif").isEmpty)

        // Limiting the range to the maximum makes the same video exportable.
        let limited = VideoTimeRange(startSeconds: 0, endSeconds: 33)
            .limited(toMaximumDuration: GIFExportOptions.maximumDurationSeconds)
        let gifURL = try await processor.exportGIF(
            from: sourceURL,
            range: limited,
            options: GIFExportOptions(framesPerSecond: 10, maxPixelWidth: 480),
            onProgress: { _ in }
        )
        #expect(try GIFInspection(url: gifURL).frameCount == 300)
    }

    @Test("Cancelling a GIF export stops it and leaves no partial GIF next to the video")
    func gifExportCancellation() async throws {
        let workspace = try TemporaryWorkspace()
        defer { workspace.remove() }
        let sourceURL = workspace.directory.appendingPathComponent("Clip.mov")
        try await SyntheticVideoFactory.write(
            to: sourceURL, width: 640, height: 360, fps: 30, frameCount: 90, audioTrackCount: 0
        )

        let exportTask = Task {
            try await VideoPostProcessor().exportGIF(
                from: sourceURL,
                range: nil,
                options: GIFExportOptions(framesPerSecond: 20, maxPixelWidth: 960),
                onProgress: { _ in }
            )
        }
        exportTask.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await exportTask.value
        }
        #expect(workspace.files(withExtension: "gif").isEmpty)
    }

    @Test("GIF options compute frame counts and aspect-preserving sizes; ranges clamp to the video")
    func gifOptionsAndRangeMath() {
        #expect(GIFExportOptions.supportedFrameRates == [10, 15, 20])
        #expect(GIFExportOptions.supportedMaxWidths == [480, 720, 960])

        let options = GIFExportOptions(framesPerSecond: 15, maxPixelWidth: 720)
        #expect(options.frameCount(forDuration: 2.0) == 30)
        #expect(options.frameCount(forDuration: 0.6) == 9)
        #expect(options.frameCount(forDuration: 0.001) == 1)

        let retina = options.outputPixelSize(sourceWidth: 3024, sourceHeight: 1964)
        #expect(retina.width == 720 && retina.height == 468)
        let small = options.outputPixelSize(sourceWidth: 400, sourceHeight: 300)
        #expect(small.width == 400 && small.height == 300)

        let clamped = VideoTimeRange(startSeconds: -3, endSeconds: 99).clamped(toDuration: 12)
        #expect(clamped == VideoTimeRange(startSeconds: 0, endSeconds: 12))
        #expect(clamped.durationSeconds == 12)
        let inverted = VideoTimeRange(startSeconds: 8, endSeconds: 2).clamped(toDuration: 12)
        #expect(inverted.durationSeconds == 0)
        let limited = VideoTimeRange(startSeconds: 5, endSeconds: 50).limited(toMaximumDuration: 30)
        #expect(limited == VideoTimeRange(startSeconds: 5, endSeconds: 35))
    }


    @Test("Long GIFs are encoded as memory-bounded segments and stitched into one valid animation")
    func gifExportStitchesSegmentsLosslessly() async throws {
        let workspace = try TemporaryWorkspace()
        defer { workspace.remove() }
        let sourceURL = workspace.directory.appendingPathComponent("Clip.mov")
        try await SyntheticVideoFactory.write(
            to: sourceURL, width: 640, height: 360, fps: 30, frameCount: 60, audioTrackCount: 0
        )

        // A 1-byte budget forces the minimum segment size: 20 frames become segments of 8 + 8 + 4.
        #expect(VideoPostProcessor.framesPerSegment(width: 480, height: 270, memoryBudgetBytes: 1) == 8)
        #expect(VideoPostProcessor.framesPerSegment(width: 960, height: 540, memoryBudgetBytes: 256 * 1_048_576) >= 60)

        let gifURL = try await VideoPostProcessor(gifWorkingMemoryBudgetBytes: 1).exportGIF(
            from: sourceURL,
            range: nil,
            options: GIFExportOptions(framesPerSecond: 10, maxPixelWidth: 480),
            onProgress: { _ in }
        )
        #expect(workspace.files(withExtension: "gif").count == 1)

        let gif = try GIFInspection(url: gifURL)
        #expect(gif.frameCount == 20)
        #expect(gif.pixelWidth == 480 && gif.pixelHeight == 270)
        #expect(gif.frameDelays.allSatisfy { abs($0 - 0.1) < 0.001 })
        #expect(gif.loopCount == 0)

        // Frames from every segment decode with the right colors (red first half, blue second half),
        // which proves the per-segment palettes survived the stitch.
        // (Frame 10 sits exactly on the color change, so it may legitimately be either color.)
        for frameIndex in [0, 7, 8, 9] {
            let pixel = try gif.pixel(ofFrame: frameIndex, atX: 5, y: 5)
            #expect(pixel.red > 150 && pixel.blue < 100, "frame \(frameIndex)")
        }
        for frameIndex in [11, 15, 16, 19] {
            let pixel = try gif.pixel(ofFrame: frameIndex, atX: 5, y: 5)
            #expect(pixel.blue > 150 && pixel.red < 100, "frame \(frameIndex)")
        }
    }

    private static func videoCodec(of asset: AVURLAsset) async throws -> FourCharCode? {
        let track = try await asset.loadTracks(withMediaType: .video).first
        let descriptions = try await track?.load(.formatDescriptions)
        return descriptions?.first.map { CMFormatDescriptionGetMediaSubType($0) }
    }
}

// MARK: - Test Support

private struct TemporaryWorkspace {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LakeshotPostProcessingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func files(withExtension fileExtension: String) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.pathExtension == fileExtension }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Double] = []

    func record(_ value: Double) {
        lock.withLock { recorded.append(value) }
    }

    var values: [Double] {
        lock.withLock { recorded }
    }
}

/// Reads back an exported GIF through ImageIO.
private struct GIFInspection {
    let frameCount: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let frameDelays: [Double]
    let loopCount: Int?
    private let source: CGImageSource

    init(url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw VideoPostProcessingError.gifExportFailed(reason: "Test could not open \(url.lastPathComponent)")
        }
        self.source = source
        #expect(CGImageSourceGetType(source) as String? == "com.compuserve.gif")
        frameCount = CGImageSourceGetCount(source)

        var delays: [Double] = []
        var widths: Set<Int> = []
        var heights: Set<Int> = []
        for index in 0..<frameCount {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            if let width = properties[kCGImagePropertyPixelWidth] as? Int { widths.insert(width) }
            if let height = properties[kCGImagePropertyPixelHeight] as? Int { heights.insert(height) }
            let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] ?? [:]
            delays.append(gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0)
        }
        // Every frame must share one canvas size.
        #expect(widths.count == 1 && heights.count == 1)
        pixelWidth = widths.first ?? 0
        pixelHeight = heights.first ?? 0
        frameDelays = delays

        let fileProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let gifFile = fileProperties[kCGImagePropertyGIFDictionary] as? [CFString: Any] ?? [:]
        loopCount = gifFile[kCGImagePropertyGIFLoopCount] as? Int
    }

    func centerPixelOfFirstFrame() throws -> (red: Int, green: Int, blue: Int) {
        try pixel(ofFrame: 0, atX: pixelWidth / 2, y: pixelHeight / 2)
    }

    func pixel(ofFrame frameIndex: Int, atX x: Int, y: Int) throws -> (red: Int, green: Int, blue: Int) {
        guard let image = CGImageSourceCreateImageAtIndex(source, frameIndex, nil) else {
            throw VideoPostProcessingError.gifExportFailed(reason: "Test could not decode GIF frame \(frameIndex)")
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Shift the image so the requested pixel lands on the single destination pixel.
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }
}

/// Writes short H.264 videos (red first half, blue second half) with optional silent AAC audio tracks.
private enum SyntheticVideoFactory {
    static func write(
        to url: URL,
        width: Int,
        height: Int,
        fps: Int32,
        frameCount: Int,
        audioTrackCount: Int
    ) async throws {
        let fileType: AVFileType = url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)

        let videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        // Real-time mode keeps inputs ready instead of stalling on the writer's interleaving heuristics.
        videoInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)

        let sampleRate = 44_100.0
        var audioInputs: [AVAssetWriterInput] = []
        for _ in 0..<audioTrackCount {
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 96_000
                ]
            )
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            audioInputs.append(input)
        }

        guard writer.startWriting() else {
            throw writer.error ?? VideoPostProcessingError.unreadableVideo
        }
        writer.startSession(atSourceTime: .zero)

        // Video and audio are appended interleaved: one frame, then the matching slice of audio per track.
        let durationSeconds = Double(frameCount) / Double(fps)
        let totalAudioFrames = Int(durationSeconds * sampleRate)
        var audioFramesWritten = 0

        for frameIndex in 0..<frameCount {
            try await waitUntilReady(videoInput)
            let isFirstHalf = frameIndex < frameCount / 2
            let buffer = try makePixelBuffer(
                width: width,
                height: height,
                red: isFirstHalf ? 220 : 20,
                green: 30,
                blue: isFirstHalf ? 20 : 220
            )
            let time = CMTime(value: CMTimeValue(frameIndex), timescale: fps)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? VideoPostProcessingError.unreadableVideo
            }

            guard !audioInputs.isEmpty else { continue }
            let audioTarget = frameIndex == frameCount - 1
                ? totalAudioFrames
                : Int(Double(frameIndex + 1) / Double(fps) * sampleRate)
            var cursor = audioFramesWritten
            while cursor < audioTarget {
                let count = min(4_410, audioTarget - cursor)
                for input in audioInputs {
                    try await waitUntilReady(input)
                    let sample = try makeSilentAudioSampleBuffer(frameCount: count, sampleRate: sampleRate, startFrame: cursor)
                    guard input.append(sample) else {
                        throw writer.error ?? VideoPostProcessingError.unreadableVideo
                    }
                }
                cursor += count
            }
            audioFramesWritten = audioTarget
        }
        videoInput.markAsFinished()
        audioInputs.forEach { $0.markAsFinished() }

        writer.endSession(atSourceTime: CMTime(seconds: durationSeconds, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? VideoPostProcessingError.unreadableVideo
        }
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput) async throws {
        var waitedMilliseconds = 0
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(2))
            waitedMilliseconds += 2
            if waitedMilliseconds > 10_000 {
                throw VideoPostProcessingError.trimFailed(reason: "Synthetic video writer stalled")
            }
        }
    }

    private static func makePixelBuffer(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) throws -> CVPixelBuffer {
        var pixelBufferOut: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBufferOut)
        guard let pixelBuffer = pixelBufferOut else { throw VideoPostProcessingError.unreadableVideo }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    row[x * 4 + 0] = blue
                    row[x * 4 + 1] = green
                    row[x * 4 + 2] = red
                    row[x * 4 + 3] = 255
                }
            }
        }
        return pixelBuffer
    }

    private static func makeSilentAudioSampleBuffer(frameCount: Int, sampleRate: Double, startFrame: Int) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatOut: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil,
            asbd: &description,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatOut
        )

        let byteCount = frameCount * 4
        var blockOut: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockOut
        )
        guard let format = formatOut, let block = blockOut else { throw VideoPostProcessingError.unreadableVideo }
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)

        var sampleOut: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: frameCount,
            presentationTimeStamp: CMTime(value: CMTimeValue(startFrame), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil,
            sampleBufferOut: &sampleOut
        )
        guard let sample = sampleOut else { throw VideoPostProcessingError.unreadableVideo }
        return sample
    }
}

// MARK: - Coordinator Wiring

@Suite("Post-Recording Card Presentation")
struct PostRecordingCardPresentationTests {
    @Test("Stopping a single-file recording shows the floating recording card instead of only revealing in Finder")
    @MainActor
    func singleFileRecordingPresentsFloatingCard() async throws {
        let workspace = try TemporaryWorkspace()
        defer { workspace.remove() }
        let recordingURL = workspace.directory.appendingPathComponent("Lakeshot Recording.mov")
        try await SyntheticVideoFactory.write(
            to: recordingURL, width: 640, height: 360, fps: 30, frameCount: 30, audioTrackCount: 0
        )

        let engine = StubCaptureEngine()
        let exportService = MacClipboardAndExportService(
            pasteboardName: NSPasteboard.Name("com.mainlake.lakeshot.test.postrecording.\(UUID().uuidString)")
        )
        // Duration 0 disables auto-hide so the card cannot disappear while the test looks for it.
        let repository = StubSettingsRepository(LakeshotSettings(quickOverlayDurationSeconds: 0))
        let coordinator = LakeshotCoordinator(
            captureUseCase: CaptureScreenUseCase(
                captureEngine: engine,
                exportService: exportService,
                settingsRepository: repository
            ),
            captureEngine: engine,
            recordingEngine: StubRecorder(savedURLs: [recordingURL]),
            exportService: exportService,
            permissionService: StubPermissionService(),
            settingsRepository: repository,
            videoPostProcessor: VideoPostProcessor()
        )

        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        coordinator.startFullscreenRecording()
        for _ in 0..<100 where !coordinator.isRecordingVideo {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(coordinator.isRecordingVideo)
        coordinator.stopActiveRecording()

        var card: NSPanel?
        for _ in 0..<100 where card == nil {
            try await Task.sleep(for: .milliseconds(50))
            card = application.windows
                .filter { !existingWindows.contains(ObjectIdentifier($0)) }
                .compactMap { $0 as? NSPanel }
                // Tests running at the same time may have an on-screen message open, at a higher level.
                .first { $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) && $0.level == .floating }
        }
        defer { card?.close() }

        #expect(card != nil)
        #expect(card?.frame.width == 356)
        #expect((card?.frame.height ?? 0) > 200 && (card?.frame.height ?? 0) < 300)
        #expect(card?.level == .floating)
        #expect(coordinator.isRecordingVideo == false)
        #expect(coordinator.statusBannerMessage == "Saved recording: Lakeshot Recording.mov")
    }
}

private final class StubCaptureEngine: ScreenCaptureEngineProtocol, @unchecked Sendable {
    func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot { throw LakeshotError.noDisplayAvailable }
    func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] { [] }
    func captureActiveDisplay() async throws -> CapturedArtifact { throw LakeshotError.noDisplayAvailable }
    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact { throw LakeshotError.windowNotFound }
    func captureMultipleWindows(windowIDs: [UInt32], layout: MultiWindowLayoutStyle, includeShadow: Bool) async throws -> CapturedArtifact {
        throw LakeshotError.windowNotFound
    }
    func listCapturableApplications() async throws -> [CapturableApplication] { [] }
}

private final class StubSettingsRepository: SettingsRepositoryProtocol, @unchecked Sendable {
    let settings: LakeshotSettings
    init(_ settings: LakeshotSettings) { self.settings = settings }
    func loadSettings() -> LakeshotSettings { settings }
    func saveSettings(_ settings: LakeshotSettings) {}
}

private final class StubRecorder: ScreenRecordingEngineProtocol, @unchecked Sendable {
    let savedURLs: [URL]
    init(savedURLs: [URL]) { self.savedURLs = savedURLs }
    var isRecording: Bool { false }
    func availableMicrophones() async -> [AudioInputDevice] { [] }
    func startRecording(target: RecordingTarget, configuration: RecordingConfiguration, outputDirectoryURL: URL) async throws {}
    func stopRecording() async throws -> [URL] { savedURLs }
}

private final class StubPermissionService: PermissionServiceProtocol, @unchecked Sendable {
    func currentStatus() async -> PermissionStatus {
        PermissionStatus(screenCaptureGranted: true, microphoneGranted: true, accessibilityGranted: true)
    }
    func requestScreenCaptureAccess() async -> Bool { true }
    func requestMicrophoneAccess() async -> Bool { true }
    func requestAccessibilityAccessIfNeeded() -> Bool { true }
}
