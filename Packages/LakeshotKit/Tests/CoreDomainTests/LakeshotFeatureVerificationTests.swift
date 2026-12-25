@testable import AnnotationCanvas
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
import SwiftUI
import Testing

@Suite("Lakeshot Feature Verification & Regression Tests")
struct LakeshotFeatureVerificationTests {
    @Test("Vision Offline OCR extracts accurate positional blocks AND copies plain text (never image) to clipboard",
          .enabled(if: TestCapabilities.vision, "Vision OCR unavailable"),
          .enabled(if: TestCapabilities.clipboard, "Named pasteboard unavailable"))
    func visionOCRPositionalExtractionAndClipboardIsolation() async throws {
        let uniquePB = NSPasteboard.Name("com.mainlake.lakeshot.test.ocr.\(UUID().uuidString)")
        let service = MacClipboardAndExportService(pasteboardName: uniquePB)
        let pb = NSPasteboard(name: uniquePB)
        defer { pb.releaseGlobally() }

        let testImage = Self.makeImageWithPositionedTexts(
            width: 1200,
            height: 800,
            entries: [
                ("LAKESHOT HEADER", CGPoint(x: 90, y: 660)),
                ("AUDIO INTERNO MAC", CGPoint(x: 340, y: 390)),
                ("BOTTOM FOOTER 2026", CGPoint(x: 620, y: 120))
            ]
        )

        // First put an image on the pasteboard to simulate previous screenshot state
        let dummyArtifact = CapturedArtifact(image: testImage, mode: .area)
        try service.copyImageToClipboard(dummyArtifact)
        #expect(NSImage(pasteboard: pb) != nil)

        // Now run positional OCR & copy plain text
        let blocks = try await service.recognizeTextBlocksOffline(in: testImage)
        try #require(blocks.count >= 3)

        let combined = blocks.map(\.text).joined(separator: "\n")
        #expect(combined.uppercased().contains("LAKESHOT"))
        #expect(combined.uppercased().contains("AUDIO INTERNO"))
        #expect(combined.uppercased().contains("2026"))

        // Verify top-to-bottom spatial ordering in normalized top-left coordinates
        #expect(blocks.first!.normalizedRect.minY < blocks.last!.normalizedRect.minY)

        // Verify pasteboard now holds ONLY plain text and ZERO image data!
        service.copyPlainTextToClipboard(combined)
        let clipboardString = pb.string(forType: .string)
        #expect(clipboardString == combined)
        #expect(pb.types?.contains(.string) == true)
        #expect(NSImage(pasteboard: pb) == nil)
    }

    @Test("OCR cropArea(copyToClipboard: false) never overwrites clipboard with screenshot image",
          .enabled(if: TestCapabilities.clipboard, "Named pasteboard unavailable"))
    func ocrCropDoesNotCopyImageToClipboard() async throws {
        let uniquePB = NSPasteboard.Name("com.mainlake.lakeshot.test.ocrcrop.\(UUID().uuidString)")
        let service = MacClipboardAndExportService(pasteboardName: uniquePB)
        let pb = NSPasteboard(name: uniquePB)
        defer { pb.releaseGlobally() }

        service.copyPlainTextToClipboard("EXISTING TEXT")

        let dummyImage = Self.makeSolidImage(width: 600, height: 400, red: 0.2, green: 0.4, blue: 0.8)
        let snapshot = FrozenDisplaySnapshot(
            displayID: 1,
            image: dummyImage,
            displayFrame: CGRect(x: 0, y: 0, width: 300, height: 200),
            scaleFactor: 2.0,
            visibleWindows: []
        )

        let useCase = CaptureScreenUseCase(
            captureEngine: DummyEngine(image: dummyImage),
            exportService: service,
            settingsRepository: StaticSettingsRepo(LakeshotSettings(copyToClipboardAutomatically: true))
        )

        _ = try useCase.cropArea(
            from: snapshot,
            selectionRectInPoints: CGRect(x: 10, y: 10, width: 100, height: 80),
            copyToClipboard: false
        )

        // Clipboard must still contain plain text and NOT an image!
        #expect(pb.string(forType: .string) == "EXISTING TEXT")
        #expect(pb.types?.contains(.string) == true)
        #expect(NSImage(pasteboard: pb) == nil)
    }

    @Test("Menu Bar recording counter maintains 0.0pt width jitter across all 3,600 seconds (00:00 to 59:59)")
    func menuBarRecordingTimerHasZeroHorizontalJitter() {
        var measuredWidths: Set<Int> = []

        for sec in 0..<3600 {
            let statusLength = RecordingBadgeFormatter.statusItemLength(forElapsedSeconds: sec, isRecording: true)
            #expect(statusLength == RecordingBadgeFormatter.recordingStatusItemLength)

            let attrTitle = RecordingBadgeFormatter.attributedTimerTitle(elapsedSeconds: sec)
            // Measure sub-pixel rounded to 0.01pt
            let hundredthsOfPoint = Int((attrTitle.size().width * 100.0).rounded())
            measuredWidths.insert(hundredthsOfPoint)
        }

        // Every single second from 00:00 (including 01:11, 08:48, 59:59) must render at the EXACT same width!
        #expect(measuredWidths.count == 1)
    }

    @Test("Annotation Studio renders movable text, vectors, GPU blur/pixelate, crop, and Studio Backdrops")
    func annotationRendererAndLayerTranslation() {
        let base = Self.makeSolidImage(width: 1000, height: 700, red: 0.92, green: 0.94, blue: 0.98)
        var textLayer = AnnotationItem(
            tool: .text,
            startPoint: CGPoint(x: 0.25, y: 0.25),
            endPoint: CGPoint(x: 0.25, y: 0.25),
            color: .lakeBlue,
            strokeWidth: 3.5,
            textPayload: "Movable Callout"
        )
        // Reposition text layer across canvas
        textLayer.translate(dx: 0.30, dy: 0.25)
        #expect(abs(textLayer.startPoint.x - 0.55) < 0.0001)
        #expect(abs(textLayer.startPoint.y - 0.50) < 0.0001)

        let items: [AnnotationItem] = [
            AnnotationItem(tool: .arrow, startPoint: CGPoint(x: 0.1, y: 0.1), endPoint: CGPoint(x: 0.4, y: 0.4)),
            AnnotationItem(tool: .rectangle, startPoint: CGPoint(x: 0.2, y: 0.2), endPoint: CGPoint(x: 0.6, y: 0.5)),
            AnnotationItem(tool: .stepCounter, startPoint: CGPoint(x: 0.15, y: 0.75), endPoint: CGPoint(x: 0.15, y: 0.75), stepIndex: 1),
            AnnotationItem(tool: .emoji, startPoint: CGPoint(x: 0.8, y: 0.2), endPoint: CGPoint(x: 0.8, y: 0.2), textPayload: "🚀"),
            AnnotationItem(tool: .blur, startPoint: CGPoint(x: 0.3, y: 0.6), endPoint: CGPoint(x: 0.5, y: 0.8)),
            AnnotationItem(tool: .pixelate, startPoint: CGPoint(x: 0.6, y: 0.6), endPoint: CGPoint(x: 0.85, y: 0.8)),
            textLayer
        ]

        let renderer = AnnotationRenderer()
        let directOut = renderer.render(baseImage: base, items: items, backdrop: .none)
        #expect(directOut.width == 1000)
        #expect(directOut.height == 700)

        let studioBackdropOut = renderer.render(baseImage: base, items: items, backdrop: .oceanGradient)
        #expect(studioBackdropOut.width > 1000)
        #expect(studioBackdropOut.height > 700)
    }

    @Test("ImageIO PNG and JPEG export and drag file")
    func standardExports() throws {
        try verifyExports([.png, .jpeg])
    }

    @Test("ImageIO HEIC export", .enabled(if: TestCapabilities.heic, "HEIC encoder unavailable"))
    func heicExport() throws {
        try verifyExports([.heic])
    }

    private func verifyExports(_ formats: [ImageExportFormat]) throws {
        let service = MacClipboardAndExportService()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("LakeshotExportTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let img = Self.makeSolidImage(width: 640, height: 480, red: 0.15, green: 0.55, blue: 0.95)
        let artifact = CapturedArtifact(image: img, mode: .singleWindow, suggestedFilename: "ExportCheck")

        for format in formats {
            let savedURL = try service.saveArtifact(artifact, format: format, directoryURL: tempDir)
            #expect(FileManager.default.fileExists(atPath: savedURL.path))

            let src = CGImageSourceCreateWithURL(savedURL as CFURL, nil)
            #expect(src != nil)
            let decoded = src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            #expect(decoded?.width == 640)
            #expect(decoded?.height == 480)
        }

        let dragURL = try service.writeTemporaryDragFile(artifact, format: .png)
        defer { try? FileManager.default.removeItem(at: dragURL) }
        #expect(FileManager.default.fileExists(atPath: dragURL.path))
    }

    @Test("Apple Silicon MultiWindowStudioCompositor encodes simultaneous dual-window Side-by-Side HEVC video",
          .enabled("HEVC MOV writer unavailable") { await TestCapabilities.video(.hevc, .mov, 1280, 720) })
    func multiWindowStudioCompositorProducesValidHEVCVideo() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("LakeshotVideoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let outputURL = tempDir.appendingPathComponent("DualWindowStudio.mov")
        let queue = DispatchQueue(label: "com.mainlake.lakeshot.test.compositor")

        let compositor = try MultiWindowStudioCompositor(
            outputURL: outputURL,
            windowCount: 2,
            layout: .sideBySide,
            canvasWidth: 1280,
            canvasHeight: 720,
            codec: .hevc,
            fps: 30,
            enableSystemAudio: false,
            enableMicrophoneAudio: false,
            queue: queue
        )

        // Feed 12 frames from Window #0 and Window #1 at 30fps timestamps
        for frameIdx in 0..<12 {
            let pts = CMTime(value: CMTimeValue(frameIdx), timescale: 30)
            let sample0 = try Self.makeSyntheticScreenSampleBuffer(width: 800, height: 600, pts: pts, red: 40, green: 140, blue: 240)
            let sample1 = try Self.makeSyntheticScreenSampleBuffer(width: 800, height: 600, pts: pts, red: 50, green: 200, blue: 120)

            queue.sync {
                compositor.receiveWindowFrame(sample0, windowIndex: 0)
                compositor.receiveWindowFrame(sample1, windowIndex: 1)
            }
        }

        try await compositor.finishWriting()
        #expect(FileManager.default.fileExists(atPath: outputURL.path))

        let asset = AVURLAsset(url: outputURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        try #require(videoTracks.count == 1)

        let naturalSize = try await videoTracks[0].load(.naturalSize)
        #expect(Int(naturalSize.width) == 1280)
        #expect(Int(naturalSize.height) == 720)
    }

    @Test("All 8 recording resolution presets compute exact aspect-ratio-preserving even pixel dimensions")
    func recordingResolutionPresets() {
        // Simulate a 16:9 Retina 5K screen (2560x1440 points @ 2.0x = 5120x2880 native pixels)
        let sourcePoints = CGSize(width: 2560, height: 1440)
        let scale: CGFloat = 2.0

        var config = RecordingConfiguration()

        config.resolutionPreset = .nativeRetina
        let retina = config.resolveOutputDimensions(sourcePointSize: sourcePoints, scaleFactor: scale)
        #expect(retina.width == 5120 && retina.height == 2880)

        config.resolutionPreset = .uhd4K
        let uhd = config.resolveOutputDimensions(sourcePointSize: sourcePoints, scaleFactor: scale)
        #expect(uhd.width == 3840 && uhd.height == 2160)

        config.resolutionPreset = .qhd1440p
        let qhd = config.resolveOutputDimensions(sourcePointSize: sourcePoints, scaleFactor: scale)
        #expect(qhd.width == 2560 && qhd.height == 1440)

        config.resolutionPreset = .fhd1080p
        let fhd = config.resolveOutputDimensions(sourcePointSize: sourcePoints, scaleFactor: scale)
        #expect(fhd.width == 1920 && fhd.height == 1080)

        config.resolutionPreset = .hd720p
        let hd = config.resolveOutputDimensions(sourcePointSize: sourcePoints, scaleFactor: scale)
        #expect(hd.width == 1280 && hd.height == 720)

        config.resolutionPreset = .compact540p
        let compact = config.resolveOutputDimensions(sourcePointSize: sourcePoints, scaleFactor: scale)
        #expect(compact.width == 960 && compact.height == 540)

        config.resolutionPreset = .logical1x
        let logical = config.resolveOutputDimensions(sourcePointSize: sourcePoints, scaleFactor: scale)
        #expect(logical.width == 2560 && logical.height == 1440)

        config.resolutionPreset = .customDimensions
        config.customMaxWidth = 1601 // odd input must round safely to even VideoToolbox width!
        config.customMaxHeight = 901
        let custom = config.resolveOutputDimensions(sourcePointSize: sourcePoints, scaleFactor: scale)
        #expect(custom.width % 2 == 0 && custom.height % 2 == 0)
        #expect(custom.width <= 1602 && custom.height <= 902)

    }

    @Test("H.264 MP4 output", .enabled("H.264 MP4 writer unavailable") { await TestCapabilities.video(.h264, .mp4, 960, 540) })
    func mp4Container() async throws {
        let config = RecordingConfiguration()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("LakeshotMP4Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mp4URL = tempDir.appendingPathComponent("Compact540p.mp4")
        let queue = DispatchQueue(label: "com.mainlake.lakeshot.test.mp4")
        let writer = try RealTimeAssetSampleWriter(
            outputURL: mp4URL,
            containerFormat: .mp4,
            width: 960,
            height: 540,
            codec: .h264,
            fps: 30,
            targetBitrate: config.targetBitrate(width: 960, height: 540),
            enableSystemAudio: false,
            enableMicrophoneAudio: false,
            queue: queue
        )

        for idx in 0..<8 {
            let pts = CMTime(value: CMTimeValue(idx), timescale: 30)
            let sb = try Self.makeSyntheticScreenSampleBuffer(width: 960, height: 540, pts: pts, red: 30, green: 120, blue: 220)
            queue.sync {
                writer.appendScreenSample(sb)
            }
        }

        try await writer.finishWriting()
        let mp4Asset = AVURLAsset(url: mp4URL)
        let tracks = try await mp4Asset.loadTracks(withMediaType: .video)
        try #require(tracks.count == 1)
        let mp4Size = try await tracks[0].load(.naturalSize)
        #expect(Int(mp4Size.width) == 960 && Int(mp4Size.height) == 540)
    }

    @Test("Coordinator updates settings and refreshes permissions without registering hotkeys")
    @MainActor
    func coordinatorState() async {
        let engine = DummyEngine(image: Self.makeSolidImage(width: 8, height: 8, red: 0, green: 0, blue: 0))
        let service = MacClipboardAndExportService()
        let repo = StaticSettingsRepo(LakeshotSettings())
        let coordinator = LakeshotCoordinator(
            captureUseCase: CaptureScreenUseCase(captureEngine: engine, exportService: service, settingsRepository: repo),
            captureEngine: engine, recordingEngine: DummyRecorder(), exportService: service,
            permissionService: DummyPermissionSvc(), settingsRepository: repo, startSystemIntegration: false
        )
        coordinator.updateSettings { $0.defaultImageFormat = .jpeg }
        await coordinator.refreshSystemContext()
        #expect(coordinator.settings.defaultImageFormat == .jpeg)
        #expect(coordinator.permissionStatus.screenCaptureGranted)
        #expect(coordinator.statusBannerMessage == nil)
    }

    @Test("MenuBarPopoverView dynamically adapts preferredContentSize with zero empty dead space")
    @MainActor
    func menuBarPopoverDynamicIntrinsicSizing() {
        let coordinator = makeCoordinator()
        let hosting = NSHostingController(rootView: MenuBarPopoverView(coordinator: coordinator))
        hosting.sizingOptions = [.preferredContentSize]
        hosting.view.layoutSubtreeIfNeeded()

        let fitting = hosting.view.fittingSize
        #expect(Int(fitting.width) == 356)
        #expect(fitting.height > 440 && fitting.height < 720)
    }

    @MainActor
    private func makeCoordinator() -> LakeshotCoordinator {
        let dummyImg = Self.makeSolidImage(width: 400, height: 300, red: 0.2, green: 0.3, blue: 0.4)
        let engine = DummyEngine(image: dummyImg)
        let exportSvc = MacClipboardAndExportService(
            pasteboardName: NSPasteboard.Name("com.mainlake.lakeshot.test.popover.\(UUID().uuidString)")
        )
        let repo = StaticSettingsRepo(LakeshotSettings())
        let useCase = CaptureScreenUseCase(captureEngine: engine, exportService: exportSvc, settingsRepository: repo)
        return LakeshotCoordinator(
            captureUseCase: useCase,
            captureEngine: engine,
            recordingEngine: DummyRecorder(),
            exportService: exportSvc,
            permissionService: DummyPermissionSvc(),
            settingsRepository: repo,
            startSystemIntegration: false
        )
    }

    @Test("Closing settings and onboarding detaches the view and allows a fresh window")
    @MainActor
    func transientWindowsClose() throws {
        let app = NSApplication.shared
        let coordinator = makeCoordinator()
        for open in [coordinator.openSettingsWindow, coordinator.openOnboardingWindow] {
            open()
            let first = try #require(app.windows.first { $0.delegate === coordinator })
            first.close()
            #expect(first.contentView == nil)
            #expect(first.delegate == nil)
            open()
            let second = try #require(app.windows.first { $0.delegate === coordinator })
            second.close()
            #expect(first !== second)
        }
    }

    @Test("Drag backgrounds omit moving vectors and preserve committed privacy filters")
    func dragLayers() {
        let renderer = AnnotationRenderer()
        let image = Self.makeSolidImage(width: 2000, height: 800, red: 0.3, green: 0.5, blue: 0.6)
        for tool in [AnnotationTool.rectangle, .blur, .pixelate, .smartErase, .crop] {
            let item = AnnotationItem(tool: tool, startPoint: CGPoint(x: 0.2, y: 0.2),
                                      endPoint: CGPoint(x: 0.7, y: 0.7))
            let committed = renderer.render(baseImage: image, items: [item])
            let background = renderer.dragBackground(baseImage: image, items: [item], moving: item,
                                                      backdrop: .none, committed: committed)
            if tool == .rectangle {
                #expect(background === image)
                #expect(committed !== image)
                #expect(committed.width == 2000 && committed.height == 800)
            } else {
                #expect(background === committed)
            }
            #expect((renderer.dragLayer(baseImage: image, items: [item], moving: item) != nil) == (tool == .rectangle))
        }
    }

    @Test("The drag layer matches the visible crop")
    func dragLayerFollowsCrop() throws {
        let image = Self.makeSolidImage(width: 1000, height: 800, red: 0.3, green: 0.5, blue: 0.6)
        let crop = AnnotationItem(tool: .crop, startPoint: CGPoint(x: 0.1, y: 0.1), endPoint: CGPoint(x: 0.6, y: 0.6))
        let box = AnnotationItem(tool: .rectangle, startPoint: CGPoint(x: 0.2, y: 0.2), endPoint: CGPoint(x: 0.4, y: 0.4))
        let layer = try #require(AnnotationRenderer().dragLayer(baseImage: image, items: [crop, box], moving: box))
        #expect(layer.width == 500 && layer.height == 400)
    }

    @Test("Dragging an annotation against an edge keeps its size")
    func translateKeepsSize() {
        var item = AnnotationItem(tool: .rectangle, startPoint: CGPoint(x: 0.6, y: 0.5), endPoint: CGPoint(x: 0.9, y: 0.7))
        item.translate(dx: 0.8, dy: -0.9)
        #expect(abs(item.boundingRect.width - 0.3) < 1e-9 && abs(item.boundingRect.height - 0.2) < 1e-9)
        #expect(abs(item.boundingRect.maxX - 1) < 1e-9 && abs(item.boundingRect.minY) < 1e-9)
    }

    // MARK: - Synthetic Media Helpers

    private static func makeImageWithPositionedTexts(
        width: Int,
        height: Int,
        entries: [(String, CGPoint)]
    ) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!

        ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        for (text, pos) in entries {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 44),
                .foregroundColor: NSColor.black
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            ctx.textPosition = pos
            CTLineDraw(line, ctx)
        }

        return ctx.makeImage()!
    }

    private static func makeSolidImage(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private static func makeSyntheticScreenSampleBuffer(
        width: Int,
        height: Int,
        pts: CMTime,
        red: UInt8,
        green: UInt8,
        blue: UInt8
    ) throws -> CMSampleBuffer {
        var pixelBufferOut: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBufferOut
        )
        let pixelBuffer = pixelBufferOut!
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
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
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var formatDesc: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &formatDesc)

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBufferOut: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil,
            imageBuffer: pixelBuffer,
            formatDescription: formatDesc!,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBufferOut
        )
        let sb = sampleBufferOut!

        // Attach ScreenCaptureKit SCFrameStatus.complete (rawValue = 0) attachment expected by recorder
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            let key = Unmanaged.passUnretained("SCStreamFrameInfoStatus" as CFString).toOpaque()
            // Also set actual SCStreamFrameInfo.status key
            let scKey = Unmanaged.passUnretained(SCStreamFrameInfo.status.rawValue as CFString).toOpaque()
            let zeroNum = NSNumber(value: 0)
            let val = Unmanaged.passUnretained(zeroNum).toOpaque()
            CFDictionarySetValue(dict, key, val)
            CFDictionarySetValue(dict, scKey, val)
        }
        return sb
    }
}

import ScreenCaptureKit

private final class DummyEngine: ScreenCaptureEngineProtocol, @unchecked Sendable {
    let image: CGImage
    init(image: CGImage) { self.image = image }
    func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot {
        FrozenDisplaySnapshot(displayID: 1, image: image, displayFrame: .zero, scaleFactor: 2, visibleWindows: [])
    }
    func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] { [] }
    func captureActiveDisplay() async throws -> CapturedArtifact { CapturedArtifact(image: image, mode: .activeDisplay) }
    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact { CapturedArtifact(image: image, mode: .singleWindow) }
    func captureMultipleWindows(windowIDs: [UInt32], layout: MultiWindowLayoutStyle, includeShadow: Bool) async throws -> CapturedArtifact { CapturedArtifact(image: image, mode: .multiWindow) }
    func listCapturableApplications() async throws -> [CapturableApplication] { [] }
}

private final class StaticSettingsRepo: SettingsRepositoryProtocol, @unchecked Sendable {
    let settings: LakeshotSettings
    init(_ settings: LakeshotSettings) { self.settings = settings }
    func loadSettings() -> LakeshotSettings { settings }
    func saveSettings(_ settings: LakeshotSettings) {}
}

private final class DummyRecorder: ScreenRecordingEngineProtocol, @unchecked Sendable {
    var isRecording: Bool { false }
    func availableMicrophones() async -> [AudioInputDevice] { [] }
    func startRecording(target: RecordingTarget, configuration: RecordingConfiguration, outputDirectoryURL: URL) async throws {}
    func stopRecording() async throws -> [URL] { [] }
}

private final class DummyPermissionSvc: PermissionServiceProtocol, @unchecked Sendable {
    func currentStatus() async -> PermissionStatus {
        PermissionStatus(screenCaptureGranted: true, microphoneGranted: true, accessibilityGranted: true)
    }
    func requestScreenCaptureAccess() async -> Bool { true }
    func requestMicrophoneAccess() async -> Bool { true }
    func requestAccessibilityAccessIfNeeded() -> Bool { true }
}
