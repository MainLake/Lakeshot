import AnnotationCanvas
import AppKit
import CoreDomain
import Foundation
import MacSystemBridge
import Observation
import SwiftUI
import os

/// MainActor Presentation Coordinator wired via pure Domain Protocols (Clean Architecture).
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

    /// Optional callback registered by the AppKit MenuBar agent so popovers close automatically before capturing.
    public var onDismissMenuPopover: (() -> Void)?

    private static let logger = Logger(subsystem: "com.mainlake.lakeshot", category: "Coordinator")
    private var errorPanel: NSPanel?
    private var errorDismissTask: Task<Void, Never>?
    private var captureUseCase: CaptureScreenUseCase
    private let captureEngine: ScreenCaptureEngineProtocol
    private let recordingEngine: ScreenRecordingEngineProtocol
    private let exportService: ClipboardAndExportServiceProtocol
    private let permissionService: PermissionServiceProtocol
    private let settingsRepository: SettingsRepositoryProtocol

    private let selectionController = FreezeFrameSelectionController()
    private let quickOverlayController = QuickAccessOverlayController()
    private let pinnedManager = PinnedScreenshotManager()
    private let recordingEffectsController = RecordingVisualEffectsController()
    private var hotkeyManager: GlobalHotkeyManager?

    private var windowPickerWindow: NSWindow?
    private var annotationWindow: NSWindow?
    private var ocrWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var recordingTimerTask: Task<Void, Never>?

    public init(
        captureUseCase: CaptureScreenUseCase,
        captureEngine: ScreenCaptureEngineProtocol,
        recordingEngine: ScreenRecordingEngineProtocol,
        exportService: ClipboardAndExportServiceProtocol,
        permissionService: PermissionServiceProtocol,
        settingsRepository: SettingsRepositoryProtocol,
        startSystemIntegration: Bool = true
    ) {
        self.captureUseCase = captureUseCase
        self.captureEngine = captureEngine
        self.recordingEngine = recordingEngine
        self.exportService = exportService
        self.permissionService = permissionService
        self.settingsRepository = settingsRepository
        self.settings = settingsRepository.loadSettings()

        self.captureUseCase.onAutomaticCopyFailure = { [weak self] error in
            Task { @MainActor in self?.report(error, "Could not copy the capture automatically.") }
        }

        guard startSystemIntegration else { return }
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
        guard permissionStatus.screenCaptureGranted else {
            runningApplications = []
            return
        }
        do {
            runningApplications = try await captureEngine.listCapturableApplications()
        } catch {
            runningApplications = []
            report(error, "Could not refresh the application list.")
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

    public func ensureAccessibilityForKeystrokes() {
        let trusted = permissionService.requestAccessibilityAccessIfNeeded()
        Task { await refreshSystemContext() }
        if !trusted {
            MacPermissionService.openAccessibilityPrivacySettings()
        }
    }

    // MARK: - Screen Capture Flows

    public func startAreaCapture() {
        onDismissMenuPopover?()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(90))
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
                    guard let self else { return }
                    self.handleSelectionResult(result, snapshot: snapshot)
                }
            } catch {
                self.report(error, "Could not prepare area selection.")
            }
        }
    }

    /// Opens the Visual Window Studio Picker (works effortlessly even when a full-screen app covers other windows!).
    public func openWindowCapturePicker(allowMultipleByDefault: Bool) {
        onDismissMenuPopover?()
        presentWindowStudioPicker(intent: .screenshot(allowMultiple: allowMultipleByDefault))
    }

    public func triggerFullscreenCapture() {
        onDismissMenuPopover?()
        Task {
            do {
                try await Task.sleep(for: .milliseconds(120))
                let artifact = try await captureUseCase.captureFullscreen()
                presentPostCaptureExperience(for: artifact)
            } catch {
                report(error, "Could not capture the display.")
            }
        }
    }

    public func triggerAreaOCRCapture() {
        onDismissMenuPopover?()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(90))
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
                    guard let self else { return }
                    // IMPORTANT: copyToClipboard = false so the screenshot image NEVER overwrites extracted plain text!
                    guard case .area(let rect) = result else { return }
                    do {
                        let artifact = try self.captureUseCase.cropArea(
                            from: snapshot, selectionRectInPoints: rect, copyToClipboard: false
                        )
                        self.openInteractiveOCRStudio(for: artifact)
                    } catch {
                        self.report(error, "Could not crop the text selection.")
                    }
                }
            } catch {
                self.report(error, "Could not prepare text selection.")
            }
        }
    }

    // MARK: - Screen, Area & Multi-Window Recording Flows

    public func startFullscreenRecording() {
        if isRecordingVideo {
            stopActiveRecording()
            return
        }
        onDismissMenuPopover?()
        beginRecordingSession(target: .fullDisplay)
    }

    public func startAreaRecording() {
        if isRecordingVideo {
            stopActiveRecording()
            return
        }
        onDismissMenuPopover?()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(90))
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .area(let rect):
                        self.beginRecordingSession(target: .area(rect, displayID: snapshot.displayID))
                    case .singleWindow(let winID):
                        self.beginRecordingSession(target: .singleWindow(winID))
                    case .multipleWindows(let winIDs):
                        self.beginRecordingSession(
                            target: .multipleWindows(
                                windowIDs: winIDs,
                                layout: .sideBySide,
                                outputMode: self.settings.recording.multiWindowOutputMode
                            )
                        )
                    case .cancelled:
                        break
                    }
                }
            } catch {
                self.report(error, "Could not prepare the recording area.")
            }
        }
    }

    public func openWindowRecordingPicker() {
        if isRecordingVideo {
            stopActiveRecording()
            return
        }
        onDismissMenuPopover?()
        presentWindowStudioPicker(intent: .videoRecording)
    }

    private func beginRecordingSession(target: RecordingTarget) {
        Task {
            do {
                if settings.recording.showKeystrokeHUD && !permissionStatus.accessibilityGranted {
                    _ = permissionService.requestAccessibilityAccessIfNeeded()
                }

                recordingEffectsController.startEffects(
                    enableClickRipples: settings.recording.animateMouseClicks,
                    enableKeystrokeHUD: settings.recording.showKeystrokeHUD,
                    keystrokePosition: settings.recording.keystrokeHUDPosition
                )

                let folderURL = URL(fileURLWithPath: settings.saveDirectoryPath, isDirectory: true)
                try await recordingEngine.startRecording(
                    target: target,
                    configuration: settings.recording,
                    outputDirectoryURL: folderURL
                )

                isRecordingVideo = true
                recordingElapsedSeconds = 0
                startRecordingTimer()
            } catch {
                recordingEffectsController.stopEffects()
                report(error, "Could not start recording.")
            }
        }
    }

    public func stopActiveRecording() {
        onDismissMenuPopover?()
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
        recordingEffectsController.stopEffects()

        Task {
            do {
                let savedURLs = try await recordingEngine.stopRecording()
                isRecordingVideo = false
                if let firstURL = savedURLs.first {
                    if savedURLs.count > 1 {
                        presentTransientStatus("Saved \(savedURLs.count) video files in Finder")
                    } else {
                        presentTransientStatus("Saved recording: \(firstURL.lastPathComponent)")
                    }
                    NSWorkspace.shared.activateFileViewerSelecting(savedURLs)
                }
            } catch {
                isRecordingVideo = false
                report(error, "Could not finalize recording.")
            }
        }
    }

    public func toggleLiveRecordingClickRipples() {
        updateSettings { $0.recording.animateMouseClicks.toggle() }
        if isRecordingVideo {
            recordingEffectsController.startEffects(
                enableClickRipples: settings.recording.animateMouseClicks,
                enableKeystrokeHUD: settings.recording.showKeystrokeHUD,
                keystrokePosition: settings.recording.keystrokeHUDPosition
            )
        }
    }

    public func toggleLiveRecordingKeystrokeHUD() {
        let enabling = !settings.recording.showKeystrokeHUD
        updateSettings { $0.recording.showKeystrokeHUD = enabling }
        if enabling && !permissionStatus.accessibilityGranted {
            ensureAccessibilityForKeystrokes()
        }
        if isRecordingVideo {
            recordingEffectsController.startEffects(
                enableClickRipples: settings.recording.animateMouseClicks,
                enableKeystrokeHUD: settings.recording.showKeystrokeHUD,
                keystrokePosition: settings.recording.keystrokeHUDPosition
            )
        }
    }

    // MARK: - Visual Window Studio Picker Window

    private func presentWindowStudioPicker(intent: WindowStudioPickerView.IntentMode) {
        closeWindowPicker()

        Task { [weak self] in
            guard let self else { return }
            do {
                let openWindows = try await self.captureUseCase.listOpenWindowsWithThumbnails()
                let pickerView = WindowStudioPickerView(
                    intent: intent,
                    windows: openWindows,
                    defaultOutputMode: self.settings.recording.multiWindowOutputMode,
                    defaultResolution: self.settings.recording.resolutionPreset,
                    onRefresh: { [weak self] in
                        guard let self else { return [] }
                        do {
                            return try await self.captureUseCase.listOpenWindowsWithThumbnails()
                        } catch {
                            self.report(error, "Could not refresh windows.")
                            return []
                        }
                    },
                    onDecide: { [weak self] decision in
                        guard let self else { return }
                        self.closeWindowPicker()
                        self.handleWindowPickerDecision(decision, intent: intent)
                    }
                )

                let window = NSWindow(
                    contentRect: CGRect(x: 0, y: 0, width: 920, height: 620),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                window.title = "Lakeshot Window Studio"
                window.isReleasedWhenClosed = false
                window.center()
                window.contentView = NSHostingView(rootView: pickerView)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                self.windowPickerWindow = window
            } catch {
                self.report(error, "Could not list windows.")
            }
        }
    }

    private func closeWindowPicker() {
        windowPickerWindow?.contentView = nil
        windowPickerWindow?.orderOut(nil)
        windowPickerWindow?.close()
        windowPickerWindow = nil
    }

    private func handleWindowPickerDecision(
        _ decision: WindowStudioPickerView.PickerDecision,
        intent: WindowStudioPickerView.IntentMode
    ) {
        switch decision {
        case .cancel:
            break

        case .fallbackToOnScreenCrosshair:
            Task { [weak self] in
                guard let self else { return }
                do {
                    let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                    self.selectionController.present(snapshot: snapshot, initialMode: .singleWindow) { [weak self] res in
                        guard let self else { return }
                        if case .videoRecording = intent {
                            if case .singleWindow(let winID) = res {
                                self.beginRecordingSession(target: .singleWindow(winID))
                            }
                        } else {
                            self.handleSelectionResult(res, snapshot: snapshot)
                        }
                    }
                } catch {
                    self.report(error, "Could not prepare window selection.")
                }
            }

        case .captureSingleWindow(let windowID):
            Task {
                do {
                    let artifact = try await captureUseCase.captureSingleWindow(windowID: windowID)
                    presentPostCaptureExperience(for: artifact)
                } catch {
                    report(error, "Could not capture the selected windows.")
                }
            }

        case .captureMultipleWindows(let windowIDs, let layout):
            Task {
                do {
                    let artifact = try await captureUseCase.captureMultipleWindows(windowIDs: windowIDs, layout: layout)
                    presentPostCaptureExperience(for: artifact)
                } catch {
                    report(error, "Could not capture the selected windows.")
                }
            }

        case .recordSingleWindow(let windowID, let resolution):
            updateSettings { $0.recording.resolutionPreset = resolution }
            beginRecordingSession(target: .singleWindow(windowID))

        case .recordMultipleWindows(let windowIDs, let layout, let outputMode, let resolution):
            updateSettings {
                $0.recording.multiWindowOutputMode = outputMode
                $0.recording.resolutionPreset = resolution
            }
            beginRecordingSession(
                target: .multipleWindows(
                    windowIDs: windowIDs,
                    layout: layout,
                    outputMode: outputMode
                )
            )
        }
    }

    // MARK: - Window Management & Full Bidirectional Navigation

    public func openAnnotationStudio(for artifact: CapturedArtifact) {
        closeAnnotationWindow()

        let studioView = AnnotationStudioView(artifact: artifact) { [weak self] editedArtifact, action in
            guard let self else { return }
            self.closeAnnotationWindow()

            switch action {
            case .returnToPreviewMenu:
                self.copyImage(editedArtifact)
                self.presentPostCaptureExperience(for: editedArtifact)
            case .pinToScreen:
                self.pinArtifactWithFullActions(editedArtifact)
            case .copyAndClose:
                if self.copyImage(editedArtifact) {
                    self.presentTransientStatus("Copied annotated capture to clipboard")
                }
            case .saveToDisk:
                self.saveArtifactToConfiguredFolder(editedArtifact, reveal: true)
            case .shareAirDrop:
                if let url = self.temporaryFile(editedArtifact) {
                    MacSharingBridge.shareViaAirDrop(fileURL: url)
                }
            }
        }

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 670),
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
        onDismissMenuPopover?()
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 520),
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
        onDismissMenuPopover?()
        if let existing = onboardingWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 540, height: 470),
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
            startAreaCapture()
        case .captureWindow:
            openWindowCapturePicker(allowMultipleByDefault: false)
        case .captureFullscreen:
            triggerFullscreenCapture()
        case .toggleRecording:
            startFullscreenRecording()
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
                report(error, "Could not crop the selection.")
            }
        case .singleWindow(let windowID):
            Task {
                do {
                    let artifact = try await captureUseCase.captureSingleWindow(windowID: windowID)
                    presentPostCaptureExperience(for: artifact)
                } catch {
                    report(error, "Could not capture the selected windows.")
                }
            }
        case .multipleWindows(let windowIDs):
            Task {
                do {
                    let artifact = try await captureUseCase.captureMultipleWindows(windowIDs: windowIDs, layout: .sideBySide)
                    presentPostCaptureExperience(for: artifact)
                } catch {
                    report(error, "Could not capture the selected windows.")
                }
            }
        }
    }

    private func pinArtifactWithFullActions(_ artifact: CapturedArtifact) {
        pinnedManager.pin(artifact: artifact) { [weak self] pinnedArtifact, action in
            guard let self else { return }
            switch action {
            case .copy:
                self.copyImage(pinnedArtifact)
            case .save:
                self.saveArtifactToConfiguredFolder(pinnedArtifact, reveal: true)
            case .editInStudio:
                self.openAnnotationStudio(for: pinnedArtifact)
            case .returnToPreviewMenu:
                self.presentPostCaptureExperience(for: pinnedArtifact)
            }
        }
    }

    private func presentPostCaptureExperience(for artifact: CapturedArtifact) {
        if !settings.showQuickAccessOverlay {
            saveArtifactToConfiguredFolder(artifact, reveal: false)
            return
        }

        let tempDragURL = temporaryFile(artifact)
        quickOverlayController.present(
            artifact: artifact,
            dragFileURL: tempDragURL,
            corner: settings.previewCorner,
            durationSeconds: settings.quickOverlayDurationSeconds
        ) { [weak self] action in
            guard let self else { return }
            switch action {
            case .copy:
                self.copyImage(artifact)
            case .save:
                self.saveArtifactToConfiguredFolder(artifact, reveal: true)
            case .annotate:
                self.openAnnotationStudio(for: artifact)
            case .pin:
                self.pinArtifactWithFullActions(artifact)
            case .ocr:
                self.quickOverlayController.dismiss()
                self.openInteractiveOCRStudio(for: artifact)
            case .airDrop:
                if let url = tempDragURL ?? self.temporaryFile(artifact) {
                    MacSharingBridge.shareViaAirDrop(fileURL: url)
                }
            case .dismiss:
                break
            }
        }
    }

    private func saveArtifactToConfiguredFolder(_ artifact: CapturedArtifact, reveal: Bool) {
        let dirURL = URL(fileURLWithPath: settings.saveDirectoryPath, isDirectory: true)
        do {
            let savedURL = try exportService.saveArtifact(artifact, format: settings.defaultImageFormat, directoryURL: dirURL)
            presentTransientStatus("Saved \(savedURL.lastPathComponent)")
            if reveal {
                MacSharingBridge.revealInFinder(savedURL)
            }
        } catch {
            report(error, "Could not save the capture. Check the save folder and format.")
        }
    }

    public func openInteractiveOCRStudio(for artifact: CapturedArtifact) {
        closeOCRWindow()
        Task { [weak self] in
            guard let self else { return }
            let blocks: [OCRTextBlock]
            do {
                blocks = try await self.exportService.recognizeTextBlocksOffline(in: artifact.image)
            } catch {
                self.report(error, "Text recognition failed.")
                return
            }
            let fullPlainText = blocks.map(\.text).joined(separator: "\n")

            if !fullPlainText.isEmpty {
                self.exportService.copyPlainTextToClipboard(fullPlainText)
                self.presentTransientStatus("Copied \(fullPlainText.count) OCR text characters to clipboard")
            } else {
                self.presentTransientStatus("No readable text found in selected region")
            }

            let studioView = OCRStudioInspectorView(artifact: artifact, blocks: blocks) { [weak self] action in
                guard let self else { return }
                switch action {
                case .copyText(let chosenText, let closeWindow):
                    self.exportService.copyPlainTextToClipboard(chosenText)
                    self.presentTransientStatus("Copied \(chosenText.count) plain-text characters")
                    if closeWindow {
                        self.closeOCRWindow()
                    }
                case .backToImagePreview:
                    self.closeOCRWindow()
                    self.presentPostCaptureExperience(for: artifact)
                case .close:
                    self.closeOCRWindow()
                }
            }

            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 920, height: 590),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Lakeshot Interactive OCR Text Capture"
            window.isReleasedWhenClosed = false
            window.center()
            window.contentView = NSHostingView(rootView: studioView)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            self.ocrWindow = window
        }
    }

    public func closeOCRWindow() {
        ocrWindow?.contentView = nil
        ocrWindow?.orderOut(nil)
        ocrWindow?.close()
        ocrWindow = nil
    }

    @discardableResult
    private func copyImage(_ artifact: CapturedArtifact) -> Bool {
        do {
            try exportService.copyImageToClipboard(artifact)
            return true
        } catch {
            report(error, "Could not copy the image to the clipboard.")
            return false
        }
    }

    private func temporaryFile(_ artifact: CapturedArtifact) -> URL? {
        do {
            return try exportService.writeTemporaryDragFile(artifact, format: settings.defaultImageFormat)
        } catch {
            report(error, "Could not prepare the file for dragging or sharing.")
            return nil
        }
    }

    private func report(_ error: Error, _ operation: StaticString) {
        guard !(error is CancellationError) else { return }
        // The reason may contain paths, so unified logging redacts it outside a debugger.
        let reason = error.localizedDescription
        Self.logger.error("\(operation.description, privacy: .public) \(reason, privacy: .private)")
        let message = "\(operation) \(reason)"
        if case LakeshotError.screenPermissionDenied = error {
            openOnboardingWindow()
            return
        }
        presentTransientStatus(message)
        // The menu usually closes before capture. Keep errors visible without taking focus.
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let panel = errorPanel ?? NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSHostingView(rootView: Label(message, systemImage: "exclamationmark.triangle")
            .frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).padding())
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.setFrameTopLeftPoint(NSPoint(
            x: screen.visibleFrame.midX - panel.frame.width / 2, y: screen.visibleFrame.maxY - 16
        ))
        panel.orderFrontRegardless()
        errorPanel = panel
        errorDismissTask?.cancel()
        errorDismissTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.errorPanel?.orderOut(nil)
            self?.errorPanel = nil
        }
    }

    private func startRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled, let self, self.isRecordingVideo else { break }
                self.recordingElapsedSeconds += 1
            }
        }
    }

    private func presentTransientStatus(_ message: String) {
        statusBannerMessage = message
        Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3.5)) } catch { return }
            if self?.statusBannerMessage == message {
                self?.statusBannerMessage = nil
            }
        }
    }
}
