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
    /// Actions whose saved shortcut macOS refused to register (combination already taken).
    public private(set) var unregisteredHotkeyActions: Set<GlobalHotkeyAction> = []
    /// Real "Open at Login" state reported by macOS.
    public private(set) var loginItemState: LoginItemState = .disabled
    public private(set) var loginItemErrorMessage: String?

    /// Optional callback registered by the AppKit MenuBar agent so popovers close automatically before capturing.
    public var onDismissMenuPopover: (() -> Void)?

    private let captureUseCase: CaptureScreenUseCase
    private let captureEngine: ScreenCaptureEngineProtocol
    private let recordingEngine: ScreenRecordingEngineProtocol
    private let exportService: ClipboardAndExportServiceProtocol
    private let permissionService: PermissionServiceProtocol
    private let settingsRepository: SettingsRepositoryProtocol
    private let loginItemService: LoginItemServiceProtocol

    private let selectionController = FreezeFrameSelectionController()
    private let quickOverlayController = QuickAccessOverlayController()
    private let pinnedManager = PinnedScreenshotManager()
    private let recordingEffectsController = RecordingVisualEffectsController()
    private var hotkeyManager: GlobalHotkeyManager?
    private var isRecordingHotkey = false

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
        loginItemService: LoginItemServiceProtocol = MacLoginItemService()
    ) {
        self.captureUseCase = captureUseCase
        self.captureEngine = captureEngine
        self.recordingEngine = recordingEngine
        self.exportService = exportService
        self.permissionService = permissionService
        self.settingsRepository = settingsRepository
        self.loginItemService = loginItemService
        self.settings = settingsRepository.loadSettings()

        let hk = GlobalHotkeyManager { [weak self] action in
            self?.handleGlobalHotkey(action)
        }
        self.unregisteredHotkeyActions = hk.register(bindings: settings.hotkeys)
        self.hotkeyManager = hk
        refreshLoginItemState()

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

    // MARK: - Global Shortcuts & Login Item

    /// Shortcut currently assigned to `action`, with the key legend of the active keyboard layout.
    public func shortcutLabel(for action: GlobalHotkeyAction) -> String {
        KeyboardLayoutKeyNames.displayLabel(for: settings.hotkeys.combination(for: action))
    }

    /// Validates, registers and persists a new shortcut. Returns nil on success; on failure the previous shortcut stays active.
    @discardableResult
    public func setHotkey(_ combination: KeyCombination, for action: GlobalHotkeyAction) -> HotkeyUpdateError? {
        endHotkeyRecording()
        guard combination.isValidGlobalShortcut else { return .missingModifier }
        if let other = settings.hotkeys.action(using: combination, excluding: action) {
            return .usedByAnotherAction(other)
        }
        if GlobalHotkeyManager.isReservedBySystem(combination) {
            return .reservedBySystem
        }

        let previous = settings.hotkeys.combination(for: action)
        guard let hotkeyManager, hotkeyManager.register(combination, for: action) else {
            if let hotkeyManager, !hotkeyManager.register(previous, for: action) {
                unregisteredHotkeyActions.insert(action)
            }
            return .registrationFailed
        }
        unregisteredHotkeyActions.remove(action)
        updateSettings { $0.hotkeys.set(combination, for: action) }
        return nil
    }

    @discardableResult
    public func resetHotkey(for action: GlobalHotkeyAction) -> HotkeyUpdateError? {
        setHotkey(action.defaultCombination, for: action)
    }

    /// Suspends every global shortcut so the recorder can see combinations that are currently assigned.
    public func beginHotkeyRecording() {
        isRecordingHotkey = true
        hotkeyManager?.unregisterAll()
    }

    public func endHotkeyRecording() {
        guard isRecordingHotkey else { return }
        isRecordingHotkey = false
        unregisteredHotkeyActions = hotkeyManager?.register(bindings: settings.hotkeys) ?? []
    }

    public func refreshLoginItemState() {
        loginItemState = loginItemService.currentState()
        let isOn = loginItemState == .enabled || loginItemState == .requiresApproval
        if settings.launchAtLogin != isOn {
            updateSettings { $0.launchAtLogin = isOn }
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try loginItemService.setEnabled(enabled)
            loginItemErrorMessage = nil
        } catch {
            loginItemErrorMessage = error.localizedDescription
        }
        refreshLoginItemState()
    }

    public func openLoginItemsSystemSettings() {
        MacLoginItemService.openLoginItemsSystemSettings()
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
            try? await Task.sleep(for: .milliseconds(90))
            do {
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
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

    /// Opens the Visual Window Studio Picker (works effortlessly even when a full-screen app covers other windows!).
    public func openWindowCapturePicker(allowMultipleByDefault: Bool) {
        onDismissMenuPopover?()
        presentWindowStudioPicker(intent: .screenshot(allowMultiple: allowMultipleByDefault))
    }

    public func triggerFullscreenCapture() {
        onDismissMenuPopover?()
        Task {
            do {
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
        onDismissMenuPopover?()
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(90))
            do {
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
                    guard let self else { return }
                    // IMPORTANT: copyToClipboard = false so the screenshot image NEVER overwrites extracted plain text!
                    if case .area(let rect) = result,
                       let artifact = try? self.captureUseCase.cropArea(
                           from: snapshot,
                           selectionRectInPoints: rect,
                           copyToClipboard: false
                       ) {
                        self.openInteractiveOCRStudio(for: artifact)
                    }
                }
            } catch LakeshotError.screenPermissionDenied {
                self.openOnboardingWindow()
            } catch {
                self.presentTransientStatus(error.localizedDescription)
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
            try? await Task.sleep(for: .milliseconds(90))
            do {
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .area(let rect):
                        self.beginRecordingSession(target: .area(rect))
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
                self.openOnboardingWindow()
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
            } catch LakeshotError.screenPermissionDenied {
                recordingEffectsController.stopEffects()
                openOnboardingWindow()
            } catch {
                recordingEffectsController.stopEffects()
                presentTransientStatus(error.localizedDescription)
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
                presentTransientStatus(error.localizedDescription)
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
                        (try? await self?.captureUseCase.listOpenWindowsWithThumbnails()) ?? []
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
            } catch LakeshotError.screenPermissionDenied {
                self.openOnboardingWindow()
            } catch {
                self.presentTransientStatus(error.localizedDescription)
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
                if let snapshot = try? await self.captureUseCase.prepareFreezeFrame() {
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
                }
            }

        case .captureSingleWindow(let windowID):
            Task {
                if let artifact = try? await captureUseCase.captureSingleWindow(windowID: windowID) {
                    presentPostCaptureExperience(for: artifact)
                }
            }

        case .captureMultipleWindows(let windowIDs, let layout):
            Task {
                if let artifact = try? await captureUseCase.captureMultipleWindows(windowIDs: windowIDs, layout: layout) {
                    presentPostCaptureExperience(for: artifact)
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
                try? self.exportService.copyImageToClipboard(editedArtifact)
                self.presentPostCaptureExperience(for: editedArtifact)
            case .pinToScreen:
                self.pinArtifactWithFullActions(editedArtifact)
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
                if let artifact = try? await captureUseCase.captureMultipleWindows(windowIDs: windowIDs, layout: .sideBySide) {
                    presentPostCaptureExperience(for: artifact)
                }
            }
        }
    }

    private func pinArtifactWithFullActions(_ artifact: CapturedArtifact) {
        pinnedManager.pin(artifact: artifact) { [weak self] pinnedArtifact, action in
            guard let self else { return }
            switch action {
            case .copy:
                try? self.exportService.copyImageToClipboard(pinnedArtifact)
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

        let tempDragURL = try? exportService.writeTemporaryDragFile(artifact, format: settings.defaultImageFormat)
        quickOverlayController.present(
            artifact: artifact,
            dragFileURL: tempDragURL,
            corner: settings.previewCorner,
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
                self.pinArtifactWithFullActions(artifact)
            case .ocr:
                self.quickOverlayController.dismiss()
                self.openInteractiveOCRStudio(for: artifact)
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

    public func openInteractiveOCRStudio(for artifact: CapturedArtifact) {
        closeOCRWindow()
        Task { [weak self] in
            guard let self else { return }
            let blocks = (try? await self.exportService.recognizeTextBlocksOffline(in: artifact.image)) ?? []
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
