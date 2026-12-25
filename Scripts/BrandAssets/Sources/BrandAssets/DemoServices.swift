import CoreDomain
import CoreGraphics
import Foundation
import LakeshotUI
import MacSystemBridge

// Stand-ins with sample data, so the README images never show a real screen or real devices.

struct DemoEngine: ScreenCaptureEngineProtocol, ScreenRecordingEngineProtocol {
    var isRecording: Bool { false }
    func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot { throw LakeshotError.noDisplayAvailable }
    func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] { [] }
    func captureActiveDisplay() async throws -> CapturedArtifact { throw LakeshotError.noDisplayAvailable }
    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact {
        throw LakeshotError.windowNotFound
    }
    func captureMultipleWindows(
        windowIDs: [UInt32],
        layout: MultiWindowLayoutStyle,
        includeShadow: Bool
    ) async throws -> CapturedArtifact { throw LakeshotError.windowNotFound }
    func listCapturableApplications() async throws -> [CapturableApplication] { [] }
    func availableMicrophones() async -> [AudioInputDevice] {
        [AudioInputDevice(id: "demo", name: "MacBook Microphone", isDefault: true)]
    }
    func startRecording(target: RecordingTarget, configuration: RecordingConfiguration, outputDirectoryURL: URL) async throws {}
    func stopRecording() async throws -> [URL] { [] }
}

struct DemoPermissions: PermissionServiceProtocol {
    func currentStatus() async -> PermissionStatus {
        PermissionStatus(screenCaptureGranted: true, microphoneGranted: true, accessibilityGranted: true)
    }
    func requestScreenCaptureAccess() async -> Bool { true }
    func requestMicrophoneAccess() async -> Bool { true }
    func requestAccessibilityAccessIfNeeded() -> Bool { true }
}

struct DemoSettings: SettingsRepositoryProtocol {
    func loadSettings() -> LakeshotSettings { LakeshotSettings() }
    func saveSettings(_ settings: LakeshotSettings) {}
}

@MainActor
func makeDemoCoordinator() async -> LakeshotCoordinator {
    let engine = DemoEngine(), export = MacClipboardAndExportService(), settings = DemoSettings()
    let coordinator = LakeshotCoordinator(
        captureUseCase: CaptureScreenUseCase(captureEngine: engine, exportService: export, settingsRepository: settings),
        captureEngine: engine,
        recordingEngine: engine,
        exportService: export,
        permissionService: DemoPermissions(),
        settingsRepository: settings,
        startSystemIntegration: false
    )
    await coordinator.refreshSystemContext()
    return coordinator
}
