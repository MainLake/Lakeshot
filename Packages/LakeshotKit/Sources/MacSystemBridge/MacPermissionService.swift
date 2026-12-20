import AppKit
import AVFoundation
import CoreDomain
import CoreGraphics
import Foundation

/// Manages macOS TCC Screen Recording and Microphone authorization cleanly.
public final class MacPermissionService: PermissionServiceProtocol, Sendable {
    public init() {}

    public func currentStatus() async -> PermissionStatus {
        let screenGranted = CGPreflightScreenCaptureAccess()
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        return PermissionStatus(
            screenCaptureGranted: screenGranted,
            microphoneGranted: micStatus == .authorized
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
}
