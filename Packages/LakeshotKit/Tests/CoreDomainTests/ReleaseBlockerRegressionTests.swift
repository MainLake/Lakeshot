import AnnotationCanvas
import AVFoundation
import CoreDomain
import CoreGraphics
import Foundation
import MacSystemBridge
@testable import MediaEncoding
import Testing

@Suite("Release Blocker Regression Tests")
struct ReleaseBlockerRegressionTests {
    // MARK: - Settings survive updates that add fields

    @Test("Settings saved by an older version keep the user's values and take defaults for new fields")
    func settingsDecodeToleratesMissingFields() throws {
        var custom = LakeshotSettings()
        custom.copyToClipboardAutomatically = false
        custom.defaultImageFormat = .jpeg
        custom.previewCorner = .topLeft
        custom.recording.framesPerSecond = 30
        custom.recording.systemAudioFilter = .muted
        custom.recording.containerFormat = .mp4

        // Simulate a file written before some fields existed.
        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(custom)) as? [String: Any]
        )
        json.removeValue(forKey: "playCaptureSound")
        json.removeValue(forKey: "quickOverlayDurationSeconds")
        var recording = try #require(json["recording"] as? [String: Any])
        recording.removeValue(forKey: "qualityPreset")
        recording.removeValue(forKey: "keystrokeHUDPosition")
        json["recording"] = recording
        let oldData = try JSONSerialization.data(withJSONObject: json)

        // The strict decoder is what used to run: it rejects the file, which reset everything.
        #expect((try? JSONDecoder().decode(LakeshotSettings.self, from: oldData)) == nil)

        let loaded = try #require(UserDefaultsSettingsRepository.decodeTolerantly(oldData))
        #expect(loaded.copyToClipboardAutomatically == false)
        #expect(loaded.defaultImageFormat == .jpeg)
        #expect(loaded.previewCorner == .topLeft)
        #expect(loaded.recording.framesPerSecond == 30)
        #expect(loaded.recording.systemAudioFilter == .muted)
        #expect(loaded.recording.containerFormat == .mp4)

        let defaults = LakeshotSettings()
        #expect(loaded.playCaptureSound == defaults.playCaptureSound)
        #expect(loaded.quickOverlayDurationSeconds == defaults.quickOverlayDurationSeconds)
        #expect(loaded.recording.qualityPreset == defaults.recording.qualityPreset)
        #expect(loaded.recording.keystrokeHUDPosition == defaults.recording.keystrokeHUDPosition)
    }

    @Test("Invalid preference types are rejected and unknown future fields are ignored")
    func settingsSchema() {
        let invalid = Data(#"{"playCaptureSound":"yes"}"#.utf8)
        #expect(UserDefaultsSettingsRepository.decodeTolerantly(invalid) == nil)
        let future = Data(#"{"future":42,"playCaptureSound":false}"#.utf8)
        #expect(UserDefaultsSettingsRepository.decodeTolerantly(future)?.playCaptureSound == false)
    }

    @Test("Per-app audio choice and current-format settings round-trip unchanged")
    func settingsRoundTripKeepsEnumPayloads() throws {
        var custom = LakeshotSettings()
        custom.recording.systemAudioFilter = .specificApplication(bundleIdentifier: "us.zoom.xos", displayName: "zoom.us")
        let data = try JSONEncoder().encode(custom)
        #expect(UserDefaultsSettingsRepository.decodeTolerantly(data) == custom)

        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "playCaptureSound")
        let trimmed = try JSONSerialization.data(withJSONObject: json)
        let loaded = try #require(UserDefaultsSettingsRepository.decodeTolerantly(trimmed))
        #expect(loaded.recording.systemAudioFilter == custom.recording.systemAudioFilter)

        #expect(UserDefaultsSettingsRepository.decodeTolerantly(Data("not json".utf8)) == nil)
    }

    // MARK: - Editor coordinates after crop / backdrop

    @Test("Canvas mapping matches the rendered output for crop and backdrop, and round-trips points")
    func canvasMappingMatchesRenderer() throws {
        let base = Self.makeSolidImage(width: 1000, height: 700)
        let renderer = AnnotationRenderer()

        let plain = renderer.canvasMapping(baseWidth: 1000, baseHeight: 700, items: [])
        #expect(plain == .identity)

        let crop = AnnotationItem(tool: .crop, startPoint: CGPoint(x: 0.2, y: 0.1), endPoint: CGPoint(x: 0.7, y: 0.6))
        let items = [crop]

        // Crop only: output is exactly the cropped region.
        let croppedOut = renderer.render(baseImage: base, items: items)
        #expect(croppedOut.width == 500 && croppedOut.height == 350)
        let cropMapping = renderer.canvasMapping(baseWidth: 1000, baseHeight: 700, items: items)
        // The centre of the cropped preview is the centre of the crop region in the source image.
        let centre = cropMapping.toSource(CGPoint(x: 0.5, y: 0.5))
        #expect(abs(centre.x - 0.45) < 0.002 && abs(centre.y - 0.35) < 0.002)
        // Before the fix this point was used as-is (0.5, 0.5), landing the annotation elsewhere.
        #expect(abs(centre.x - 0.5) > 0.04)

        // Crop + backdrop: content is inset by the padding the renderer really adds.
        let framedOut = renderer.render(baseImage: base, items: items, backdrop: .oceanGradient)
        let framed = renderer.canvasMapping(baseWidth: 1000, baseHeight: 700, items: items, backdrop: .oceanGradient)
        let padX = framed.contentRect.minX * CGFloat(framedOut.width)
        let padY = framed.contentRect.minY * CGFloat(framedOut.height)
        #expect(abs(padX - padY) < 0.5)
        #expect(abs(framed.contentRect.width * CGFloat(framedOut.width) - 500) < 0.5)
        #expect(abs(framed.contentRect.height * CGFloat(framedOut.height) - 350) < 0.5)
        #expect(abs(CGFloat(framedOut.width) - (500 + padX * 2)) < 0.5)

        // Top-left of the framed content is the crop origin; margin clicks snap to the image edge.
        let origin = framed.toSource(framed.contentRect.origin)
        #expect(abs(origin.x - 0.2) < 0.002 && abs(origin.y - 0.1) < 0.002)
        let margin = framed.toSource(.zero)
        #expect(abs(margin.x - 0.2) < 0.002 && abs(margin.y - 0.1) < 0.002)

        for p in [CGPoint(x: 0.25, y: 0.15), CGPoint(x: 0.45, y: 0.35), CGPoint(x: 0.69, y: 0.59)] {
            let back = framed.toSource(framed.toOutput(p))
            #expect(abs(back.x - p.x) < 0.0001 && abs(back.y - p.y) < 0.0001)
        }
    }

    // MARK: - Smart Mix

    @Test("Smart Mix folds system + microphone tracks into one audio track without touching video",
          .enabled("H.264 MOV writer unavailable") { await TestCapabilities.video(.h264, .mov, 320, 240) })
    func smartMixProducesSingleAudioTrack() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lakeshot-mix-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let movieURL = dir.appendingPathComponent("two-tracks.mov")
        try await Self.makeMovieWithTwoAudioTracks(at: movieURL, in: dir)

        let before = AVURLAsset(url: movieURL)
        #expect(try await before.loadTracks(withMediaType: .audio).count == 2)
        let beforeDuration = try await before.load(.duration).seconds

        try await AudioTrackMixdown.mixToSingleTrack(fileAt: movieURL)

        let after = AVURLAsset(url: movieURL)
        let audioTracks = try await after.loadTracks(withMediaType: .audio)
        let videoTracks = try await after.loadTracks(withMediaType: .video)
        #expect(audioTracks.count == 1)
        #expect(videoTracks.count == 1)
        let size = try await videoTracks[0].load(.naturalSize)
        #expect(Int(size.width) == 320 && Int(size.height) == 240)
        let afterDuration = try await after.load(.duration).seconds
        #expect(abs(afterDuration - beforeDuration) < 0.2)
        let audioDuration = try await audioTracks[0].load(.timeRange).duration.seconds
        #expect(audioDuration > 0.7)

        // No stray temp files, and a second pass is a no-op.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix(".lakeshot-mix-") }
        #expect(leftovers.isEmpty)
        try await AudioTrackMixdown.mixToSingleTrack(fileAt: movieURL)
        #expect(try await AVURLAsset(url: movieURL).loadTracks(withMediaType: .audio).count == 1)
    }

    // MARK: - Helpers

    private static func makeSolidImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private static func makeToneFile(at url: URL, frequency: Double) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2
            ]
        )
        let frames: AVAudioFrameCount = 48_000
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for i in 0..<Int(frames) {
                samples[i] = Float(sin(2.0 * Double.pi * frequency * Double(i) / 48_000.0)) * 0.3
            }
        }
        try file.write(from: buffer)
    }

    private static func makeSilentVideo(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 240
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 240
            ]
        )
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let deadline = ContinuousClock.now + .seconds(15)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData {
                try #require(writer.status == .writing && ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &pixelBuffer)
            let buffer = try #require(pixelBuffer)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(40 + frame * 5), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    private static func makeMovieWithTwoAudioTracks(at url: URL, in dir: URL) async throws {
        let videoURL = dir.appendingPathComponent("video.mov")
        let toneA = dir.appendingPathComponent("system.m4a")
        let toneB = dir.appendingPathComponent("mic.m4a")
        try await makeSilentVideo(at: videoURL)
        try makeToneFile(at: toneA, frequency: 440)
        try makeToneFile(at: toneB, frequency: 880)

        let composition = AVMutableComposition()
        for (sourceURL, mediaType) in [(videoURL, AVMediaType.video), (toneA, .audio), (toneB, .audio)] {
            let asset = AVURLAsset(url: sourceURL)
            let sourceTrack = try #require(try await asset.loadTracks(withMediaType: mediaType).first)
            let range = try await sourceTrack.load(.timeRange)
            let track = try #require(
                composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
            )
            try track.insertTimeRange(range, of: sourceTrack, at: .zero)
        }

        let export = try #require(
            AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        )
        try await export.export(to: url, as: .mov)
    }
}
