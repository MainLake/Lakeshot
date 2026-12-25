import AppKit
@testable import AnnotationCanvas
import AVFoundation
@testable import CoreDomain
@testable import LakeshotUI
import MacSystemBridge
@testable import MediaEncoding
import ScreenCaptureKit
import SwiftUI
import Testing

/// Visible frames of real layouts, in AppKit points.
private let visibleFrames: [CGRect] = [
    CGRect(x: 0, y: 70, width: 1024, height: 640), // 13" laptop, "larger text"
    CGRect(x: 0, y: 0, width: 1470, height: 924), // notched MacBook Air, Dock hidden
    CGRect(x: 0, y: 0, width: 6016, height: 3359), // 6K at 1x
    CGRect(x: -1920, y: 300, width: 1920, height: 1055), // monitor on the left
    CGRect(x: 200, y: -1080, width: 1920, height: 1055), // monitor below
    CGRect(x: 1470, y: -400, width: 1080, height: 1895) // vertical monitor on the right
]

@Suite("Screens of any size and arrangement")
struct ScreenPlacementTests {
    @Test("Windows and cards stay inside every display", arguments: visibleFrames)
    func staysInside(visible: CGRect) {
        for size in [CGSize(width: 356, height: 580), CGSize(width: 1180, height: 780), CGSize(width: 9000, height: 9000)] {
            #expect(visible.contains(ScreenPlacement.centeredFrame(preferred: size, in: visible)))
        }
        let card = CGSize(width: 356, height: 270)
        for corner in PreviewCornerPosition.allCases {
            let origin = ScreenPlacement.cornerOrigin(for: corner, panelSize: card, in: visible)
            #expect(visible.contains(CGRect(origin: origin, size: card)))
        }
        // A panel left behind on a display that no longer exists.
        let lost = CGRect(x: 20_000, y: -20_000, width: 356, height: 270)
        #expect(visible.contains(ScreenPlacement.clamped(lost, in: visible)))
    }

    @Test("Fitting keeps proportions and never enlarges")
    func aspectFit() {
        let small = CGSize(width: 100, height: 50)
        #expect(ScreenPlacement.aspectFit(small, in: CGSize(width: 800, height: 600)) == small)
        #expect(ScreenPlacement.aspectFit(CGSize(width: 4000, height: 1000), in: CGSize(width: 800, height: 600))
            == CGSize(width: 800, height: 200))
    }

    @Test("The selection bar is fully visible, below the notch, and each button answers where it is drawn",
          arguments: visibleFrames)
    @MainActor func selectionBar(visible: CGRect) {
        let bounds = CGRect(origin: .zero, size: visible.size)
        for topInset in [CGFloat(0), 32, 38] {
            let layout = SelectionHUDLayout(
                mode: .multiWindow, allowedModes: FreezeFrameSelectionController.allModes,
                selectedCount: 12, bounds: bounds, topInset: topInset
            )
            #expect(bounds.contains(layout.bar))
            #expect(layout.bar.minY > topInset)
            #expect(layout.segments.count == FreezeFrameSelectionController.allModes.count + 2)
            for segment in layout.segments {
                #expect(layout.bar.contains(segment.rect))
                #expect(layout.action(at: CGPoint(x: segment.rect.midX, y: segment.rect.midY)) == segment.action)
            }
            #expect(layout.action(at: CGPoint(x: bounds.midX, y: bounds.maxY - 5)) == nil)
        }
    }

    @Test("The menu never gets taller than the display")
    @MainActor func menuHeight() {
        let coordinator = makeCoordinator(recorder: InterruptibleRecorder())
        func height(_ limit: CGFloat) -> CGFloat {
            NSHostingController(rootView: MenuBarPopoverView(coordinator: coordinator, maxHeight: limit))
                .sizeThatFits(in: CGSize(width: 356, height: 10_000)).height
        }
        let natural = height(.infinity)
        #expect(natural > 450 && natural < 700)
        #expect(height(400) == 400)
        #expect(height(5000) == natural)
    }
}

@Suite("Captures across several displays")
struct MultiDisplayCaptureTests {
    private func snapshot(_ id: UInt32, _ frame: CGRect, scale: CGFloat, _ color: CGColor) -> FrozenDisplaySnapshot {
        FrozenDisplaySnapshot(
            displayID: id,
            image: solid(Int(frame.width * scale), Int(frame.height * scale), color),
            displayFrame: frame, scaleFactor: scale, visibleWindows: []
        )
    }

    @Test("All displays keep their real arrangement at the sharpest scale")
    func composition() throws {
        let rgb = CGColorSpaceCreateDeviceRGB()
        let red = try #require(CGColor(colorSpace: rgb, components: [1, 0, 0, 1]))
        let blue = try #require(CGColor(colorSpace: rgb, components: [0, 0, 1, 1]))
        // Retina laptop, plus a smaller 1x monitor on its left that sits 50 pt higher.
        let artifact = try CaptureScreenUseCase.compose([
            snapshot(1, CGRect(x: 0, y: 0, width: 200, height: 100), scale: 2, red),
            snapshot(2, CGRect(x: -100, y: 50, width: 100, height: 80), scale: 1, blue)
        ])
        #expect(artifact.pixelWidth == 600 && artifact.pixelHeight == 260)
        #expect(artifact.scaleFactor == 2 && artifact.mode == .allDisplays)
        // Rows count from the top of the picture.
        #expect(pixel(artifact.image, 100, 80) == [0, 0, 255, 255])
        #expect(pixel(artifact.image, 400, 160) == [255, 0, 0, 255])
        #expect(pixel(artifact.image, 100, 250) == [0, 0, 0, 0])
        #expect(pixel(artifact.image, 400, 20) == [0, 0, 0, 0])
    }

    @Test("Nothing to compose is an error")
    func noDisplays() {
        #expect(throws: LakeshotError.self) { try CaptureScreenUseCase.compose([]) }
    }

    @Test("An operation that never answers ends with an error; others pass through")
    func deadline() async throws {
        #expect(try await withDeadline(.seconds(5)) { 7 } == 7)
        await #expect(throws: CocoaError.self) {
            try await withDeadline(.seconds(5)) { throw CocoaError(.fileNoSuchFile) }
        }
        let start = ContinuousClock.now
        await #expect(throws: LakeshotError.self) {
            // Ignores cancellation, like a lost ScreenCaptureKit reply.
            try await withDeadline(.milliseconds(100)) {
                await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { reply.resume() }
                }
            }
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}

@Suite("Annotation history")
struct AnnotationHistoryTests {
    private let box = AnnotationItem(tool: .rectangle, startPoint: .zero, endPoint: CGPoint(x: 0.5, y: 0.5))

    @Test("Undo and redo restore the whole document")
    func undoRedo() {
        var history = AnnotationHistory()
        var items: [AnnotationItem] = []
        history.record(items)
        items = [box]
        history.record(items)
        items[0].translate(dx: 0.1, dy: 0.1)
        let moved = items

        items = history.undo(current: items) ?? []
        #expect(items == [box])
        items = history.undo(current: items) ?? [box]
        #expect(items.isEmpty && !history.canUndo)
        items = history.redo(current: items) ?? []
        items = history.redo(current: items) ?? []
        #expect(items == moved && !history.canRedo)

        _ = history.undo(current: items)
        history.record([box])
        #expect(!history.canRedo)
    }

    @Test("Typing in one label is a single step")
    func coalescing() {
        var history = AnnotationHistory()
        for _ in 0..<5 { history.record([box], coalescing: "text-a") }
        history.record([], coalescing: "text-b")
        #expect(history.undo(current: []) != nil)
        #expect(history.undo(current: []) != nil)
        #expect(!history.canUndo)
    }

    @Test("A click without a drag leaves no invisible shape")
    func invisibleDrafts() {
        let point = CGPoint(x: 0.5, y: 0.5)
        for tool in AnnotationTool.toolbarCases where tool != .selectMove {
            let click = AnnotationItem(tool: tool, startPoint: point, endPoint: point)
            let isPointItem = [.text, .emoji, .stepCounter].contains(tool)
            #expect(click.isVisible(inImageOfWidth: 1000, height: 800) == isPointItem)
        }
        #expect(box.isVisible(inImageOfWidth: 1000, height: 800))
    }
}

@Suite("Recording robustness")
struct RecordingRobustnessTests {
    @Test("A still screen is recorded until the moment the user stops",
          .enabled("H.264 MOV writer unavailable") { await TestCapabilities.video(.h264, .mov, 320, 240) })
    func stillScreenDuration() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lakeshot-still-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = DispatchQueue(label: "still-writer")
        let writer = try RealTimeAssetSampleWriter(
            outputURL: url, width: 320, height: 240, codec: .h264, fps: 30,
            enableSystemAudio: false, enableMicrophoneAudio: false, queue: queue
        )
        // ScreenCaptureKit delivers one frame and then nothing while the picture does not change.
        let start = CMTime(value: 100, timescale: 1)
        let frame = try screenFrame(at: start)
        queue.sync { writer.appendScreenSample(frame) }
        try await writer.finishWriting(at: start + CMTime(value: 4, timescale: 1))
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(duration - 4) < 0.1)
    }

    @Test("Still windows in a combined video last until the user stops",
          .enabled("H.264 MOV writer unavailable") { await TestCapabilities.video(.h264, .mov, 320, 240) })
    func stillWindowsDuration() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lakeshot-still-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = DispatchQueue(label: "still-compositor")
        let compositor = try MultiWindowStudioCompositor(
            outputURL: url, windowCount: 2, layout: .sideBySide, canvasWidth: 640, canvasHeight: 360, codec: .h264, fps: 30,
            enableSystemAudio: false, enableMicrophoneAudio: false, queue: queue
        )
        let start = CMTime(value: 100, timescale: 1)
        let frames = try [screenFrame(at: start), screenFrame(at: start + CMTime(value: 1, timescale: 10))]
        queue.sync {
            for (index, frame) in frames.enumerated() { compositor.receiveWindowFrame(frame, windowIndex: index) }
        }
        try await compositor.finishWriting(at: start + CMTime(value: 4, timescale: 1))
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(duration - 4) < 0.1)
    }

    @Test("Losing the recorded display saves the video")
    @MainActor func interruption() async throws {
        let recorder = InterruptibleRecorder()
        let coordinator = makeCoordinator(recorder: recorder)
        coordinator.startFullscreenRecording()
        try await wait { coordinator.isRecordingVideo }
        #expect(coordinator.hasUnfinishedRecording)
        recorder.interrupt()
        try await wait { !coordinator.hasUnfinishedRecording }
        #expect(recorder.stops == 1)
    }

    @Test("Quitting while recording waits for the file to be closed")
    @MainActor func quit() async throws {
        let recorder = InterruptibleRecorder()
        let coordinator = makeCoordinator(recorder: recorder)
        coordinator.startFullscreenRecording()
        // Even when the recording is still starting.
        await coordinator.finishRecordingBeforeTermination()
        #expect(recorder.stops == 1)
        #expect(!coordinator.hasUnfinishedRecording)
    }

    @Test("Elapsed time", arguments: [(-3, "00:00"), (75, "01:15"), (3599, "59:59"), (3675, "1:01:15")])
    func clock(seconds: Int, text: String) {
        #expect(RecordingBadgeFormatter.clock(seconds) == text)
    }
}

// MARK: - Helpers

private func solid(_ width: Int, _ height: Int, _ color: CGColor) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = CGContext(
        data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.draw(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return bytes
}

private func screenFrame(at time: CMTime) throws -> CMSampleBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(
        nil, 320, 240, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer
    )
    let pixels = try #require(buffer)
    let format = try CMVideoFormatDescription(imageBuffer: pixels)
    let sample = try CMSampleBuffer(
        imageBuffer: pixels, formatDescription: format,
        sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
    )
    let attachments = try #require(CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary])
    attachments.first?[SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
    return sample
}

@MainActor private func wait(until condition: () -> Bool) async throws {
    for _ in 0..<150 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    try #require(condition())
}

private final class InterruptibleRecorder: ScreenRecordingEngineProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    private var stopCount = 0
    var stops: Int { lock.withLock { stopCount } }
    var isRecording: Bool { false }

    func interrupt() { lock.withLock { handler }?() }
    func setInterruptionHandler(_ handler: @escaping @Sendable () -> Void) async { lock.withLock { self.handler = handler } }
    func availableMicrophones() async -> [AudioInputDevice] { [] }
    func startRecording(target: RecordingTarget, configuration: RecordingConfiguration, outputDirectoryURL: URL) async throws {
        try await Task.sleep(for: .milliseconds(80))
    }
    func stopRecording() async throws -> [URL] {
        lock.withLock { stopCount += 1 }
        return []
    }
}

private struct NoCaptureEngine: ScreenCaptureEngineProtocol {
    func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot { throw LakeshotError.noDisplayAvailable }
    func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] { [] }
    func captureActiveDisplay() async throws -> CapturedArtifact { throw LakeshotError.noDisplayAvailable }
    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact { throw LakeshotError.windowNotFound }
    func captureMultipleWindows(windowIDs: [UInt32], layout: MultiWindowLayoutStyle, includeShadow: Bool) async throws -> CapturedArtifact {
        throw LakeshotError.windowNotFound
    }
    func listCapturableApplications() async throws -> [CapturableApplication] { [] }
}

private struct DefaultSettings: SettingsRepositoryProtocol {
    func loadSettings() -> LakeshotSettings { LakeshotSettings() }
    func saveSettings(_ settings: LakeshotSettings) {}
}

private struct GrantedPermissions: PermissionServiceProtocol {
    func currentStatus() async -> PermissionStatus {
        PermissionStatus(screenCaptureGranted: true, microphoneGranted: true, accessibilityGranted: true)
    }
    func requestScreenCaptureAccess() async -> Bool { true }
    func requestMicrophoneAccess() async -> Bool { true }
    func requestAccessibilityAccessIfNeeded() -> Bool { true }
}

@MainActor private func makeCoordinator(recorder: InterruptibleRecorder) -> LakeshotCoordinator {
    let engine = NoCaptureEngine()
    let export = MacClipboardAndExportService(pasteboardName: .init("lakeshot.test.\(UUID().uuidString)"))
    return LakeshotCoordinator(
        captureUseCase: CaptureScreenUseCase(captureEngine: engine, exportService: export, settingsRepository: DefaultSettings()),
        captureEngine: engine, recordingEngine: recorder, exportService: export,
        permissionService: GrantedPermissions(), settingsRepository: DefaultSettings(), startSystemIntegration: false
    )
}
