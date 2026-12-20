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

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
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
            guard window.isOnScreen,
                  window.windowLayer == 0,
                  window.frame.width >= 40,
                  window.frame.height >= 40,
                  window.owningApplication?.bundleIdentifier != ownBundleID else {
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

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let targetWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            throw LakeshotError.windowNotFound
        }

        let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
        let config = SCStreamConfiguration()
        let shadowPadding: CGFloat = includeShadow ? 68.0 : 0.0
        config.width = max(1, Int((targetWindow.frame.width + shadowPadding) * scaleFactor))
        config.height = max(1, Int((targetWindow.frame.height + shadowPadding) * scaleFactor))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = !includeShadow
        config.shouldBeOpaque = false
        config.backgroundColor = .clear

        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: config
        )

        return CapturedArtifact(
            image: image,
            mode: .singleWindow,
            scaleFactor: scaleFactor
        )
    }

    public func captureMultipleWindows(windowIDs: [UInt32], includeShadow: Bool) async throws -> CapturedArtifact {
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

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let idSet = Set(windowIDs)
        let selectedWindows = content.windows.filter { idSet.contains($0.windowID) }
        guard !selectedWindows.isEmpty,
              let scDisplay = content.displays.first else {
            throw LakeshotError.windowNotFound
        }

        var unionRect = selectedWindows[0].frame
        for win in selectedWindows.dropFirst() {
            unionRect = unionRect.union(win.frame)
        }
        let padding: CGFloat = includeShadow ? 36.0 : 0.0
        let paddedRect = unionRect.insetBy(dx: -padding, dy: -padding)
            .intersection(scDisplay.frame)

        let filter = SCContentFilter(display: scDisplay, including: selectedWindows)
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

        return CapturedArtifact(
            image: image,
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
}
