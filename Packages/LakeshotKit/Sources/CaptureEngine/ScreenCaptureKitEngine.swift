import AppKit
import CoreDomain
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

/// GPU-backed ScreenCaptureKit adapter optimized for Apple Silicon unified memory.
public actor ScreenCaptureKitEngine: ScreenCaptureEngineProtocol {
    public init() {}

    private struct ScreenInfo: Sendable {
        let id: CGDirectDisplayID
        let frame: CGRect
        let scale: CGFloat
    }

    public func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot {
        guard let snapshot = try await snapshots(activeDisplayOnly: true).first else {
            throw LakeshotError.noDisplayAvailable
        }
        return snapshot
    }

    public func prepareFrozenDisplaySnapshots() async throws -> [FrozenDisplaySnapshot] {
        try await snapshots(activeDisplayOnly: false)
    }

    /// Connected screens with the one under the pointer first.
    private static func connectedScreens() async -> [ScreenInfo] {
        await MainActor.run {
            let pointer = NSEvent.mouseLocation
            let active = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
            let ordered = NSScreen.screens.filter { $0 == active } + NSScreen.screens.filter { $0 != active }
            return ordered.compactMap { screen in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return nil
                }
                return ScreenInfo(id: number.uint32Value, frame: screen.frame, scale: screen.backingScaleFactor)
            }
        }
    }

    private func snapshots(activeDisplayOnly: Bool) async throws -> [FrozenDisplaySnapshot] {
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }
        let connected = await Self.connectedScreens()
        let screens = activeDisplayOnly ? Array(connected.prefix(1)) : connected
        guard !screens.isEmpty else { throw LakeshotError.noDisplayAvailable }

        let content = try await ScreenCaptureCalls.content(onScreenOnly: true)
        // All displays are frozen at the same time so they show the same instant.
        return try await withThrowingTaskGroup(of: (Int, FrozenDisplaySnapshot?).self) { group in
            for (index, screen) in screens.enumerated() {
                group.addTask {
                    do {
                        return (index, try await Self.snapshot(of: screen, content: content))
                    } catch where index > 0 {
                        // A secondary display that fails (asleep, just unplugged) must not block the active one.
                        return (index, nil)
                    }
                }
            }
            var results: [(Int, FrozenDisplaySnapshot)] = []
            for try await (index, snapshot) in group {
                if let snapshot { results.append((index, snapshot)) }
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func snapshot(of screen: ScreenInfo, content: SCShareableContent) async throws -> FrozenDisplaySnapshot {
        guard let scDisplay = content.displays.first(where: { $0.displayID == screen.id }) else {
            throw LakeshotError.noDisplayAvailable
        }
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == ownBundleID
        }

        let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
        let config = SCStreamConfiguration()
        config.width = Int((CGFloat(scDisplay.width) * screen.scale).rounded())
        config.height = Int((CGFloat(scDisplay.height) * screen.scale).rounded())
        config.showsCursor = false
        config.capturesAudio = false

        let cgImage = try await ScreenCaptureCalls.image(filter, config)

        let displayOrigin = scDisplay.frame.origin
        let localDisplayBounds = CGRect(origin: .zero, size: scDisplay.frame.size)
        let visibleWindows: [WindowDescriptor] = content.windows.compactMap { window in
            guard Self.isUserCapturableWindow(window, excludingBundleID: ownBundleID) else {
                return nil
            }
            let localFrame = window.frame.offsetBy(dx: -displayOrigin.x, dy: -displayOrigin.y)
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
            displayFrame: screen.frame,
            scaleFactor: screen.scale,
            visibleWindows: visibleWindows
        )
    }

    public func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] {
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }

        let ownBundleID = Bundle.main.bundleIdentifier
        let content = try await ScreenCaptureCalls.content(onScreenOnly: true)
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

        let content = try await ScreenCaptureCalls.content(onScreenOnly: false)
        guard let targetWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            throw LakeshotError.windowNotFound
        }

        let displays = await Self.displayGeometry(content.displays)
        let scaleFactor = CaptureDisplay.owner(of: targetWindow.frame, in: displays)?.scale
            ?? displays.first?.scale ?? 1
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

        let content = try await ScreenCaptureCalls.content(onScreenOnly: false)
        // Preserve exact user-chosen ordering!
        let orderedWindows: [SCWindow] = windowIDs.compactMap { targetID in
            content.windows.first(where: { $0.windowID == targetID })
        }
        guard !orderedWindows.isEmpty else {
            throw LakeshotError.windowNotFound
        }

        let displays = await Self.displayGeometry(content.displays)
        if layout == .originalScreenPositions {
            guard let plan = WindowComposition(windows: orderedWindows.map(\.frame), displays: displays,
                                               padding: includeShadow ? 36 : 0) else {
                throw LakeshotError.noDisplayAvailable
            }
            var canvas: CGContext?
            for tile in plan.tiles {
                guard let display = content.displays.first(where: { $0.displayID == tile.display.id }) else {
                    throw LakeshotError.noDisplayAvailable
                }
                let filter = SCContentFilter(display: display, including: orderedWindows)
                let config = SCStreamConfiguration()
                config.sourceRect = tile.source
                config.width = max(1, Int(ceil(tile.source.width * tile.display.scale)))
                config.height = max(1, Int(ceil(tile.source.height * tile.display.scale)))
                config.showsCursor = false
                config.ignoreShadowsDisplay = !includeShadow
                config.shouldBeOpaque = false
                config.backgroundColor = .clear
                let image = try await ScreenCaptureCalls.image(filter, config)
                if plan.tiles.count == 1 {
                    return CapturedArtifact(image: image, mode: .multiWindow, scaleFactor: plan.scale)
                }
                if canvas == nil {
                    canvas = CGContext(data: nil, width: Int(plan.size.width), height: Int(plan.size.height),
                                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    guard let context = canvas else {
                        throw LakeshotError.captureFailed(reason: "Cannot allocate window canvas.")
                    }
                    context.clear(CGRect(origin: .zero, size: plan.size))
                    context.interpolationQuality = .high
                }
                canvas?.draw(image, in: tile.destination)
            }
            guard let image = canvas?.makeImage() else {
                throw LakeshotError.captureFailed(reason: "Cannot compose windows.")
            }
            return CapturedArtifact(image: image, mode: .multiWindow, scaleFactor: plan.scale)
        }

        let scales = orderedWindows.map {
            CaptureDisplay.owner(of: $0.frame, in: displays)?.scale ?? displays.first?.scale ?? 1
        }
        let scaleFactor = scales.max() ?? 1
        var capturedImages: [CGImage] = []
        for (win, scale) in zip(orderedWindows, scales) {
            let img = try await Self.captureIndependentWindowImage(
                win, scaleFactor: scale, includeShadow: includeShadow
            )
            capturedImages.append(img)
        }

        let arranged = try Self.composeStudioGrid(images: capturedImages, scales: scales,
                                                  layout: layout, scaleFactor: scaleFactor)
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
        let content = try await ScreenCaptureCalls.content(onScreenOnly: false)
        let ownBundleID = Bundle.main.bundleIdentifier
        // Only apps the user can recognise; ScreenCaptureKit also lists helpers such as loginwindow or the Dock.
        let userApps = await MainActor.run {
            Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        }
        var seen: Set<String> = []

        return content.applications
            .filter { app in
                !app.bundleIdentifier.isEmpty &&
                !app.applicationName.isEmpty &&
                app.bundleIdentifier != ownBundleID &&
                userApps.contains(app.processID) &&
                seen.insert(app.bundleIdentifier).inserted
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

    private static func displayGeometry(_ displays: [SCDisplay]) async -> [CaptureDisplay] {
        // Join by ID only. NSScreen.frame uses AppKit's opposite Y axis.
        let scales = await MainActor.run {
            var result: [CGDirectDisplayID: CGFloat] = [:]
            for screen in NSScreen.screens {
                if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    result[id.uint32Value] = screen.backingScaleFactor
                }
            }
            return result
        }
        return displays.map {
            CaptureDisplay(id: $0.displayID, frame: $0.frame, scale: scales[$0.displayID] ?? 1)
        }
    }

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
        // One window that does not answer must not hold back the whole picker.
        return try await ScreenCaptureCalls.image(filter, config, limit: .seconds(3))
    }

    private static func captureIndependentWindowImage(
        _ window: SCWindow,
        scaleFactor: CGFloat,
        includeShadow: Bool
    ) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        // ScreenCaptureKit shrinks the window when its shadow does not fit in the canvas, which blurs it.
        // The shadow of an active window adds 112 pt per axis, so leave ample room and trim what is unused.
        let shadowPadding: CGFloat = includeShadow ? 240 : 0
        config.width = max(1, Int((window.frame.width + shadowPadding) * scaleFactor))
        config.height = max(1, Int((window.frame.height + shadowPadding) * scaleFactor))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = !includeShadow
        config.shouldBeOpaque = false
        config.backgroundColor = .clear
        let image = try await ScreenCaptureCalls.image(filter, config)
        return includeShadow ? image.trimmingTransparentMargins() : image
    }

    private static func composeStudioGrid(
        images: [CGImage],
        scales: [CGFloat],
        layout: MultiWindowLayoutStyle,
        scaleFactor: CGFloat
    ) throws -> CGImage {
        let outerMargin = Int(48.0 * scaleFactor)
        let gap = Int(28.0 * scaleFactor)

        let sizes = zip(images, scales).map { image, scale in
            (width: Int((CGFloat(image.width) * scaleFactor / scale).rounded()),
             height: Int((CGFloat(image.height) * scaleFactor / scale).rounded()))
        }
        let canvasWidth: Int
        let canvasHeight: Int

        if layout == .topAndBottom {
            let maxW = sizes.map(\.width).max() ?? 800
            let sumH = sizes.map(\.height).reduce(0, +) + gap * max(0, images.count - 1)
            canvasWidth = maxW + outerMargin * 2
            canvasHeight = sumH + outerMargin * 2
        } else {
            // Side-by-side normalized to clean proportional heights
            let targetHeight = sizes.map(\.height).max() ?? 900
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
            for (img, size) in zip(images, sizes) {
                let x = (canvasWidth - size.width) / 2
                let y = currentTopY - size.height
                ctx.draw(img, in: CGRect(x: x, y: y, width: size.width, height: size.height))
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
