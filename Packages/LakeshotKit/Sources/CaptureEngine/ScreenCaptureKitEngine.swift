import AppKit
import CoreDomain
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

/// GPU-backed ScreenCaptureKit adapter optimized for Apple Silicon unified memory.
public actor ScreenCaptureKitEngine: ScreenCaptureEngineProtocol {
    public init() {}

    public func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot {
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }

        let targetScreenInfo = await MainActor.run { () -> (CGDirectDisplayID, CGRect, CGFloat)? in
            let mouseLocation = NSEvent.mouseLocation
            let activeScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            guard let screen = activeScreen,
                  let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            return (CGDirectDisplayID(screenNumber.uint32Value), screen.frame, screen.backingScaleFactor)
        }

        guard let (displayID, screenFrame, scaleFactor) = targetScreenInfo else {
            throw LakeshotError.noDisplayAvailable
        }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw LakeshotError.noDisplayAvailable
        }

        let ownBundleID = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == ownBundleID
        }

        let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
        let config = SCStreamConfiguration()
        config.width = Int(CGFloat(scDisplay.width) * scaleFactor)
        config.height = Int(CGFloat(scDisplay.height) * scaleFactor)
        config.showsCursor = false
        config.capturesAudio = false

        let cgImage = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: config
        )

        let displayOrigin = scDisplay.frame.origin
        let visibleWindows: [WindowDescriptor] = content.windows.compactMap { window in
            guard Self.isUserCapturableWindow(window, excludingBundleID: ownBundleID) else {
                return nil
            }
            let localFrame = CGRect(
                x: window.frame.origin.x - displayOrigin.x,
                y: window.frame.origin.y - displayOrigin.y,
                width: window.frame.width,
                height: window.frame.height
            )
            let localDisplayBounds = CGRect(x: 0, y: 0, width: scDisplay.frame.width, height: scDisplay.frame.height)
            guard localFrame.intersects(localDisplayBounds) else { return nil }

            return WindowDescriptor(
                id: window.windowID,
                title: window.title ?? "",
                ownerName: window.owningApplication?.applicationName ?? "Window",
                bundleIdentifier: window.owningApplication?.bundleIdentifier,
                frame: localFrame,
                layer: window.windowLayer
            )
        }

        return FrozenDisplaySnapshot(
            displayID: scDisplay.displayID,
            image: cgImage,
            displayFrame: screenFrame,
            scaleFactor: scaleFactor,
            visibleWindows: visibleWindows
        )
    }

    public func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] {
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }

        let ownBundleID = Bundle.main.bundleIdentifier
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let candidateWindows = content.windows.filter {
            Self.isUserCapturableWindow($0, excludingBundleID: ownBundleID)
        }

        // Capture crisp GPU thumbnails concurrently even for windows occluded behind maximized apps
        return await withTaskGroup(of: (Int, WindowDescriptor).self) { group in
            for (index, scWindow) in candidateWindows.enumerated() {
                group.addTask {
                    let thumb = try? await Self.captureThumbnail(for: scWindow, maxDimension: 460)
                    let descriptor = WindowDescriptor(
                        id: scWindow.windowID,
                        title: scWindow.title ?? "",
                        ownerName: scWindow.owningApplication?.applicationName ?? "Application",
                        bundleIdentifier: scWindow.owningApplication?.bundleIdentifier,
                        frame: scWindow.frame,
                        layer: scWindow.windowLayer,
                        thumbnail: thumb
                    )
                    return (index, descriptor)
                }
            }

            var indexedResults: [(Int, WindowDescriptor)] = []
            for await pair in group {
                indexedResults.append(pair)
            }
            return indexedResults
                .sorted { $0.0 < $1.0 }
                .map(\.1)
        }
    }

    public func captureActiveDisplay() async throws -> CapturedArtifact {
        let snapshot = try await prepareFrozenDisplaySnapshot()
        return CapturedArtifact(
            image: snapshot.image,
            mode: .activeDisplay,
            scaleFactor: snapshot.scaleFactor
        )
    }

    public func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact {
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }

        let scaleFactor = await MainActor.run {
            NSScreen.main?.backingScaleFactor ?? 2.0
        }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let targetWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            throw LakeshotError.windowNotFound
        }

        let image = try await Self.captureIndependentWindowImage(
            targetWindow,
            scaleFactor: scaleFactor,
            includeShadow: includeShadow
        )

        return CapturedArtifact(
            image: image,
            mode: .singleWindow,
            scaleFactor: scaleFactor
        )
    }

    public func captureMultipleWindows(
        windowIDs: [UInt32],
        layout: MultiWindowLayoutStyle,
        includeShadow: Bool
    ) async throws -> CapturedArtifact {
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }
        guard !windowIDs.isEmpty else {
            throw LakeshotError.windowNotFound
        }
        if windowIDs.count == 1, let singleID = windowIDs.first {
            return try await captureWindow(windowID: singleID, includeShadow: includeShadow)
        }

        let scaleFactor = await MainActor.run {
            NSScreen.main?.backingScaleFactor ?? 2.0
        }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        // Preserve exact user-chosen ordering!
        let orderedWindows: [SCWindow] = windowIDs.compactMap { targetID in
            content.windows.first(where: { $0.windowID == targetID })
        }
        guard !orderedWindows.isEmpty else {
            throw LakeshotError.windowNotFound
        }

        if layout == .originalScreenPositions, let scDisplay = content.displays.first {
            var unionRect = orderedWindows[0].frame
            for win in orderedWindows.dropFirst() {
                unionRect = unionRect.union(win.frame)
            }
            let padding: CGFloat = includeShadow ? 36.0 : 0.0
            let paddedRect = unionRect.insetBy(dx: -padding, dy: -padding)
                .intersection(scDisplay.frame)

            let filter = SCContentFilter(display: scDisplay, including: orderedWindows)
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(
                x: paddedRect.origin.x - scDisplay.frame.origin.x,
                y: paddedRect.origin.y - scDisplay.frame.origin.y,
                width: paddedRect.width,
                height: paddedRect.height
            )
            config.width = max(1, Int(paddedRect.width * scaleFactor))
            config.height = max(1, Int(paddedRect.height * scaleFactor))
            config.showsCursor = false
            config.ignoreShadowsDisplay = !includeShadow
            config.shouldBeOpaque = false
            config.backgroundColor = .clear

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )

            return CapturedArtifact(image: image, mode: .multiWindow, scaleFactor: scaleFactor)
        }

        // Studio Arranged Layout (Side-by-Side or Top-and-Bottom):
        // Captures each window independently (zero occlusion even if overlapping!) and arranges cleanly on a studio canvas.
        var capturedImages: [CGImage] = []
        for win in orderedWindows {
            let img = try await Self.captureIndependentWindowImage(
                win,
                scaleFactor: scaleFactor,
                includeShadow: includeShadow
            )
            capturedImages.append(img)
        }

        let arranged = try Self.composeStudioGrid(images: capturedImages, layout: layout, scaleFactor: scaleFactor)
        return CapturedArtifact(
            image: arranged,
            mode: .multiWindow,
            scaleFactor: scaleFactor
        )
    }

    public func listCapturableApplications() async throws -> [CapturableApplication] {
        guard CGPreflightScreenCaptureAccess() else {
            return []
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let ownBundleID = Bundle.main.bundleIdentifier

        return content.applications
            .filter { app in
                !app.bundleIdentifier.isEmpty &&
                !app.applicationName.isEmpty &&
                app.bundleIdentifier != ownBundleID
            }
            .map { app in
                CapturableApplication(
                    bundleIdentifier: app.bundleIdentifier,
                    name: app.applicationName,
                    processID: app.processID
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Helpers

    private static func isUserCapturableWindow(_ window: SCWindow, excludingBundleID: String?) -> Bool {
        let excludedSystemBundles: Set<String> = [
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui",
            "com.apple.WindowManager",
            "com.apple.systemuiserver"
        ]
        guard window.isOnScreen,
              window.windowLayer == 0,
              window.frame.width >= 90,
              window.frame.height >= 70 else {
            return false
        }
        if let bundleID = window.owningApplication?.bundleIdentifier {
            if bundleID == excludingBundleID || excludedSystemBundles.contains(bundleID) {
                return false
            }
        }
        return true
    }

    private static func captureThumbnail(for window: SCWindow, maxDimension: CGFloat) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let aspect = max(0.2, window.frame.width / max(1, window.frame.height))
        if aspect >= 1.0 {
            config.width = Int(maxDimension)
            config.height = max(60, Int(maxDimension / aspect))
        } else {
            config.height = Int(maxDimension)
            config.width = max(60, Int(maxDimension * aspect))
        }
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private static func captureIndependentWindowImage(
        _ window: SCWindow,
        scaleFactor: CGFloat,
        includeShadow: Bool
    ) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let shadowPadding: CGFloat = includeShadow ? 56.0 : 0.0
        config.width = max(1, Int((window.frame.width + shadowPadding) * scaleFactor))
        config.height = max(1, Int((window.frame.height + shadowPadding) * scaleFactor))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = !includeShadow
        config.shouldBeOpaque = false
        config.backgroundColor = .clear
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private static func composeStudioGrid(
        images: [CGImage],
        layout: MultiWindowLayoutStyle,
        scaleFactor: CGFloat
    ) throws -> CGImage {
        let outerMargin = Int(48.0 * scaleFactor)
        let gap = Int(28.0 * scaleFactor)

        let canvasWidth: Int
        let canvasHeight: Int

        if layout == .topAndBottom {
            let maxW = images.map(\.width).max() ?? 800
            let sumH = images.map(\.height).reduce(0, +) + gap * max(0, images.count - 1)
            canvasWidth = maxW + outerMargin * 2
            canvasHeight = sumH + outerMargin * 2
        } else {
            // Side-by-side normalized to clean proportional heights
            let targetHeight = images.map(\.height).max() ?? 900
            let scaledWidths = images.map { img in
                Int((CGFloat(img.width) * (CGFloat(targetHeight) / CGFloat(max(1, img.height)))).rounded())
            }
            let sumW = scaledWidths.reduce(0, +) + gap * max(0, images.count - 1)
            canvasWidth = sumW + outerMargin * 2
            canvasHeight = targetHeight + outerMargin * 2
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: canvasWidth,
            height: canvasHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw LakeshotError.captureFailed(reason: "Failed to allocate multi-window studio canvas.")
        }

        // Subtle dark slate studio gradient backdrop so arranged windows look polished immediately
        let gradientColors = [
            CGColor(red: 0.10, green: 0.13, blue: 0.20, alpha: 1.0),
            CGColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0)
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: canvasHeight),
                end: CGPoint(x: canvasWidth, y: 0),
                options: []
            )
        }

        ctx.interpolationQuality = .high

        if layout == .topAndBottom {
            var currentTopY = canvasHeight - outerMargin
            for img in images {
                let x = (canvasWidth - img.width) / 2
                let y = currentTopY - img.height
                ctx.draw(img, in: CGRect(x: x, y: y, width: img.width, height: img.height))
                currentTopY = y - gap
            }
        } else {
            let targetHeight = canvasHeight - outerMargin * 2
            var currentX = outerMargin
            for img in images {
                let drawWidth = Int((CGFloat(img.width) * (CGFloat(targetHeight) / CGFloat(max(1, img.height)))).rounded())
                let y = outerMargin
                ctx.draw(img, in: CGRect(x: currentX, y: y, width: drawWidth, height: targetHeight))
                currentX += drawWidth + gap
            }
        }

        guard let output = ctx.makeImage() else {
            throw LakeshotError.captureFailed(reason: "Failed to render arranged multi-window image.")
        }
        return output
    }
}
