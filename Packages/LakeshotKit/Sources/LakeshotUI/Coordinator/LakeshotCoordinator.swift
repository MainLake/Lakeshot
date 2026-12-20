import AnnotationCanvas
import AppKit
import CoreDomain
import Foundation
import MacSystemBridge
import Observation
import SwiftUI

/// MainActor Presentation Coordinator wired via pure Domain Protocols (Clean Architecture).
/// Destroys transient windows and clears references immediately on dismiss to maintain < 25 MB idle footprint.
@MainActor
@Observable
public final class LakeshotCoordinator {
    public private(set) var settings: LakeshotSettings
    public private(set) var permissionStatus = PermissionStatus(screenCaptureGranted: false, microphoneGranted: false)
    public private(set) var availableMicrophones: [AudioInputDevice] = []
    public private(set) var runningApplications: [CapturableApplication] = []
    public private(set) var isRecordingVideo = false
    public private(set) var recordingElapsedSeconds = 0
    public private(set) var statusBannerMessage: String?

    private let captureUseCase: CaptureScreenUseCase
    private let captureEngine: ScreenCaptureEngineProtocol
    private let recordingEngine: ScreenRecordingEngineProtocol
    private let exportService: ClipboardAndExportServiceProtocol
    private let permissionService: PermissionServiceProtocol
    private let settingsRepository: SettingsRepositoryProtocol

    private let selectionController = FreezeFrameSelectionController()
    private let quickOverlayController = QuickAccessOverlayController()
    private let pinnedManager = PinnedScreenshotManager()
    private var hotkeyManager: GlobalHotkeyManager?

    private var annotationWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var recordingTimerTask: Task<Void, Never>?

    public init(
        captureUseCase: CaptureScreenUseCase,
        captureEngine: ScreenCaptureEngineProtocol,
        recordingEngine: ScreenRecordingEngineProtocol,
        exportService: ClipboardAndExportServiceProtocol,
        permissionService: PermissionServiceProtocol,
        settingsRepository: SettingsRepositoryProtocol
    ) {
        self.captureUseCase = captureUseCase
        self.captureEngine = captureEngine
        self.recordingEngine = recordingEngine
        self.exportService = exportService
        self.permissionService = permissionService
        self.settingsRepository = settingsRepository
        self.settings = settingsRepository.loadSettings()

        let hk = GlobalHotkeyManager { [weak self] action in
            self?.handleGlobalHotkey(action)
        }
        hk.registerDefaultShortcuts()
        self.hotkeyManager = hk

        Task {
            await refreshSystemContext()
            if !permissionStatus.screenCaptureGranted {
                openOnboardingWindow()
            }
        }
    }

    public func refreshSystemContext() async {
        permissionStatus = await permissionService.currentStatus()
        availableMicrophones = await recordingEngine.availableMicrophones()
        if permissionStatus.screenCaptureGranted,
           let apps = try? await captureEngine.listCapturableApplications() {
            runningApplications = apps
        }
    }

    public func updateSettings(_ mutate: (inout LakeshotSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = copy
        settingsRepository.saveSettings(copy)
    }

    // MARK: - Permissions

    public func requestScreenPermission() {
        Task {
            let granted = await permissionService.requestScreenCaptureAccess()
            await refreshSystemContext()
            if !granted {
                MacPermissionService.openScreenRecordingPrivacySettings()
            }
        }
    }

    public func requestMicrophonePermission() {
        Task {
            let granted = await permissionService.requestMicrophoneAccess()
            await refreshSystemContext()
            if !granted {
                MacPermissionService.openMicrophonePrivacySettings()
            }
        }
    }

    // MARK: - Screen Capture Flows

    public func startInteractiveCapture(mode: CaptureMode) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: mode) { [weak self] result in
                    guard let self else { return }
                    self.handleSelectionResult(result, snapshot: snapshot)
                }
            } catch LakeshotError.screenPermissionDenied {
                self.openOnboardingWindow()
            } catch {
                self.presentTransientStatus(error.localizedDescription)
            }
        }
    }

    public func triggerFullscreenCapture() {
        Task {
            do {
                // Brief 120ms delay if triggered from menu click so popover closes cleanly
                try? await Task.sleep(for: .milliseconds(120))
                let artifact = try await captureUseCase.captureFullscreen()
                presentPostCaptureExperience(for: artifact)
            } catch LakeshotError.screenPermissionDenied {
                openOnboardingWindow()
            } catch {
                presentTransientStatus(error.localizedDescription)
            }
        }
    }

    public func triggerAreaOCRCapture() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
                    guard let self else { return }
                    if case .area(let rect) = result,
                       let artifact = try? self.captureUseCase.cropArea(from: snapshot, selectionRectInPoints: rect) {
                        self.runOfflineOCR(on: artifact)
                    }
                }
            } catch LakeshotError.screenPermissionDenied {
                self.openOnboardingWindow()
            } catch {
                self.presentTransientStatus(error.localizedDescription)
            }
        }
    }

    // MARK: - Screen & Meeting Recording Flows

    public func toggleScreenRecording(areaSelectionFirst: Bool = false) {
        if isRecordingVideo {
            stopActiveRecording()
            return
        }

        if areaSelectionFirst {
            Task { [weak self] in
                guard let self else { return }
                do {
                    let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                    self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
                        guard let self else { return }
                        switch result {
                        case .area(let rect):
                            self.beginRecordingSession(cropRect: rect, windowID: nil)
                        case .singleWindow(let winID):
                            self.beginRecordingSession(cropRect: nil, windowID: winID)
                        default:
                            break
                        }
                    }
                } catch {
                    self.openOnboardingWindow()
                }
            }
        } else {
            beginRecordingSession(cropRect: nil, windowID: nil)
        }
    }

    private func beginRecordingSession(cropRect: CGRect?, windowID: UInt32?) {
        Task {
            do {
                let folderURL = URL(fileURLWithPath: settings.saveDirectoryPath, isDirectory: true)
                try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
                let outputURL = folderURL
                    .appendingPathComponent("Lakeshot Recording \(formatter.string(from: Date()))")
                    .appendingPathExtension("mov")

                try await recordingEngine.startRecording(
                    cropRect: cropRect,
                    windowID: windowID,
                    configuration: settings.recording,
                    outputURL: outputURL
                )

                isRecordingVideo = true
                recordingElapsedSeconds = 0
                startRecordingTimer()
            } catch LakeshotError.screenPermissionDenied {
                openOnboardingWindow()
            } catch {
                presentTransientStatus(error.localizedDescription)
            }
        }
    }

    public func stopActiveRecording() {
        recordingTimerTask?.cancel()
        recordingTimerTask = nil

        Task {
            do {
                let savedURL = try await recordingEngine.stopRecording()
                isRecordingVideo = false
                presentTransientStatus("Saved recording: \(savedURL.lastPathComponent)")
                MacSharingBridge.revealInFinder(savedURL)
            } catch {
                isRecordingVideo = false
                presentTransientStatus(error.localizedDescription)
            }
        }
    }

    // MARK: - Window Management (Aggressive Memory Reclamation)

    public func openAnnotationStudio(for artifact: CapturedArtifact) {
        closeAnnotationWindow()

        let studioView = AnnotationStudioView(artifact: artifact) { [weak self] editedArtifact, action in
            guard let self else { return }
            switch action {
            case .copyAndClose:
                try? self.exportService.copyImageToClipboard(editedArtifact)
                self.presentTransientStatus("Copied annotated capture to clipboard")
            case .saveToDisk:
                self.saveArtifactToConfiguredFolder(editedArtifact, reveal: true)
            case .shareAirDrop:
                if let url = try? self.exportService.writeTemporaryDragFile(editedArtifact, format: self.settings.defaultImageFormat) {
                    MacSharingBridge.shareViaAirDrop(fileURL: url)
                }
            }
            self.closeAnnotationWindow()
        }

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Lakeshot Annotation Studio"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(rootView: studioView)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.annotationWindow = window
    }

    public func closeAnnotationWindow() {
        annotationWindow?.contentView = nil
        annotationWindow?.orderOut(nil)
        annotationWindow?.close()
        annotationWindow = nil
    }

    public func openSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 620, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Lakeshot Settings"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(rootView: LakeshotSettingsView(coordinator: self))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow = window
    }

    public func openOnboardingWindow() {
        if let existing = onboardingWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 520, height: 430),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Lakeshot"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(
            rootView: OnboardingView(coordinator: self) { [weak self] in
                self?.onboardingWindow?.contentView = nil
                self?.onboardingWindow?.close()
                self?.onboardingWindow = nil
            }
        )
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.onboardingWindow = window
    }

    // MARK: - Private Helpers

    private func handleGlobalHotkey(_ action: GlobalHotkeyAction) {
        switch action {
        case .captureArea:
            startInteractiveCapture(mode: .area)
        case .captureWindow:
            startInteractiveCapture(mode: .singleWindow)
        case .captureFullscreen:
            triggerFullscreenCapture()
        case .toggleRecording:
            toggleScreenRecording(areaSelectionFirst: false)
        }
    }

    private func handleSelectionResult(_ result: SelectionOverlayResult, snapshot: FrozenDisplaySnapshot) {
        switch result {
        case .cancelled:
            break
        case .area(let rect):
            do {
                let artifact = try captureUseCase.cropArea(from: snapshot, selectionRectInPoints: rect)
                presentPostCaptureExperience(for: artifact)
            } catch {
                presentTransientStatus(error.localizedDescription)
            }
        case .singleWindow(let windowID):
            Task {
                if let artifact = try? await captureUseCase.captureSingleWindow(windowID: windowID) {
                    presentPostCaptureExperience(for: artifact)
                }
            }
        case .multipleWindows(let windowIDs):
            Task {
                if let artifact = try? await captureUseCase.captureMultipleWindows(windowIDs: windowIDs) {
                    presentPostCaptureExperience(for: artifact)
                }
            }
        }
    }

    private func presentPostCaptureExperience(for artifact: CapturedArtifact) {
        if !settings.showQuickAccessOverlay {
            saveArtifactToConfiguredFolder(artifact, reveal: false)
            return
        }

        let tempDragURL = try? exportService.writeTemporaryDragFile(artifact, format: settings.defaultImageFormat)
        quickOverlayController.present(
            artifact: artifact,
            dragFileURL: tempDragURL,
            durationSeconds: settings.quickOverlayDurationSeconds
        ) { [weak self] action in
            guard let self else { return }
            switch action {
            case .copy:
                try? self.exportService.copyImageToClipboard(artifact)
            case .save:
                self.saveArtifactToConfiguredFolder(artifact, reveal: true)
            case .annotate:
                self.openAnnotationStudio(for: artifact)
            case .pin:
                self.pinnedManager.pin(artifact: artifact) { [weak self] pinned in
                    try? self?.exportService.copyImageToClipboard(pinned)
                }
            case .ocr:
                self.runOfflineOCR(on: artifact)
            case .airDrop:
                if let url = tempDragURL ?? (try? self.exportService.writeTemporaryDragFile(artifact, format: self.settings.defaultImageFormat)) {
                    MacSharingBridge.shareViaAirDrop(fileURL: url)
                }
            case .dismiss:
                break
            }
        }
    }

    private func saveArtifactToConfiguredFolder(_ artifact: CapturedArtifact, reveal: Bool) {
        let dirURL = URL(fileURLWithPath: settings.saveDirectoryPath, isDirectory: true)
        if let savedURL = try? exportService.saveArtifact(artifact, format: settings.defaultImageFormat, directoryURL: dirURL) {
            presentTransientStatus("Saved \(savedURL.lastPathComponent)")
            if reveal {
                MacSharingBridge.revealInFinder(savedURL)
            }
        }
    }

    private func runOfflineOCR(on artifact: CapturedArtifact) {
        Task {
            if let text = try? await exportService.recognizeTextOffline(in: artifact.image),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MacSharingBridge.copyTextToClipboard(text)
                presentTransientStatus("Copied \(text.count) OCR characters to clipboard")
            } else {
                presentTransientStatus("No readable text found in selection")
            }
        }
    }

    private func startRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRecordingVideo else { break }
                self.recordingElapsedSeconds += 1
            }
        }
    }

    private func presentTransientStatus(_ message: String) {
        statusBannerMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            if self?.statusBannerMessage == message {
                self?.statusBannerMessage = nil
            }
        }
    }
}
