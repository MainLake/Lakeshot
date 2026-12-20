import AppKit
@preconcurrency import ApplicationServices
import AVFoundation
import CoreDomain
import CoreGraphics
import Foundation

/// Manages macOS TCC Screen Recording, Microphone, and Accessibility (for live Keystroke HUD) cleanly.
public final class MacPermissionService: PermissionServiceProtocol, Sendable {
    public init() {}

    public func currentStatus() async -> PermissionStatus {
        let screenGranted = CGPreflightScreenCaptureAccess()
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let accessibilityGranted = AXIsProcessTrusted()
        return PermissionStatus(
            screenCaptureGranted: screenGranted,
            microphoneGranted: micStatus == .authorized,
            accessibilityGranted: accessibilityGranted
        )
    }

    public func requestScreenCaptureAccess() async -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        return CGRequestScreenCaptureAccess()
    }

    public func requestMicrophoneAccess() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .authorized {
            return true
        }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func requestAccessibilityAccessIfNeeded() -> Bool {
        if AXIsProcessTrusted() {
            return true
        }
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    public static func openScreenRecordingPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openAccessibilityPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
