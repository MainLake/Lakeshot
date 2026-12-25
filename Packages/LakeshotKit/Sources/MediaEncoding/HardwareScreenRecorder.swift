import AppKit
@preconcurrency import AVFoundation
import CoreDomain
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Metal
@preconcurrency import ScreenCaptureKit
import VideoToolbox

private let kRecordedEffectOverlayTitle = "LakeshotRecordedEffectOverlay"

/// Apple Silicon hardware-accelerated Screen, Multi-Window Studio & Smart Audio Recorder.
/// Supports Single Display, Area, Single Window, and Multi-Window Simultaneous Recording
/// (Live GPU Side-by-Side Composed Video, Separate Independent ISO Files for Video Editors, or Both).
public actor HardwareScreenRecorder: ScreenRecordingEngineProtocol {
    private var activeStreams: [SCStream] = []
    private var micCaptureSession: AVCaptureSession?
    private var phase = RecordingPhase.idle
    private var outputs: [(writer: FinishableAssetWriter, url: URL)] = []
    private var strongStreamOutputs: [NSObject] = []
    private var activeAudioMixMode: AudioTrackMixMode = .smartMixSingleTrack
    private var interruptionHandler: (@Sendable () -> Void)?
    /// Streams that still deliver video. The session is interrupted when none is left.
    private var liveVideoStreams: Set<ObjectIdentifier> = []
    /// Display stream and display whose filter must follow Lakeshot's own overlay windows.
    private var displayStream: (stream: SCStream, displayID: CGDirectDisplayID)?

    public init() {}

    public func setInterruptionHandler(_ handler: @escaping @Sendable () -> Void) {
        interruptionHandler = handler
    }

    public func refreshRecordedOverlays() async {
        guard phase == .recording, let (stream, displayID) = displayStream,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
              let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
        try? await stream.updateContentFilter(Self.displayVideoFilter(display: display, content: content))
    }

    /// Everything on the display except Lakeshot, whose effect overlays (ripples, keystrokes) are kept.
    /// Excluding the application also hides its panels opened later, such as the menu used to stop.
    private static func displayVideoFilter(display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.bundleIdentifier == ownBundleID }
        guard let ownBundleID,
              let ownApplication = content.applications.first(where: { $0.bundleIdentifier == ownBundleID }) else {
            return SCContentFilter(
                display: display, excludingWindows: ownWindows.filter { $0.title != kRecordedEffectOverlayTitle }
            )
        }
        return SCContentFilter(
            display: display,
            excludingApplications: [ownApplication],
            exceptingWindows: ownWindows.filter { $0.title == kRecordedEffectOverlayTitle }
        )
    }

    private func makeVideoStream(filter: SCContentFilter, configuration: SCStreamConfiguration) -> SCStream {
        let monitor = StreamStopMonitor { [weak self] id in
            Task { await self?.videoStreamStopped(id) }
        }
        let stream = SCStream(filter: filter, configuration: configuration, delegate: monitor)
        // SCStream does not retain its delegate.
        strongStreamOutputs.append(monitor)
        liveVideoStreams.insert(ObjectIdentifier(stream))
        return stream
    }

    private func videoStreamStopped(_ id: ObjectIdentifier) {
        // Closing one of several windows keeps the others recording.
        guard liveVideoStreams.remove(id) != nil, liveVideoStreams.isEmpty, phase == .recording else { return }
        interruptionHandler?()
    }

    public var isRecording: Bool {
        phase == .recording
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
        target: RecordingTarget,
        configuration: RecordingConfiguration,
        outputDirectoryURL: URL
    ) async throws {
        guard phase.beginStart() else {
            throw LakeshotError.encodingFailed(reason: "Recorder is busy.")
        }
        defer { if phase == .starting { phase = .idle } }
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }

        try FileManager.default.createDirectory(at: outputDirectoryURL, withIntermediateDirectories: true)

        // Snapshot which display the pointer is on and every display's backing scale, so recordings
        // target the display the user is actually working on instead of always the first one.
        let displayContext = await MainActor.run { () -> RecordingDisplayContext in
            var scales: [CGDirectDisplayID: CGFloat] = [:]
            var pointerDisplayID: CGDirectDisplayID?
            let pointer = NSEvent.mouseLocation
            for screen in NSScreen.screens {
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    continue
                }
                let id = CGDirectDisplayID(number.uint32Value)
                scales[id] = screen.backingScaleFactor
                if pointerDisplayID == nil, NSMouseInRect(pointer, screen.frame, false) {
                    pointerDisplayID = id
                }
            }
            return RecordingDisplayContext(
                pointerDisplayID: pointerDisplayID,
                scales: scales,
                fallbackScale: NSScreen.main?.backingScaleFactor ?? 2.0
            )
        }

        let content = try await withDeadline(.seconds(6)) {
            try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        }
        guard !content.displays.isEmpty else {
            throw LakeshotError.noDisplayAvailable
        }

        func resolveDisplay(preferredID: CGDirectDisplayID?) throws -> (SCDisplay, CGFloat) {
            let match = preferredID.flatMap { id in content.displays.first(where: { $0.displayID == id }) }
            guard let display = match ?? content.displays.first else {
                throw LakeshotError.noDisplayAvailable
            }
            return (display, displayContext.scales[display.displayID] ?? displayContext.fallbackScale)
        }

        func resolveDisplay(containing window: SCWindow) throws -> (SCDisplay, CGFloat) {
            // The display showing most of the window, also when its center is off-screen.
            func visibleArea(_ display: SCDisplay) -> CGFloat {
                let overlap = display.frame.intersection(window.frame)
                return overlap.isNull ? 0 : overlap.width * overlap.height
            }
            let hostID = content.displays.max { visibleArea($0) < visibleArea($1) }
                .flatMap { visibleArea($0) > 0 ? $0.displayID : nil }
            return try resolveDisplay(preferredID: hostID ?? displayContext.pointerDisplayID)
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let timestamp = formatter.string(from: Date()) + " " + UUID().uuidString.prefix(8)
        let writerQueue = DispatchQueue(label: "com.mainlake.lakeshot.hardware.writer", qos: .userInteractive)

        let recordSystemAudio = configuration.systemAudioFilter != .muted
        // Desktop Macs may have no microphone at all: record without voice instead of failing.
        let recordMic = configuration.captureMicrophone
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            && AVCaptureDevice.default(for: .audio) != nil

        let fileExt = configuration.containerFormat.fileExtension
        activeAudioMixMode = configuration.audioMixMode

        do {
            switch target {
            case .fullDisplay:
                let (scDisplay, scaleFactor) = try resolveDisplay(preferredID: displayContext.pointerDisplayID)
                let outputURL = outputDirectoryURL
                    .appendingPathComponent("Lakeshot Recording \(timestamp)")
                    .appendingPathExtension(fileExt)
                try await startSingleStreamSession(
                    scDisplay: scDisplay,
                    cropRect: nil,
                    singleWindow: nil,
                    content: content,
                    scaleFactor: scaleFactor,
                    configuration: configuration,
                    recordSystemAudio: recordSystemAudio,
                    recordMic: recordMic,
                    outputURL: outputURL,
                    writerQueue: writerQueue
                )

            case .area(let cropRect, let areaDisplayID):
                let (scDisplay, scaleFactor) = try resolveDisplay(
                    preferredID: areaDisplayID ?? displayContext.pointerDisplayID
                )
                let outputURL = outputDirectoryURL
                    .appendingPathComponent("Lakeshot Area Recording \(timestamp)")
                    .appendingPathExtension(fileExt)
                try await startSingleStreamSession(
                    scDisplay: scDisplay,
                    cropRect: cropRect,
                    singleWindow: nil,
                    content: content,
                    scaleFactor: scaleFactor,
                    configuration: configuration,
                    recordSystemAudio: recordSystemAudio,
                    recordMic: recordMic,
                    outputURL: outputURL,
                    writerQueue: writerQueue
                )

            case .singleWindow(let windowID):
                guard let targetWindow = content.windows.first(where: { $0.windowID == windowID }) else {
                    throw LakeshotError.windowNotFound
                }
                let (scDisplay, scaleFactor) = try resolveDisplay(containing: targetWindow)
                let appLabel = sanitizeFilename(targetWindow.owningApplication?.applicationName ?? "Window")
                let outputURL = outputDirectoryURL
                    .appendingPathComponent("Lakeshot \(appLabel) \(timestamp)")
                    .appendingPathExtension(fileExt)
                try await startSingleStreamSession(
                    scDisplay: scDisplay,
                    cropRect: nil,
                    singleWindow: targetWindow,
                    content: content,
                    scaleFactor: scaleFactor,
                    configuration: configuration,
                    recordSystemAudio: recordSystemAudio,
                    recordMic: recordMic,
                    outputURL: outputURL,
                    writerQueue: writerQueue
                )

            case .multipleWindows(let windowIDs, let layout, let outputMode):
                let orderedWindows: [SCWindow] = windowIDs.compactMap { id in
                    content.windows.first(where: { $0.windowID == id })
                }
                guard let firstWindow = orderedWindows.first else {
                    throw LakeshotError.windowNotFound
                }
                let (scDisplay, scaleFactor) = try resolveDisplay(containing: firstWindow)
                if orderedWindows.count == 1, let onlyWin = orderedWindows.first {
                    let outputURL = outputDirectoryURL
                        .appendingPathComponent("Lakeshot Window \(timestamp)")
                        .appendingPathExtension(fileExt)
                    try await startSingleStreamSession(
                        scDisplay: scDisplay,
                        cropRect: nil,
                        singleWindow: onlyWin,
                        content: content,
                        scaleFactor: scaleFactor,
                        configuration: configuration,
                        recordSystemAudio: recordSystemAudio,
                        recordMic: recordMic,
                        outputURL: outputURL,
                        writerQueue: writerQueue
                    )
                } else {
                    try await startMultiWindowSession(
                        windows: orderedWindows,
                        layout: layout,
                        outputMode: outputMode,
                        scDisplay: scDisplay,
                        content: content,
                        windowScale: { try resolveDisplay(containing: $0).1 },
                        configuration: configuration,
                        recordSystemAudio: recordSystemAudio,
                        recordMic: recordMic,
                        baseOutputDirectory: outputDirectoryURL,
                        timestamp: timestamp,
                        writerQueue: writerQueue
                    )
                }
            }
            phase = .recording
            // The display may have disappeared between starting the streams and this point.
            if liveVideoStreams.isEmpty { interruptionHandler?() }
        } catch {
            // A failed start must not leave the microphone live or half-built outputs retained.
            await abandonFailedStart()
            throw error
        }
    }

    /// Releases everything a start attempt created before it failed.
    private func abandonFailedStart() async {
        if let mic = micCaptureSession {
            mic.stopRunning()
            micCaptureSession = nil
        }
        for stream in activeStreams {
            try? await withDeadline(.seconds(5)) { try await stream.stopCapture() }
        }
        for output in outputs {
            await output.writer.cancelWriting()
            try? FileManager.default.removeItem(at: output.url)
        }
        clearResources()
    }

    private func clearResources() {
        activeStreams.removeAll()
        outputs.removeAll()
        strongStreamOutputs.removeAll()
        liveVideoStreams.removeAll()
        displayStream = nil
        micCaptureSession = nil
    }

    public func stopRecording() async throws -> [URL] {
        guard phase.beginStop() else {
            throw LakeshotError.encodingFailed(reason: "No active recording session.")
        }
        defer {
            clearResources()
            phase = .idle
        }

        let stopTime = CMClockGetTime(CMClockGetHostTimeClock())
        micCaptureSession?.stopRunning()
        for stream in activeStreams {
            try? await withDeadline(.seconds(5)) { try await stream.stopCapture() }
        }

        // Finish every writer even if one fails, so a single empty window never corrupts the other files.
        var finishedURLs: [URL] = []
        var firstError: Error?
        for (writer, url) in outputs {
            do {
                try await writer.finishWriting(at: stopTime)
                finishedURLs.append(url)
            } catch {
                if firstError == nil { firstError = error }
                try? FileManager.default.removeItem(at: url)
            }
        }

        if finishedURLs.isEmpty, let firstError {
            throw firstError
        }

        // Smart Mix: fold the separate system + microphone tracks into one ready-to-play track.
        if activeAudioMixMode == .smartMixSingleTrack {
            for url in finishedURLs {
                try? await AudioTrackMixdown.mixToSingleTrack(fileAt: url)
            }
        }

        return finishedURLs
    }

    // MARK: - Single Stream Session (Fullscreen, Area, or Single Window)

    private func startSingleStreamSession(
        scDisplay: SCDisplay,
        cropRect: CGRect?,
        singleWindow: SCWindow?,
        content: SCShareableContent,
        scaleFactor: CGFloat,
        configuration: RecordingConfiguration,
        recordSystemAudio: Bool,
        recordMic: Bool,
        outputURL: URL,
        writerQueue: DispatchQueue
    ) async throws {
        let ownBundleID = Bundle.main.bundleIdentifier
        let filter: SCContentFilter
        let sourcePointSize: CGSize

        if let singleWindow {
            filter = SCContentFilter(desktopIndependentWindow: singleWindow)
            sourcePointSize = singleWindow.frame.size
        } else {
            filter = Self.displayVideoFilter(display: scDisplay, content: content)
            if let cropRect, cropRect.width >= 32, cropRect.height >= 32 {
                sourcePointSize = cropRect.size
            } else {
                sourcePointSize = CGSize(width: scDisplay.width, height: scDisplay.height)
            }
        }

        let resolved = configuration.resolveOutputDimensions(
            sourcePointSize: sourcePointSize,
            scaleFactor: scaleFactor
        )
        let pixelWidth = resolved.width
        let pixelHeight = resolved.height

        let clampedFPS = max(15, min(120, configuration.framesPerSecond))
        let streamConfig = SCStreamConfiguration()
        streamConfig.width = pixelWidth
        streamConfig.height = pixelHeight
        if let cropRect, singleWindow == nil, cropRect.width >= 32, cropRect.height >= 32 {
            streamConfig.sourceRect = cropRect
        }
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(clampedFPS))
        streamConfig.queueDepth = 5
        streamConfig.showsCursor = configuration.includeCursor
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
        streamConfig.capturesAudio = configuration.systemAudioFilter == .entireSystem && singleWindow == nil
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.sampleRate = 48_000
        streamConfig.channelCount = 2

        let writer = try RealTimeAssetSampleWriter(
            outputURL: outputURL,
            containerFormat: configuration.containerFormat,
            width: pixelWidth,
            height: pixelHeight,
            codec: configuration.codec,
            fps: clampedFPS,
            targetBitrate: configuration.targetBitrate(width: pixelWidth, height: pixelHeight),
            enableSystemAudio: recordSystemAudio,
            enableMicrophoneAudio: recordMic,
            queue: writerQueue
        )

        var launchedStreams: [SCStream] = []
        outputs.append((writer, outputURL))

        let videoStream = makeVideoStream(filter: filter, configuration: streamConfig)
        if singleWindow == nil { displayStream = (videoStream, scDisplay.displayID) }
        try videoStream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writerQueue)
        if streamConfig.capturesAudio {
            try videoStream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writerQueue)
        }
        launchedStreams.append(videoStream)

        // Keep application inclusion constraints off the video stream.
        if recordSystemAudio && !streamConfig.capturesAudio {
            let audioFilter = try makeDisplayFilterWithAudioPolicy(
                scDisplay: scDisplay,
                content: content,
                audioFilter: configuration.systemAudioFilter,
                ownBundleID: ownBundleID
            )
            let audioStream = try makeAudioOnlyStream(filter: audioFilter, output: writer, queue: writerQueue)
            launchedStreams.append(audioStream)
        }

        if recordMic {
            let micMux = MicrophoneFanoutDelegate(targets: [writer])
            let micSession = try configureMicrophoneSession(
                preferredDeviceID: configuration.selectedMicrophoneID,
                delegate: micMux,
                queue: writerQueue
            )
            micSession.startRunning()
            self.micCaptureSession = micSession
            self.strongStreamOutputs.append(micMux)
        }

        self.strongStreamOutputs.append(writer)
        for stream in launchedStreams {
            try await withDeadline(.seconds(10)) { try await stream.startCapture() }
            activeStreams.append(stream)
        }
    }

    // MARK: - Simultaneous Multi-Window Studio & Separate ISO Session

    private func startMultiWindowSession(
        windows: [SCWindow],
        layout: MultiWindowLayoutStyle,
        outputMode: MultiWindowRecordingOutputMode,
        scDisplay: SCDisplay,
        content: SCShareableContent,
        windowScale: (SCWindow) throws -> CGFloat,
        configuration: RecordingConfiguration,
        recordSystemAudio: Bool,
        recordMic: Bool,
        baseOutputDirectory: URL,
        timestamp: String,
        writerQueue: DispatchQueue
    ) async throws {
        let ownBundleID = Bundle.main.bundleIdentifier
        let produceComposed = (outputMode == .composedSingleVideo || outputMode == .bothComposedAndSeparate)
        let produceSeparateISO = (outputMode == .separateISOVideos || outputMode == .bothComposedAndSeparate)

        // Group files inside a clean session folder when producing multiple files
        let sessionDirectory: URL
        if produceSeparateISO {
            sessionDirectory = baseOutputDirectory.appendingPathComponent("Lakeshot Session \(timestamp)", isDirectory: true)
            try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        } else {
            sessionDirectory = baseOutputDirectory
        }

        var audioReceivers: [AudioSampleReceiver] = []

        let fileExt = configuration.containerFormat.fileExtension
        let clampedFPS = max(15, min(120, configuration.framesPerSecond))

        // 1. Optional Composed Studio Side-by-Side / Stacked Hardware Writer
        var studioCompositor: MultiWindowStudioCompositor?
        if produceComposed {
            let composedName = produceSeparateISO
                ? "00 - Composed Studio Layout"
                : "Lakeshot Studio Recording \(timestamp)"
            let composedURL = sessionDirectory.appendingPathComponent(composedName).appendingPathExtension(fileExt)

            let studioDims = configuration.resolveStudioCanvasDimensions(layout: layout)
            let canvasW = studioDims.width
            let canvasH = studioDims.height

            let compositor = try MultiWindowStudioCompositor(
                outputURL: composedURL,
                containerFormat: configuration.containerFormat,
                windowCount: windows.count,
                layout: layout,
                canvasWidth: canvasW,
                canvasHeight: canvasH,
                codec: configuration.codec,
                fps: clampedFPS,
                targetBitrate: configuration.targetBitrate(width: canvasW, height: canvasH),
                enableSystemAudio: recordSystemAudio,
                enableMicrophoneAudio: recordMic,
                queue: writerQueue
            )
            studioCompositor = compositor
            outputs.append((compositor, composedURL))
            audioReceivers.append(compositor)
            strongStreamOutputs.append(compositor)
        }

        // 2. Per-Window SCStream + Optional Separate ISO Writers (for Video Editors)
        var launchedStreams: [SCStream] = []

        for (index, win) in windows.enumerated() {
            // Each window keeps the sharpness of the display it is on.
            let resolvedWin = configuration.resolveOutputDimensions(
                sourcePointSize: win.frame.size,
                scaleFactor: try windowScale(win)
            )
            let winW = resolvedWin.width
            let winH = resolvedWin.height

            var isoWriter: RealTimeAssetSampleWriter?
            if produceSeparateISO {
                let appName = sanitizeFilename(win.owningApplication?.applicationName ?? "Window")
                let isoURL = sessionDirectory
                    .appendingPathComponent(String(format: "%02d - Window %d (%@)", index + 1, index + 1, appName))
                    .appendingPathExtension(fileExt)

                let writer = try RealTimeAssetSampleWriter(
                    outputURL: isoURL,
                    containerFormat: configuration.containerFormat,
                    width: winW,
                    height: winH,
                    codec: configuration.codec,
                    fps: clampedFPS,
                    targetBitrate: configuration.targetBitrate(width: winW, height: winH),
                    enableSystemAudio: recordSystemAudio,
                    enableMicrophoneAudio: recordMic,
                    queue: writerQueue
                )
                isoWriter = writer
                outputs.append((writer, isoURL))
                audioReceivers.append(writer)
                strongStreamOutputs.append(writer)
            }

            let forwarder = MultiWindowFrameRouter(
                windowIndex: index,
                isoWriter: isoWriter,
                studioCompositor: studioCompositor
            )
            strongStreamOutputs.append(forwarder)

            let winFilter = SCContentFilter(desktopIndependentWindow: win)
            let winConfig = SCStreamConfiguration()
            winConfig.width = winW
            winConfig.height = winH
            winConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(clampedFPS))
            winConfig.queueDepth = 5
            winConfig.showsCursor = configuration.includeCursor
            winConfig.pixelFormat = kCVPixelFormatType_32BGRA
            winConfig.capturesAudio = false

            let winStream = makeVideoStream(filter: winFilter, configuration: winConfig)
            try winStream.addStreamOutput(forwarder, type: .screen, sampleHandlerQueue: writerQueue)
            launchedStreams.append(winStream)
        }

        // 3. Dedicated System / Per-App Audio Stream fanned out to all active writers
        if recordSystemAudio, !audioReceivers.isEmpty {
            let audioFilter = try makeDisplayFilterWithAudioPolicy(
                scDisplay: scDisplay,
                content: content,
                audioFilter: configuration.systemAudioFilter,
                ownBundleID: ownBundleID
            )
            let audioFanout = SystemAudioFanoutOutput(receivers: audioReceivers)
            strongStreamOutputs.append(audioFanout)
            let audioStream = try makeAudioOnlyStream(filter: audioFilter, output: audioFanout, queue: writerQueue)
            launchedStreams.append(audioStream)
        }

        // 4. Microphone fanned out to all active writers
        if recordMic, !audioReceivers.isEmpty {
            let micMux = MicrophoneFanoutDelegate(targets: audioReceivers)
            let micSession = try configureMicrophoneSession(
                preferredDeviceID: configuration.selectedMicrophoneID,
                delegate: micMux,
                queue: writerQueue
            )
            micSession.startRunning()
            self.micCaptureSession = micSession
            self.strongStreamOutputs.append(micMux)
        }

        for stream in launchedStreams {
            try await withDeadline(.seconds(10)) { try await stream.startCapture() }
            activeStreams.append(stream)
        }
    }

    // MARK: - Filter & Audio Stream Builders

    private func makeDisplayFilterWithAudioPolicy(
        scDisplay: SCDisplay,
        content: SCShareableContent,
        audioFilter: SystemAudioFilter,
        ownBundleID: String?
    ) throws -> SCContentFilter {
        switch audioFilter {
        case .specificApplication(let targetBundleID, _):
            let apps = try Self.audioApplications(content.applications, target: targetBundleID, id: \.bundleIdentifier)
            // Exceptions invert membership, including windows belonging to other apps.
            return SCContentFilter(display: scDisplay, including: apps, exceptingWindows: [])
        case .entireSystem, .muted:
            let panels = content.windows.filter {
                $0.owningApplication?.bundleIdentifier == ownBundleID && $0.title != kRecordedEffectOverlayTitle
            }
            return SCContentFilter(display: scDisplay, excludingWindows: panels)
        }
    }

    static func audioApplications<App>(_ apps: [App], target: String, id: KeyPath<App, String>) throws -> [App] {
        let matches = apps.filter { $0[keyPath: id] == target }
        guard !target.isEmpty, !matches.isEmpty else {
            throw LakeshotError.encodingFailed(reason: "Selected audio application is unavailable.")
        }
        return matches
    }

    private func makeAudioOnlyStream(
        filter: SCContentFilter,
        output: SCStreamOutput,
        queue: DispatchQueue
    ) throws -> SCStream {
        let config = SCStreamConfiguration()
        config.width = 64
        config.height = 64
        config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue)
        return stream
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

    private func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        return raw.components(separatedBy: invalid).joined(separator: "-")
    }
}

/// Display facts captured on the main actor right before a recording starts.
private struct RecordingDisplayContext: Sendable {
    let pointerDisplayID: CGDirectDisplayID?
    let scales: [CGDirectDisplayID: CGFloat]
    let fallbackScale: CGFloat
}

// MARK: - Internal Protocols & Zero-Lock Writers (Strictly Serialized on writerQueue)

/// Confined to the writer queue. Each source advances independently on the host clock.
final class RecordingTimeline {
    enum Track { case video, system, microphone }
    private(set) var start: CMTime?
    private(set) var last: [Track: CMTime] = [:]
    private(set) var failed = false

    func accepts(_ pts: CMTime, on track: Track) -> Bool {
        guard !failed, pts.isNumeric else { return false }
        if let start, pts < start { return false }
        if track != .video && last[.video] == nil { return false }
        if let previous = last[track], pts <= previous { return false }
        return true
    }

    func begin(at pts: CMTime) {
        start = pts
    }

    /// One frame after the last one. Without an explicit end, AVAssetWriter gives the last frame the length
    /// of the gap before it, which doubles the video when the screen stayed still.
    func videoEnd(fps: Int) -> CMTime? {
        last[.video].map { $0 + CMTime(value: 1, timescale: CMTimeScale(max(1, fps))) }
    }

    func record(_ success: Bool, at pts: CMTime, on track: Track) {
        if success { last[track] = pts } else { failed = true }
    }

    func appendAudio(_ sample: CMSampleBuffer, to input: AVAssetWriterInput?, on track: Track) {
        guard let input, CMSampleBufferDataIsReady(sample), CMSampleBufferGetNumSamples(sample) > 0,
              accepts(sample.presentationTimeStamp, on: track), input.isReadyForMoreMediaData else { return }
        record(input.append(sample), at: sample.presentationTimeStamp, on: track)
    }
}

protocol FinishableAssetWriter: Sendable {
    func cancelWriting() async
    /// Closes the file. `stopTime` (host clock) extends the last frame until the moment the user stopped:
    /// ScreenCaptureKit sends nothing while the screen is still, so the video would otherwise end early.
    func finishWriting(at stopTime: CMTime?) async throws
}

extension FinishableAssetWriter {
    func finishWriting() async throws { try await finishWriting(at: nil) }
}

/// Reports when macOS ends a stream on its own.
private final class StreamStopMonitor: NSObject, SCStreamDelegate, @unchecked Sendable {
    private let onStop: @Sendable (ObjectIdentifier) -> Void

    init(onStop: @escaping @Sendable (ObjectIdentifier) -> Void) {
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStop(ObjectIdentifier(stream))
    }
}

protocol AudioSampleReceiver: AnyObject {
    func appendSystemAudio(_ sampleBuffer: CMSampleBuffer)
    func appendMicrophoneAudio(_ sampleBuffer: CMSampleBuffer)
}

final class SystemAudioFanoutOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let receivers: [AudioSampleReceiver]

    init(receivers: [AudioSampleReceiver]) {
        self.receivers = receivers
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        for receiver in receivers {
            receiver.appendSystemAudio(sampleBuffer)
        }
    }
}

final class MicrophoneFanoutDelegate: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let targets: [AudioSampleReceiver]

    init(targets: [AudioSampleReceiver]) {
        self.targets = targets
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        for target in targets {
            target.appendMicrophoneAudio(sampleBuffer)
        }
    }
}

final class MultiWindowFrameRouter: NSObject, SCStreamOutput, @unchecked Sendable {
    private let windowIndex: Int
    private weak var isoWriter: RealTimeAssetSampleWriter?
    private weak var studioCompositor: MultiWindowStudioCompositor?

    init(
        windowIndex: Int,
        isoWriter: RealTimeAssetSampleWriter?,
        studioCompositor: MultiWindowStudioCompositor?
    ) {
        self.windowIndex = windowIndex
        self.isoWriter = isoWriter
        self.studioCompositor = studioCompositor
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        isoWriter?.appendScreenSample(sampleBuffer)
        studioCompositor?.receiveWindowFrame(sampleBuffer, windowIndex: windowIndex)
    }
}

/// Real-time GPU Metal compositor rendering 2+ windows into a clean Side-by-Side or Top-and-Bottom Studio video.
final class MultiWindowStudioCompositor: NSObject, FinishableAssetWriter, AudioSampleReceiver, @unchecked Sendable {
    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
    private let systemAudioInput: AVAssetWriterInput?
    private let micAudioInput: AVAssetWriterInput?
    private let ciContext: CIContext
    private let backdropImage: CIImage
    private let windowCount: Int
    private let layout: MultiWindowLayoutStyle
    private let canvasWidth: Int
    private let canvasHeight: Int
    private let minFrameIntervalSeconds: Double
    private let queue: DispatchQueue
    private let fps: Int

    private var latestFrames: [Int: CIImage] = [:]
    private let timeline = RecordingTimeline()
    private var isFinishing = false
    private var lastComposedTimeSeconds: Double = -1

    init(
        outputURL: URL,
        containerFormat: VideoContainerFormat = .mov,
        windowCount: Int,
        layout: MultiWindowLayoutStyle,
        canvasWidth: Int,
        canvasHeight: Int,
        codec: HardwareVideoCodec,
        fps: Int,
        targetBitrate: Int? = nil,
        enableSystemAudio: Bool,
        enableMicrophoneAudio: Bool,
        queue: DispatchQueue
    ) throws {
        self.windowCount = max(1, windowCount)
        self.layout = layout
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.minFrameIntervalSeconds = 1.0 / Double(max(15, fps)) * 0.85
        self.queue = queue
        self.fps = fps
        let avFileType: AVFileType = (containerFormat == .mp4) ? .mp4 : .mov
        self.assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: avFileType)

        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        } else {
            self.ciContext = CIContext(options: [.cacheIntermediates: false])
        }

        let bounds = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
        self.backdropImage = CIImage(color: CIColor(red: 0.08, green: 0.10, blue: 0.15, alpha: 1.0)).cropped(to: bounds)

        let avCodec: AVVideoCodecType = (codec == .hevc) ? .hevc : .h264
        let bitrate = targetBitrate ?? max(4_000_000, Int(Double(canvasWidth * canvasHeight) * 1.8))

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: avCodec,
            AVVideoWidthKey: canvasWidth,
            AVVideoHeightKey: canvasHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard assetWriter.canAdd(vInput) else {
            throw LakeshotError.encodingFailed(reason: "Cannot attach recording input.")
        }
        assetWriter.add(vInput)
        self.videoInput = vInput

        let sourceBufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: canvasWidth,
            kCVPixelBufferHeightKey as String: canvasHeight,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        self.pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: sourceBufferAttrs
        )

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ]

        if enableSystemAudio {
            let sysIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            sysIn.expectsMediaDataInRealTime = true
            sysIn.marksOutputTrackAsEnabled = true
            guard assetWriter.canAdd(sysIn) else {
                throw LakeshotError.encodingFailed(reason: "Cannot attach recording input.")
            }
            assetWriter.add(sysIn)
            self.systemAudioInput = sysIn
        } else {
            self.systemAudioInput = nil
        }

        if enableMicrophoneAudio {
            let micIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            micIn.expectsMediaDataInRealTime = true
            micIn.marksOutputTrackAsEnabled = true
            guard assetWriter.canAdd(micIn) else {
                throw LakeshotError.encodingFailed(reason: "Cannot attach recording input.")
            }
            assetWriter.add(micIn)
            self.micAudioInput = micIn
        } else {
            self.micAudioInput = nil
        }

        super.init()

        guard assetWriter.startWriting() else {
            throw LakeshotError.encodingFailed(
                reason: assetWriter.error?.localizedDescription ?? "Failed to initialize multi-window studio writer."
            )
        }
    }

    func receiveWindowFrame(_ sampleBuffer: CMSampleBuffer, windowIndex: Int) {
        autoreleasepool {
            guard !isFinishing,
                  CMSampleBufferDataIsReady(sampleBuffer),
                  RealTimeAssetSampleWriter.isCompleteScreenFrame(sampleBuffer),
                  let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

            latestFrames[windowIndex] = CIImage(cvPixelBuffer: imageBuffer)

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let ptsSeconds = CMTimeGetSeconds(pts)
            guard ptsSeconds.isFinite else { return }

            // Throttle composition to target frame rate when multiple streams deliver simultaneously
            if lastComposedTimeSeconds >= 0 && (ptsSeconds - lastComposedTimeSeconds) < minFrameIntervalSeconds {
                return
            }

            guard timeline.accepts(pts, on: .video), assetWriter.status == .writing else { return }
            if timeline.start == nil {
                assetWriter.startSession(atSourceTime: pts)
                timeline.begin(at: pts)
            }

            if composeFrame(at: pts) {
                lastComposedTimeSeconds = ptsSeconds
            }
        }
    }

    @discardableResult
    private func composeFrame(at time: CMTime) -> Bool {
        guard assetWriter.status == .writing, videoInput.isReadyForMoreMediaData,
              let pool = pixelBufferAdaptor.pixelBufferPool else { return false }

        var outBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outBuffer) == kCVReturnSuccess,
              let pixelBuffer = outBuffer else { return false }

        ciContext.render(composeCurrentLayout(), to: pixelBuffer)
        let appended = pixelBufferAdaptor.append(pixelBuffer, withPresentationTime: time)
        timeline.record(appended, at: time, on: .video)
        return appended
    }

    func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        guard !isFinishing else { return }
        timeline.appendAudio(sampleBuffer, to: systemAudioInput, on: .system)
    }

    func appendMicrophoneAudio(_ sampleBuffer: CMSampleBuffer) {
        guard !isFinishing else { return }
        timeline.appendAudio(sampleBuffer, to: micAudioInput, on: .microphone)
    }

    func cancelWriting() async {
        queue.sync {
            isFinishing = true
            if assetWriter.status == .writing { assetWriter.cancelWriting() }
        }
    }

    func finishWriting(at stopTime: CMTime?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.isFinishing = true
                if let stopTime, self.timeline.accepts(stopTime, on: .video), self.timeline.last[.video] != nil {
                    self.composeFrame(at: stopTime)
                }
                self.latestFrames.removeAll()
                self.ciContext.clearCaches()

                guard !self.timeline.failed, self.timeline.last[.video] != nil,
                      self.assetWriter.status == .writing else {
                    let reason = self.timeline.failed ? "Recording sample append failed." : "No video frames written."
                    let error = self.assetWriter.error ?? LakeshotError.encodingFailed(reason: reason)
                    if self.assetWriter.status == .writing { self.assetWriter.cancelWriting() }
                    continuation.resume(throwing: error)
                    return
                }

                // Close every attached input, even if a silent source never delivered a sample.
                self.videoInput.markAsFinished()
                self.systemAudioInput?.markAsFinished()
                self.micAudioInput?.markAsFinished()
                if stopTime != nil, let end = self.timeline.videoEnd(fps: self.fps) {
                    self.assetWriter.endSession(atSourceTime: end)
                }

                self.assetWriter.finishWriting {
                    if self.assetWriter.status != .completed {
                        continuation.resume(throwing: self.assetWriter.error
                            ?? LakeshotError.encodingFailed(reason: "Recording did not finish."))
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            }
        }
    }

    private func composeCurrentLayout() -> CIImage {
        var canvas = backdropImage
        let margin: CGFloat = 44
        let gap: CGFloat = 28
        let count = CGFloat(windowCount)

        if layout == .topAndBottom {
            let availW = CGFloat(canvasWidth) - margin * 2
            let slotH = (CGFloat(canvasHeight) - margin * 2 - gap * (count - 1)) / count

            for idx in 0..<windowCount {
                guard let frameImg = latestFrames[idx] else { continue }
                // Place window #0 at top, #1 below (CoreImage Y=0 is bottom)
                let reversedIdx = CGFloat(windowCount - 1 - idx)
                let slotOriginY = margin + reversedIdx * (slotH + gap)
                let slotRect = CGRect(x: margin, y: slotOriginY, width: availW, height: slotH)
                canvas = placeImage(frameImg, inside: slotRect).composited(over: canvas)
            }
        } else {
            let availH = CGFloat(canvasHeight) - margin * 2
            let slotW = (CGFloat(canvasWidth) - margin * 2 - gap * (count - 1)) / count

            for idx in 0..<windowCount {
                guard let frameImg = latestFrames[idx] else { continue }
                let slotOriginX = margin + CGFloat(idx) * (slotW + gap)
                let slotRect = CGRect(x: slotOriginX, y: margin, width: slotW, height: availH)
                canvas = placeImage(frameImg, inside: slotRect).composited(over: canvas)
            }
        }

        return canvas
    }

    private func placeImage(_ img: CIImage, inside slot: CGRect) -> CIImage {
        let srcSize = img.extent.size
        guard srcSize.width > 1, srcSize.height > 1 else { return img }
        let scale = min(slot.width / srcSize.width, slot.height / srcSize.height)
        let scaledW = srcSize.width * scale
        let scaledH = srcSize.height * scale
        let offsetX = slot.minX + (slot.width - scaledW) / 2.0
        let offsetY = slot.minY + (slot.height - scaledH) / 2.0

        return img
            .transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))
    }
}

/// Serialized real-time single-stream writer running strictly on `writerQueue` for zero-copy hardware encoding.
final class RealTimeAssetSampleWriter: NSObject, SCStreamOutput, FinishableAssetWriter, AudioSampleReceiver, @unchecked Sendable {
    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput?
    private let micAudioInput: AVAssetWriterInput?
    private let queue: DispatchQueue
    private let fps: Int

    private let timeline = RecordingTimeline()
    private var isFinishing = false
    private var lastScreenSample: CMSampleBuffer?

    init(
        outputURL: URL,
        containerFormat: VideoContainerFormat = .mov,
        width: Int,
        height: Int,
        codec: HardwareVideoCodec,
        fps: Int,
        targetBitrate: Int? = nil,
        enableSystemAudio: Bool,
        enableMicrophoneAudio: Bool,
        queue: DispatchQueue
    ) throws {
        self.queue = queue
        self.fps = fps
        let avFileType: AVFileType = (containerFormat == .mp4) ? .mp4 : .mov
        self.assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: avFileType)

        let avCodec: AVVideoCodecType = (codec == .hevc) ? .hevc : .h264
        let bitrate = targetBitrate ?? max(2_500_000, Int(Double(width * height) * 1.6))

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard assetWriter.canAdd(vInput) else {
            throw LakeshotError.encodingFailed(reason: "Cannot attach recording input.")
        }
        assetWriter.add(vInput)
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
            guard assetWriter.canAdd(sysInput) else {
                throw LakeshotError.encodingFailed(reason: "Cannot attach recording input.")
            }
            assetWriter.add(sysInput)
            self.systemAudioInput = sysInput
        } else {
            self.systemAudioInput = nil
        }

        if enableMicrophoneAudio {
            let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            mInput.expectsMediaDataInRealTime = true
            mInput.marksOutputTrackAsEnabled = true
            guard assetWriter.canAdd(mInput) else {
                throw LakeshotError.encodingFailed(reason: "Cannot attach recording input.")
            }
            assetWriter.add(mInput)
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
        switch type {
        case .screen:
            appendScreenSample(sampleBuffer)
        case .audio:
            appendSystemAudio(sampleBuffer)
        default:
            break
        }
    }

    func appendScreenSample(_ sampleBuffer: CMSampleBuffer) {
        autoreleasepool {
            guard !isFinishing,
                  CMSampleBufferDataIsReady(sampleBuffer),
                  Self.isCompleteScreenFrame(sampleBuffer) else { return }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard timeline.accepts(pts, on: .video), assetWriter.status == .writing else { return }
            if timeline.start == nil {
                assetWriter.startSession(atSourceTime: pts)
                timeline.begin(at: pts)
            }
            if videoInput.isReadyForMoreMediaData {
                timeline.record(videoInput.append(sampleBuffer), at: pts, on: .video)
                lastScreenSample = sampleBuffer
            }
        }
    }

    private func repeatLastFrame(at time: CMTime) {
        guard let last = lastScreenSample, assetWriter.status == .writing,
              timeline.accepts(time, on: .video), videoInput.isReadyForMoreMediaData else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: nil, sampleBuffer: last, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy
        )
        guard let copy else { return }
        timeline.record(videoInput.append(copy), at: time, on: .video)
    }

    func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        guard !isFinishing else { return }
        timeline.appendAudio(sampleBuffer, to: systemAudioInput, on: .system)
    }

    func appendMicrophoneAudio(_ sampleBuffer: CMSampleBuffer) {
        guard !isFinishing else { return }
        timeline.appendAudio(sampleBuffer, to: micAudioInput, on: .microphone)
    }

    func cancelWriting() async {
        queue.sync {
            isFinishing = true
            if assetWriter.status == .writing { assetWriter.cancelWriting() }
        }
    }

    func finishWriting(at stopTime: CMTime?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.isFinishing = true
                if let stopTime { self.repeatLastFrame(at: stopTime) }
                self.lastScreenSample = nil
                guard !self.timeline.failed, self.timeline.last[.video] != nil,
                      self.assetWriter.status == .writing else {
                    let reason = self.timeline.failed ? "Recording sample append failed." : "No video frames written."
                    let error = self.assetWriter.error ?? LakeshotError.encodingFailed(reason: reason)
                    if self.assetWriter.status == .writing { self.assetWriter.cancelWriting() }
                    continuation.resume(throwing: error)
                    return
                }

                // Close every attached input, even if a silent source never delivered a sample.
                self.videoInput.markAsFinished()
                self.systemAudioInput?.markAsFinished()
                self.micAudioInput?.markAsFinished()
                if stopTime != nil, let end = self.timeline.videoEnd(fps: self.fps) {
                    self.assetWriter.endSession(atSourceTime: end)
                }

                self.assetWriter.finishWriting {
                    if self.assetWriter.status != .completed {
                        continuation.resume(throwing: self.assetWriter.error
                            ?? LakeshotError.encodingFailed(reason: "Recording did not finish."))
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            }
        }
    }

    static func isCompleteScreenFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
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
