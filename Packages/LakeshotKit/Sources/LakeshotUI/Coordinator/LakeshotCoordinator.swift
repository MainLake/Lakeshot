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
public final class LakeshotCoordinator: NSObject, NSWindowDelegate {
    public private(set) var settings: LakeshotSettings
    public private(set) var permissionStatus = PermissionStatus(screenCaptureGranted: false, microphoneGranted: false)
    public private(set) var availableMicrophones: [AudioInputDevice] = []
    public private(set) var runningApplications: [CapturableApplication] = []
    private var recordingPhase = RecordingPhase.idle
    public var isRecordingVideo: Bool { recordingPhase == .recording }
    public private(set) var recordingElapsedSeconds = 0
    public private(set) var statusBannerMessage: String?
    public private(set) var isScrollingCaptureActive = false
    /// Metadata of the captures kept in the on-disk history, newest first. Pixels stay on disk.
    public private(set) var recentCaptures: [CaptureHistoryEntry] = []
    /// Actions whose saved shortcut macOS refused to register (combination already taken).
    public private(set) var unregisteredHotkeyActions: Set<GlobalHotkeyAction> = []
    /// Real "Open at Login" state reported by macOS.
    public private(set) var loginItemState: LoginItemState = .disabled
    public private(set) var loginItemErrorMessage: String?

    /// Optional callback registered by the AppKit MenuBar agent so popovers close automatically before capturing.
    public var onDismissMenuPopover: (() -> Void)?

    nonisolated private static let logger = Logger(subsystem: "com.mainlake.lakeshot", category: "Coordinator")
    private var errorPanel: NSPanel?
    private var errorDismissTask: Task<Void, Never>?
    private var captureUseCase: CaptureScreenUseCase
    private let captureEngine: ScreenCaptureEngineProtocol
    private let recordingEngine: ScreenRecordingEngineProtocol
    private let exportService: ClipboardAndExportServiceProtocol
    private let permissionService: PermissionServiceProtocol
    private let settingsRepository: SettingsRepositoryProtocol
    private let scrollingCaptureEngine: ScrollingCaptureEngineProtocol?
    private let historyStore: CaptureHistoryStoreProtocol?
    @ObservationIgnored private var historyRegisteredIDs: Set<UUID> = []
    @ObservationIgnored private var historyWorkTail: Task<Void, Never>?
    private let loginItemService: LoginItemServiceProtocol

    private let scrollingOverlayController = ScrollingCaptureOverlayController()
    private let selectionController = FreezeFrameSelectionController()
    private let quickOverlayController = QuickAccessOverlayController()
    private let pinnedManager = PinnedScreenshotManager()
    private let recordingEffectsController = RecordingVisualEffectsController()
    private let postRecordingController: PostRecordingExperienceController?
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
        scrollingCaptureEngine: ScrollingCaptureEngineProtocol? = nil,
        videoPostProcessor: VideoPostProcessingServiceProtocol? = nil,
        historyStore: CaptureHistoryStoreProtocol? = nil,
        loginItemService: LoginItemServiceProtocol = MacLoginItemService(),
        startSystemIntegration: Bool = true
    ) {
        self.captureUseCase = captureUseCase
        self.captureEngine = captureEngine
        self.recordingEngine = recordingEngine
        self.exportService = exportService
        self.permissionService = permissionService
        self.settingsRepository = settingsRepository
        self.scrollingCaptureEngine = scrollingCaptureEngine
        self.historyStore = historyStore
        self.loginItemService = loginItemService
        self.settings = settingsRepository.loadSettings()
        self.postRecordingController = videoPostProcessor.map { PostRecordingExperienceController(service: $0) }
        super.init()

        self.captureUseCase.onAutomaticCopyFailure = { [weak self] error in
            Task { @MainActor in self?.report(error, "Could not copy the capture automatically.") }
        }

        guard startSystemIntegration else { return }
        let hk = GlobalHotkeyManager { [weak self] action in
            self?.handleGlobalHotkey(action)
        }
        self.unregisteredHotkeyActions = hk.register(bindings: settings.hotkeys)
        self.hotkeyManager = hk
        refreshLoginItemState()

        applyCaptureHistoryLimits()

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

    // MARK: - Scrolling Capture Flow

    /// Lets the user pick a region, then stitches what they scroll through it into one tall image.
    public func startScrollingCapture() {
        onDismissMenuPopover?()
        guard let engine = scrollingCaptureEngine, !isScrollingCaptureActive else { return }
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(90))
            do {
                let snapshot = try await self.captureUseCase.prepareFreezeFrame()
                self.selectionController.present(snapshot: snapshot, initialMode: .area) { [weak self] result in
                    self?.beginScrollingCapture(for: result, snapshot: snapshot, engine: engine)
                }
            } catch LakeshotError.screenPermissionDenied {
                self.openOnboardingWindow()
            } catch {
                self.presentTransientStatus(error.localizedDescription)
            }
        }
    }

    private func beginScrollingCapture(
        for result: SelectionOverlayResult,
        snapshot: FrozenDisplaySnapshot,
        engine: ScrollingCaptureEngineProtocol
    ) {
        let selectedRect: CGRect
        switch result {
        case .area(let rect):
            selectedRect = rect
        case .singleWindow(let windowID):
            guard let window = snapshot.visibleWindows.first(where: { $0.id == windowID }) else { return }
            selectedRect = window.frame
        case .multipleWindows:
            presentTransientStatus("Scrolling Capture works with one area or one window")
            return
        case .cancelled:
            return
        }

        // Selection rects are in points from the display's top-left corner, like ScreenCaptureKit's sourceRect.
        let displayFrame = snapshot.displayFrame
        let region = selectedRect.integral.intersection(CGRect(origin: .zero, size: displayFrame.size))
        guard !region.isNull, region.width >= 40, region.height >= 40 else {
            presentTransientStatus("Select a larger area for Scrolling Capture")
            return
        }

        // Give focus back to the app being captured so keyboard scrolling keeps working there.
        if let previousApp = NSWorkspace.shared.menuBarOwningApplication, previousApp != .current {
            previousApp.activate()
        }

        isScrollingCaptureActive = true
        scrollingOverlayController.present(
            regionInScreen: CGRect(
                x: displayFrame.minX + region.minX,
                y: displayFrame.maxY - region.maxY,
                width: region.width,
                height: region.height
            ),
            screenFrame: displayFrame
        ) { [weak self] action in
            self?.endScrollingCapture(action, engine: engine)
        }

        let request = ScrollingCaptureRequest(
            displayID: snapshot.displayID,
            regionInDisplayPoints: region,
            scaleFactor: snapshot.scaleFactor
        )
        let overlay = scrollingOverlayController
        Task { [weak self] in
            do {
                try await engine.startScrollingCapture(request) { progress in
                    Task { @MainActor in
                        overlay.update(progress)
                    }
                }
            } catch {
                guard let self else { return }
                self.scrollingOverlayController.dismiss()
                self.isScrollingCaptureActive = false
                if case LakeshotError.screenPermissionDenied = error {
                    self.openOnboardingWindow()
                } else {
                    self.presentTransientStatus(error.localizedDescription)
                }
            }
        }
    }

    private func endScrollingCapture(_ action: ScrollingCaptureOverlayAction, engine: ScrollingCaptureEngineProtocol) {
        guard isScrollingCaptureActive else { return }
        switch action {
        case .cancel:
            scrollingOverlayController.dismiss()
            isScrollingCaptureActive = false
            Task { await engine.cancelScrollingCapture() }
        case .done:
            scrollingOverlayController.showFinishing()
            Task { [weak self] in
                let artifact: CapturedArtifact?
                let failureMessage: String?
                do {
                    artifact = try await engine.finishScrollingCapture()
                    failureMessage = nil
                } catch {
                    artifact = nil
                    failureMessage = error.localizedDescription
                }
                guard let self else { return }
                self.scrollingOverlayController.dismiss()
                self.isScrollingCaptureActive = false
                if let artifact {
                    if self.settings.copyToClipboardAutomatically {
                        self.copyImage(artifact)
                    }
                    self.presentPostCaptureExperience(for: artifact)
                } else if let failureMessage {
                    self.presentTransientStatus(failureMessage)
                }
            }
        }
    }

    // MARK: - Screen, Area & Multi-Window Recording Flows

    public func startFullscreenRecording() {
        if isRecordingVideo {
            stopActiveRecording()
            return
        }
        guard recordingPhase == .idle else { return }
        onDismissMenuPopover?()
        beginRecordingSession(target: .fullDisplay)
    }

    public func startAreaRecording() {
        if isRecordingVideo {
            stopActiveRecording()
            return
        }
        guard recordingPhase == .idle else { return }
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
        guard recordingPhase == .idle else { return }
        onDismissMenuPopover?()
        presentWindowStudioPicker(intent: .videoRecording)
    }

    private func beginRecordingSession(target: RecordingTarget) {
        guard recordingPhase.beginStart() else { return }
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

                recordingPhase = .recording
                recordingElapsedSeconds = 0
                startRecordingTimer()
            } catch {
                recordingPhase = .idle
                recordingEffectsController.stopEffects()
                report(error, "Could not start recording.")
            }
        }
    }

    public func stopActiveRecording() {
        guard recordingPhase.beginStop() else { return }
        onDismissMenuPopover?()
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
        recordingEffectsController.stopEffects()

        Task {
            do {
                let savedURLs = try await recordingEngine.stopRecording()
                recordingPhase = .idle
                if savedURLs.count == 1,
                   let recordingURL = savedURLs.first,
                   let postRecordingController,
                   settings.showQuickAccessOverlay {
                    // Single file: floating recording card (Reveal in Finder, Copy file, Trim, Export GIF).
                    presentTransientStatus("Saved recording: \(recordingURL.lastPathComponent)")
                    postRecordingController.presentCard(
                        for: recordingURL,
                        corner: settings.previewCorner,
                        durationSeconds: settings.quickOverlayDurationSeconds
                    )
                } else if let firstURL = savedURLs.first {
                    if savedURLs.count > 1 {
                        presentTransientStatus("Saved \(savedURLs.count) video files in Finder")
                    } else {
                        presentTransientStatus("Saved recording: \(firstURL.lastPathComponent)")
                    }
                    NSWorkspace.shared.activateFileViewerSelecting(savedURLs)
                }
            } catch {
                recordingPhase = .idle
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

        let exportService = self.exportService
        let studioView = AnnotationStudioView(
            artifact: artifact,
            sensitiveRegionScanner: { image in try await exportService.locateSensitiveRegions(in: image) }
        ) { [weak self] editedArtifact, action in
            guard let self else { return }
            self.closeAnnotationWindow()
            // The annotated version takes the place of its original in the history (no duplicates).
            self.recordCaptureInHistory(editedArtifact, replacing: artifact.id)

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

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === settingsWindow || window === onboardingWindow else { return }
        window.delegate = nil
        window.contentView = nil
        if window === settingsWindow { settingsWindow = nil }
        if window === onboardingWindow { onboardingWindow = nil }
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
        settingsWindow = window
        window.delegate = self
        window.title = "Lakeshot Settings"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(rootView: LakeshotSettingsView(coordinator: self))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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
        onboardingWindow = window
        window.delegate = self
        window.title = "Welcome to Lakeshot"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(
            rootView: OnboardingView(coordinator: self) { [weak window] in
                window?.close()
            }
        )
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Capture History
    //
    // Every new capture that reaches the post-capture flow is written to the history store.
    // A capture is registered once per id, so re-presenting the same artifact (back from OCR,
    // from a pin, or reopened from the menu) never duplicates it. When a capture comes back
    // from the Annotation Studio, the annotated version REPLACES its original entry.

    /// Reopens the floating preview card (with all its actions) for a capture from the history.
    public func reopenRecentCapture(_ entry: CaptureHistoryEntry) {
        onDismissMenuPopover?()
        withRecentArtifact(entry) { coordinator, artifact in
            coordinator.presentPostCaptureExperience(for: artifact, forceOverlay: true)
        }
    }

    public func copyRecentCapture(_ entry: CaptureHistoryEntry) {
        withRecentArtifact(entry) { coordinator, artifact in
            if coordinator.copyImage(artifact) {
                coordinator.presentTransientStatus("Copied capture to clipboard")
            }
        }
    }

    public func saveRecentCapture(_ entry: CaptureHistoryEntry) {
        onDismissMenuPopover?()
        withRecentArtifact(entry) { coordinator, artifact in
            coordinator.saveArtifactToConfiguredFolder(artifact, reveal: true)
        }
    }

    public func editRecentCapture(_ entry: CaptureHistoryEntry) {
        onDismissMenuPopover?()
        withRecentArtifact(entry) { coordinator, artifact in
            coordinator.openAnnotationStudio(for: artifact)
        }
    }

    public func deleteRecentCapture(_ entry: CaptureHistoryEntry) {
        recentCaptures.removeAll { $0.id == entry.id }
        enqueueHistoryWork { $0.remove(id: entry.id) }
    }

    public func clearCaptureHistory() {
        recentCaptures = []
        enqueueHistoryWork { $0.removeAll() }
    }

    /// Prunes the history to the limits in Settings. Runs at launch and whenever the limits change.
    public func applyCaptureHistoryLimits() {
        let limits = settings.captureHistoryLimits
        enqueueHistoryWork { $0.prune(limits: limits) }
    }

    /// Thumbnail file for lazy loading by the menu; nothing is decoded here.
    public func recentCaptureThumbnailURL(for entry: CaptureHistoryEntry) -> URL? {
        historyStore?.thumbnailFileURL(id: entry.id)
    }

    private func recordCaptureInHistory(_ artifact: CapturedArtifact, replacing replacedID: UUID? = nil) {
        guard historyStore != nil, settings.captureHistoryEnabled else { return }
        guard historyRegisteredIDs.insert(artifact.id).inserted else { return }
        let limits = settings.captureHistoryLimits
        enqueueHistoryWork { store in
            do {
                _ = try store.add(artifact, replacing: replacedID, limits: limits)
            } catch {
                Self.logger.error("Could not store capture in history: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    /// Runs store work off the main actor, strictly in order, then publishes the resulting entries.
    private func enqueueHistoryWork(_ work: @escaping @Sendable (CaptureHistoryStoreProtocol) -> Void) {
        guard let historyStore else { return }
        let previous = historyWorkTail
        historyWorkTail = Task { [weak self] in
            await previous?.value
            let entries = await Task.detached(priority: .utility) {
                work(historyStore)
                return historyStore.entries()
            }.value
            guard let self else { return }
            self.historyRegisteredIDs.formUnion(entries.map(\.id))
            self.recentCaptures = entries
        }
    }

    private func withRecentArtifact(
        _ entry: CaptureHistoryEntry,
        perform: @escaping @MainActor (LakeshotCoordinator, CapturedArtifact) -> Void
    ) {
        guard let historyStore else { return }
        Task { [weak self] in
            let artifact = await Task.detached(priority: .userInitiated) {
                historyStore.loadArtifact(id: entry.id)
            }.value
            guard let self else { return }
            guard let artifact else {
                self.presentTransientStatus("That capture is no longer available")
                self.deleteRecentCapture(entry)
                return
            }
            perform(self, artifact)
        }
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

    private func presentPostCaptureExperience(for artifact: CapturedArtifact, forceOverlay: Bool = false) {
        recordCaptureInHistory(artifact)
        if !settings.showQuickAccessOverlay && !forceOverlay {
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
