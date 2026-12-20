import AppKit
@preconcurrency import AVFoundation
import CoreDomain
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import VideoToolbox

/// Apple Silicon hardware-accelerated Screen & Smart Audio Recorder (Zero-Copy IOSurface -> VideoToolbox).
public actor HardwareScreenRecorder: ScreenRecordingEngineProtocol {
    private var activeStream: SCStream?
    private var micCaptureSession: AVCaptureSession?
    private var sampleWriter: RealTimeAssetSampleWriter?
    private var activeOutputURL: URL?

    public init() {}

    public var isRecording: Bool {
        activeStream != nil
    }

    public func availableMicrophones() async -> [AudioInputDevice] {
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices.map { device in
            AudioInputDevice(
                id: device.uniqueID,
                name: device.localizedName,
                isDefault: device.uniqueID == defaultID
            )
        }
    }

    public func startRecording(
        cropRect: CGRect?,
        windowID: UInt32?,
        configuration: RecordingConfiguration,
        outputURL: URL
    ) async throws {
        guard activeStream == nil else { return }
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }

        let scaleFactor = await MainActor.run {
            NSScreen.main?.backingScaleFactor ?? 2.0
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first else {
            throw LakeshotError.noDisplayAvailable
        }

        let ownBundleID = Bundle.main.bundleIdentifier
        let filter: SCContentFilter
        var pixelWidth: Int
        var pixelHeight: Int

        if let windowID,
           let targetWindow = content.windows.first(where: { $0.windowID == windowID }) {
            filter = SCContentFilter(desktopIndependentWindow: targetWindow)
            pixelWidth = Int(targetWindow.frame.width * scaleFactor)
            pixelHeight = Int(targetWindow.frame.height * scaleFactor)
        } else {
            // Per-Application System Audio Isolation:
            // Exclude non-target apps (muting their audio) while excepting visible windows so full screen video remains intact.
            switch configuration.systemAudioFilter {
            case .specificApplication(let targetBundleID, _):
                let excludedApps = content.applications.filter { app in
                    app.bundleIdentifier != targetBundleID
                }
                let visibleWindows = content.windows.filter { win in
                    win.owningApplication?.bundleIdentifier != ownBundleID
                }
                filter = SCContentFilter(
                    display: scDisplay,
                    excludingApplications: excludedApps,
                    exceptingWindows: visibleWindows
                )
            case .entireSystem, .muted:
                let ownWindows = content.windows.filter {
                    $0.owningApplication?.bundleIdentifier == ownBundleID
                }
                filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
            }

            if let cropRect, cropRect.width >= 32, cropRect.height >= 32 {
                pixelWidth = Int(cropRect.width * scaleFactor)
                pixelHeight = Int(cropRect.height * scaleFactor)
            } else {
                pixelWidth = Int(CGFloat(scDisplay.width) * scaleFactor)
                pixelHeight = Int(CGFloat(scDisplay.height) * scaleFactor)
            }
        }

        // Hardware encoders require even pixel dimensions
        pixelWidth = max(64, pixelWidth - (pixelWidth % 2))
        pixelHeight = max(64, pixelHeight - (pixelHeight % 2))

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = pixelWidth
        streamConfig.height = pixelHeight
        if let cropRect, windowID == nil, cropRect.width >= 32, cropRect.height >= 32 {
            streamConfig.sourceRect = cropRect
        }
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(24, configuration.framesPerSecond)))
        streamConfig.queueDepth = 5
        streamConfig.showsCursor = true
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA

        let recordSystemAudio = configuration.systemAudioFilter != .muted
        streamConfig.capturesAudio = recordSystemAudio
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.sampleRate = 48_000
        streamConfig.channelCount = 2

        let recordMic = configuration.captureMicrophone && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

        try? FileManager.default.removeItem(at: outputURL)
        let writerQueue = DispatchQueue(label: "com.mainlake.lakeshot.hardware.writer", qos: .userInteractive)
        let writer = try RealTimeAssetSampleWriter(
            outputURL: outputURL,
            width: pixelWidth,
            height: pixelHeight,
            codec: configuration.codec,
            fps: configuration.framesPerSecond,
            enableSystemAudio: recordSystemAudio,
            enableMicrophoneAudio: recordMic,
            queue: writerQueue
        )

        let stream = SCStream(filter: filter, configuration: streamConfig, delegate: nil)
        try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writerQueue)
        if recordSystemAudio {
            try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writerQueue)
        }

        if recordMic {
            let micSession = try configureMicrophoneSession(
                preferredDeviceID: configuration.selectedMicrophoneID,
                delegate: writer,
                queue: writerQueue
            )
            micSession.startRunning()
            self.micCaptureSession = micSession
        }

        try await stream.startCapture()
        self.activeStream = stream
        self.sampleWriter = writer
        self.activeOutputURL = outputURL
    }

    public func stopRecording() async throws -> URL {
        guard let stream = activeStream,
              let writer = sampleWriter,
              let outputURL = activeOutputURL else {
            throw LakeshotError.encodingFailed(reason: "No active recording session.")
        }

        self.activeStream = nil
        self.sampleWriter = nil
        self.activeOutputURL = nil

        try? await stream.stopCapture()
        if let mic = micCaptureSession {
            mic.stopRunning()
            self.micCaptureSession = nil
        }

        try await writer.finishWriting()
        return outputURL
    }

    private func configureMicrophoneSession(
        preferredDeviceID: String?,
        delegate: AVCaptureAudioDataOutputSampleBufferDelegate,
        queue: DispatchQueue
    ) throws -> AVCaptureSession {
        let session = AVCaptureSession()
        let micDevice: AVCaptureDevice? = if let preferredDeviceID {
            AVCaptureDevice(uniqueID: preferredDeviceID) ?? AVCaptureDevice.default(for: .audio)
        } else {
            AVCaptureDevice.default(for: .audio)
        }

        guard let micDevice else {
            throw LakeshotError.encodingFailed(reason: "Selected microphone device is unavailable.")
        }

        let input = try AVCaptureDeviceInput(device: micDevice)
        if session.canAddInput(input) {
            session.addInput(input)
        }

        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(delegate, queue: queue)
        if session.canAddOutput(output) {
            session.addOutput(output)
        }
        return session
    }
}

/// Serialized real-time sample writer running strictly on `writerQueue` for zero-lock, zero-copy hardware encoding.
final class RealTimeAssetSampleWriter: NSObject, SCStreamOutput, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput?
    private let micAudioInput: AVAssetWriterInput?
    private let queue: DispatchQueue

    private var hasStartedSession = false
    private var isFinishing = false

    init(
        outputURL: URL,
        width: Int,
        height: Int,
        codec: HardwareVideoCodec,
        fps: Int,
        enableSystemAudio: Bool,
        enableMicrophoneAudio: Bool,
        queue: DispatchQueue
    ) throws {
        self.queue = queue
        self.assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mov)

        let avCodec: AVVideoCodecType = (codec == .hevc) ? .hevc : .h264
        // Adaptive hardware bitrate: crisp retina text clarity without bloating static meeting slides
        let targetBitrate = max(4_000_000, Int(Double(width * height) * 1.6))

        let compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: targetBitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps * 2
        ]

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compressionProps
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        if assetWriter.canAdd(vInput) {
            assetWriter.add(vInput)
        }
        self.videoInput = vInput

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ]

        if enableSystemAudio {
            let sysInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            sysInput.expectsMediaDataInRealTime = true
            sysInput.marksOutputTrackAsEnabled = true
            if assetWriter.canAdd(sysInput) {
                assetWriter.add(sysInput)
            }
            self.systemAudioInput = sysInput
        } else {
            self.systemAudioInput = nil
        }

        if enableMicrophoneAudio {
            let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            mInput.expectsMediaDataInRealTime = true
            mInput.marksOutputTrackAsEnabled = true
            if assetWriter.canAdd(mInput) {
                assetWriter.add(mInput)
            }
            self.micAudioInput = mInput
        } else {
            self.micAudioInput = nil
        }

        super.init()

        guard assetWriter.startWriting() else {
            throw LakeshotError.encodingFailed(
                reason: assetWriter.error?.localizedDescription ?? "AVAssetWriter failed to start."
            )
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        autoreleasepool {
            guard !isFinishing, CMSampleBufferDataIsReady(sampleBuffer) else { return }

            switch type {
            case .screen:
                guard isCompleteScreenFrame(sampleBuffer) else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                if !hasStartedSession {
                    assetWriter.startSession(atSourceTime: pts)
                    hasStartedSession = true
                }
                if videoInput.isReadyForMoreMediaData {
                    videoInput.append(sampleBuffer)
                }

            case .audio:
                guard hasStartedSession,
                      let systemAudioInput,
                      systemAudioInput.isReadyForMoreMediaData else { return }
                systemAudioInput.append(sampleBuffer)

            default:
                break
            }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        autoreleasepool {
            guard !isFinishing,
                  hasStartedSession,
                  CMSampleBufferDataIsReady(sampleBuffer),
                  let micAudioInput,
                  micAudioInput.isReadyForMoreMediaData else { return }
            micAudioInput.append(sampleBuffer)
        }
    }

    func finishWriting() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.isFinishing = true
                guard self.hasStartedSession else {
                    self.assetWriter.cancelWriting()
                    continuation.resume(
                        throwing: LakeshotError.encodingFailed(reason: "Recording stopped before first frame arrived.")
                    )
                    return
                }

                self.videoInput.markAsFinished()
                self.systemAudioInput?.markAsFinished()
                self.micAudioInput?.markAsFinished()

                self.assetWriter.finishWriting {
                    if let error = self.assetWriter.error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            }
        }
    }

    private func isCompleteScreenFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let rawStatus = attachments[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else {
            return false
        }
        return status == .complete
    }
}
