import AnnotationCanvas
import AppKit
import CoreDomain
import Foundation
import LakeshotDesignSystem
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
    private let countdownController = RecordingCountdownController()
    private let toast = ToastController()
    @ObservationIgnored private var recordingAreaFrame: NSPanel?
    private let postRecordingController: PostRecordingExperienceController?
    private var hotkeyManager: GlobalHotkeyManager?
    private var isRecordingHotkey = false

    private var windowPickerWindow: NSWindow?
    private var annotationWindow: NSWindow?
    @ObservationIgnored private var annotationHasEdits = false
    private var ocrWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var recordingTimerTask: Task<Void, Never>?
    @ObservationIgnored private var recordingStopTask: Task<Void, Never>?
    /// Display being recorded; click ripples and the keystroke banner are drawn there.
    @ObservationIgnored private var recordingDisplayID: UInt32?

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
        // The coordinator lives as long as the app, so the observer is never removed.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenConfigurationDidChange() }
        }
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

    /// Lightweight check for the setup window, which polls while macOS System Settings is open.
    public func refreshPermissionStatus() async {
        let hadScreenAccess = permissionStatus.screenCaptureGranted
        permissionStatus = await permissionService.currentStatus()
        if permissionStatus.screenCaptureGranted != hadScreenAccess { await refreshSystemContext() }
    }

    /// macOS may only apply a new Screen Recording permission after the app is reopened.
    public func relaunch() {
        // Free the shortcuts so the new copy can register them.
        hotkeyManager?.unregisterAll()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { [weak self] _, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.unregisteredHotkeyActions = self.hotkeyManager?.register(bindings: self.settings.hotkeys) ?? []
                    self.report(error, "Could not reopen Lakeshot.")
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    public func revealSaveFolder() {
        let url = URL(fileURLWithPath: settings.saveDirectoryPath, isDirectory: true)
        if !NSWorkspace.shared.open(url) { presentNotice("The save folder does not exist. Choose another one in Settings.") }
    }

    // MARK: - Screen Capture Flows

    public func startAreaCapture() {
        presentSelection(failureMessage: "Could not prepare area selection.") { coordinator, result, snapshot in
            coordinator.handleSelectionResult(result, snapshot: snapshot)
        }
    }

    /// Freezes every display and lets the user select on any of them.
    private func presentSelection(
        initialMode: CaptureMode = .area,
        allowedModes: [CaptureMode] = FreezeFrameSelectionController.allModes,
        failureMessage: StaticString,
        onResult: @escaping @MainActor (LakeshotCoordinator, SelectionOverlayResult, FrozenDisplaySnapshot) -> Void
    ) {
        onDismissMenuPopover?()
        // A selection already on screen would be frozen into the new one.
        selectionController.dismiss()
        Task { [weak self] in
            guard let self else { return }
            do {
                // Lets the menu finish closing so it is not part of the frozen image.
                try await Task.sleep(for: .milliseconds(90))
                let snapshots = try await self.captureUseCase.prepareFreezeFrames()
                self.selectionController.present(
                    snapshots: snapshots, initialMode: initialMode, allowedModes: allowedModes
                ) { [weak self] result, snapshot in
                    guard let self else { return }
                    onResult(self, result, snapshot)
                }
            } catch {
                self.report(error, failureMessage)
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

    /// True when "All Displays" makes sense for the current setup.
    public private(set) var hasMultipleDisplays = NSScreen.screens.count > 1

    public func triggerAllDisplaysCapture() {
        onDismissMenuPopover?()
        Task {
            do {
                try await Task.sleep(for: .milliseconds(120))
                let artifact = try await captureUseCase.captureAllDisplays()
                presentPostCaptureExperience(for: artifact)
            } catch {
                report(error, "Could not capture the displays.")
            }
        }
    }

    public func triggerAreaOCRCapture() {
        presentSelection(
            allowedModes: [.area], failureMessage: "Could not prepare text selection."
        ) { coordinator, result, snapshot in
            // IMPORTANT: copyToClipboard = false so the screenshot image NEVER overwrites extracted plain text!
            guard case .area(let rect) = result else { return }
            do {
                let artifact = try coordinator.captureUseCase.cropArea(
                    from: snapshot, selectionRectInPoints: rect, copyToClipboard: false
                )
                coordinator.openInteractiveOCRStudio(for: artifact)
            } catch {
                coordinator.report(error, "Could not crop the text selection.")
            }
        }
    }

    // MARK: - Scrolling Capture Flow

    /// Lets the user pick a region, then stitches what they scroll through it into one tall image.
    public func startScrollingCapture() {
        guard let engine = scrollingCaptureEngine, !isScrollingCaptureActive else { return }
        presentSelection(
            allowedModes: [.area, .singleWindow], failureMessage: "Could not prepare the scrolling capture."
        ) { coordinator, result, snapshot in
            coordinator.beginScrollingCapture(for: result, snapshot: snapshot, engine: engine)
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
            presentNotice("Scrolling Capture works with one area or one window")
            return
        case .cancelled:
            return
        }

        // Selection rects are in points from the display's top-left corner, like ScreenCaptureKit's sourceRect.
        let displayFrame = snapshot.displayFrame
        let region = selectedRect.integral.intersection(CGRect(origin: .zero, size: displayFrame.size))
        guard !region.isNull, region.width >= 40, region.height >= 40 else {
            presentNotice("Select a larger area for Scrolling Capture")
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
            // Keeps the controls away from the menu bar, notch and Dock.
            screenFrame: ScreenPlacement.screen(withID: snapshot.displayID)?.visibleFrame ?? displayFrame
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
                    self.presentNotice(error.localizedDescription)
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
                    self.presentNotice(failureMessage)
                }
            }
        }
    }

    // MARK: - Screen, Area & Multi-Window Recording Flows

    /// The start buttons and shortcuts also stop a recording or cancel its countdown.
    private func canStartRecording() -> Bool {
        if isRecordingVideo { stopActiveRecording() } else if countdownController.isRunning { countdownController.cancel() } else {
            return recordingPhase == .idle
        }
        return false
    }

    public func startFullscreenRecording() {
        guard canStartRecording() else { return }
        onDismissMenuPopover?()
        beginRecordingSession(target: .fullDisplay)
    }

    public func startAreaRecording() {
        guard canStartRecording() else { return }
        presentSelection(failureMessage: "Could not prepare the recording area.") { coordinator, result, snapshot in
            coordinator.beginRecording(for: result, snapshot: snapshot)
        }
    }

    private func beginRecording(for result: SelectionOverlayResult, snapshot: FrozenDisplaySnapshot) {
        switch result {
        case .area(let rect):
            beginRecordingSession(target: .area(rect, displayID: snapshot.displayID))
        case .singleWindow(let windowID):
            beginRecordingSession(target: .singleWindow(windowID))
        case .multipleWindows(let windowIDs):
            beginRecordingSession(
                target: .multipleWindows(
                    windowIDs: windowIDs,
                    layout: .sideBySide,
                    outputMode: settings.recording.multiWindowOutputMode
                )
            )
        case .cancelled:
            break
        }
    }

    public func openWindowRecordingPicker() {
        guard canStartRecording() else { return }
        onDismissMenuPopover?()
        presentWindowStudioPicker(intent: .videoRecording)
    }

    private func beginRecordingSession(target: RecordingTarget) {
        guard recordingPhase.beginStart() else { return }
        let screen: NSScreen?
        var region: CGRect?
        if case .area(let rect, let displayID?) = target {
            screen = ScreenPlacement.screen(withID: displayID)
            region = screen.map { CGRect(x: $0.frame.minX + rect.minX, y: $0.frame.maxY - rect.maxY, width: rect.width, height: rect.height) }
        } else {
            screen = ScreenPlacement.screenUnderPointer()
        }
        recordingDisplayID = screen?.lakeshotDisplayID
        if let region {
            recordingAreaFrame = RegionFrameView.makePanel(around: region, color: LakeshotTheme.recordingRed)
        }
        Task {
            do {
                if settings.recording.showKeystrokeHUD && !permissionStatus.accessibilityGranted {
                    _ = permissionService.requestAccessibilityAccessIfNeeded()
                }
                await prepareMicrophoneForRecording()

                guard await countdownController.run(
                    seconds: settings.recording.countdownSeconds,
                    over: region ?? screen?.visibleFrame ?? ScreenPlacement.activeVisibleFrame
                ) else {
                    recordingPhase = .idle
                    hideRecordingAreaFrame()
                    return
                }

                applyRecordingEffects()
                await recordingEngine.setInterruptionHandler(interruptionHandler)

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
                hideRecordingAreaFrame()
                report(error, "Could not start recording.")
            }
        }
    }

    private func hideRecordingAreaFrame() {
        recordingAreaFrame?.orderOut(nil)
        recordingAreaFrame = nil
    }

    private var interruptionHandler: @Sendable () -> Void {
        { [weak self] in
            Task { @MainActor in self?.recordingWasInterrupted() }
        }
    }

    private func applyRecordingEffects() {
        recordingEffectsController.startEffects(
            enableClickRipples: settings.recording.animateMouseClicks,
            enableKeystrokeHUD: settings.recording.showKeystrokeHUD,
            keystrokePosition: settings.recording.keystrokeHUDPosition,
            displayID: recordingDisplayID
        )
    }

    /// Asks once for the microphone instead of silently recording without voice.
    private func prepareMicrophoneForRecording() async {
        guard settings.recording.captureMicrophone, !permissionStatus.microphoneGranted else { return }
        let granted = await permissionService.requestMicrophoneAccess()
        permissionStatus = await permissionService.currentStatus()
        if !granted {
            presentNotice("Recording without microphone: access is off in System Settings")
        }
    }

    /// macOS ended the capture (display unplugged, sharing stopped from the menu bar): keep what was recorded.
    private func recordingWasInterrupted() {
        guard isRecordingVideo else { return }
        stopActiveRecording()
        presentNotice("Recording stopped: the recorded display or window is no longer available. Your video was saved.")
    }

    public func stopActiveRecording() {
        guard recordingPhase.beginStop() else { return }
        onDismissMenuPopover?()
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
        recordingEffectsController.stopEffects()
        hideRecordingAreaFrame()

        recordingStopTask = Task {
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

    /// True while quitting would lose a recording.
    public var hasUnfinishedRecording: Bool { recordingPhase != .idle }

    /// Closes the video file properly. A movie whose writer never finished cannot be opened.
    public func finishRecordingBeforeTermination() async {
        countdownController.cancel()
        while recordingPhase == .starting {
            try? await Task.sleep(for: .milliseconds(50))
        }
        stopActiveRecording()
        await recordingStopTask?.value
    }

    public func toggleLiveRecordingClickRipples() {
        updateSettings { $0.recording.animateMouseClicks.toggle() }
        refreshLiveRecordingEffects()
    }

    public func toggleLiveRecordingKeystrokeHUD() {
        let enabling = !settings.recording.showKeystrokeHUD
        updateSettings { $0.recording.showKeystrokeHUD = enabling }
        if enabling && !permissionStatus.accessibilityGranted {
            ensureAccessibilityForKeystrokes()
        }
        refreshLiveRecordingEffects()
    }

    private func refreshLiveRecordingEffects() {
        guard isRecordingVideo else { return }
        applyRecordingEffects()
        Task { await recordingEngine.refreshRecordedOverlays() }
    }

    // MARK: - Display Changes

    /// Display connected, disconnected, rearranged or changed resolution.
    private func screenConfigurationDidChange() {
        hasMultipleDisplays = NSScreen.screens.count > 1
        // Frozen images no longer match the desktop.
        selectionController.dismiss()
        quickOverlayController.screenConfigurationDidChange()
        postRecordingController?.screenConfigurationDidChange()
        pinnedManager.screenConfigurationDidChange()
        refreshLiveRecordingEffects()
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

                self.windowPickerWindow = self.showWindow(
                    title: "Lakeshot Window Studio",
                    contentSize: CGSize(width: 920, height: 620),
                    styleMask: [.titled, .closable, .resizable],
                    rootView: pickerView
                )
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
            presentSelection(
                initialMode: .singleWindow, failureMessage: "Could not prepare window selection."
            ) { coordinator, result, snapshot in
                if case .videoRecording = intent {
                    coordinator.beginRecording(for: result, snapshot: snapshot)
                } else {
                    coordinator.handleSelectionResult(result, snapshot: snapshot)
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
        if hasUnsavedAnnotations {
            confirmDiscardingAnnotations { [weak self] discard in
                if discard { self?.openAnnotationStudio(for: artifact) } else { self?.presentPreviewCard(for: artifact) }
            }
            return
        }
        closeAnnotationWindow()

        let exportService = self.exportService
        let studioView = AnnotationStudioView(
            artifact: artifact,
            sensitiveRegionScanner: { image in try await exportService.locateSensitiveRegions(in: image) },
            onEditedChange: { [weak self] edited in
                self?.annotationHasEdits = edited
                self?.annotationWindow?.isDocumentEdited = edited
            }
        ) { [weak self] editedArtifact, action in
            guard let self else { return }
            self.closeAnnotationWindow()
            // The annotated version takes the place of its original in the history (no duplicates).
            self.recordCaptureInHistory(editedArtifact, replacing: artifact.id)

            switch action {
            case .returnToPreviewMenu:
                self.copyImage(editedArtifact)
                self.presentPreviewCard(for: editedArtifact)
            case .pinToScreen:
                self.pinArtifactWithFullActions(editedArtifact)
            case .copyAndClose:
                if self.copyImage(editedArtifact) {
                    self.confirm("Copied to clipboard")
                }
            case .saveToDisk:
                self.saveArtifactToConfiguredFolder(editedArtifact, reveal: true)
            case .shareAirDrop:
                if let url = self.temporaryFile(editedArtifact) {
                    MacSharingBridge.shareViaAirDrop(fileURL: url)
                }
            }
        }

        annotationWindow = showWindow(
            title: "Lakeshot Annotation Studio",
            contentSize: CGSize(width: 1000, height: 670),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            rootView: studioView
        )
    }

    /// Creates a window that fits the display the user is on and releases its contents when closed.
    private func showWindow(
        title: String,
        contentSize: CGSize,
        styleMask: NSWindow.StyleMask,
        rootView: some View
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: contentSize),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: rootView)
        ScreenPlacement.place(window, preferredContentSize: contentSize)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return window
    }

    public var hasUnsavedAnnotations: Bool { annotationWindow != nil && annotationHasEdits }

    /// Asks on the editor window. The answer is true when the edits may be thrown away; the editor is then closed.
    public func confirmDiscardingAnnotations(_ completion: @escaping @MainActor (Bool) -> Void) {
        guard hasUnsavedAnnotations, let window = annotationWindow else { return completion(true) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // The question is already on screen.
        guard window.attachedSheet == nil else { return completion(false) }
        let alert = NSAlert()
        alert.messageText = "Discard your annotations?"
        alert.informativeText = "The original capture is kept in Recent if history is on. Your annotations will be lost."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            let discard = response == .alertSecondButtonReturn
            if discard { self?.closeAnnotationWindow() }
            completion(discard)
        }
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === annotationWindow, hasUnsavedAnnotations else { return true }
        confirmDiscardingAnnotations { _ in }
        return false
    }

    public func closeAnnotationWindow() {
        annotationHasEdits = false
        annotationWindow?.contentView = nil
        annotationWindow?.orderOut(nil)
        annotationWindow?.close()
        annotationWindow = nil
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        window.delegate = nil
        window.contentView = nil
        if window === settingsWindow { settingsWindow = nil }
        if window === onboardingWindow { onboardingWindow = nil }
        if window === annotationWindow {
            annotationWindow = nil
            annotationHasEdits = false
        }
        if window === ocrWindow { ocrWindow = nil }
        if window === windowPickerWindow { windowPickerWindow = nil }
    }

    @objc public func openSettingsWindow() {
        onDismissMenuPopover?()
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        settingsWindow = showWindow(
            title: "Lakeshot Settings",
            contentSize: CGSize(width: 640, height: 520),
            styleMask: [.titled, .closable, .resizable],
            rootView: LakeshotSettingsView(coordinator: self)
        )
    }

    public func openOnboardingWindow() {
        onDismissMenuPopover?()
        if let existing = onboardingWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        onboardingWindow = showWindow(
            title: "Welcome to Lakeshot",
            contentSize: CGSize(width: 540, height: 400),
            styleMask: [.titled, .closable],
            rootView: OnboardingView(coordinator: self) { [weak self] in
                self?.onboardingWindow?.close()
            }
        )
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
            coordinator.presentPreviewCard(for: artifact)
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
                self.presentNotice("That capture is no longer available")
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
        case .captureText:
            triggerAreaOCRCapture()
        case .captureScrolling:
            startScrollingCapture()
        case .recordArea:
            startAreaRecording()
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
                self.presentPreviewCard(for: pinnedArtifact)
            }
        }
    }

    /// What happens right after a new capture, following the user's settings.
    private func presentPostCaptureExperience(for artifact: CapturedArtifact) {
        if settings.playCaptureSound {
            Self.captureSound?.stop()
            Self.captureSound?.play()
        }
        guard settings.showQuickAccessOverlay else {
            recordCaptureInHistory(artifact)
            saveArtifactToConfiguredFolder(artifact, reveal: false)
            return
        }
        presentPreviewCard(for: artifact)
    }

    /// The sound macOS plays for its own screenshots.
    private static let captureSound = NSSound(
        contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
        byReference: true
    )

    func presentPreviewCard(for artifact: CapturedArtifact) {
        recordCaptureInHistory(artifact)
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
            confirm("Saved \(savedURL.lastPathComponent) in \(dirURL.lastPathComponent)")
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
            let waitNotice = Task { [weak self] in
                try await Task.sleep(for: .milliseconds(700))
                self?.toast.show("Reading text…", style: .progress)
            }
            do {
                blocks = try await self.exportService.recognizeTextBlocksOffline(in: artifact.image)
                waitNotice.cancel()
                self.toast.dismiss()
            } catch {
                waitNotice.cancel()
                self.toast.dismiss()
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
                        self.confirm("Text copied to clipboard")
                    }
                case .backToImagePreview:
                    self.closeOCRWindow()
                    self.presentPreviewCard(for: artifact)
                case .close:
                    self.closeOCRWindow()
                }
            }

            self.ocrWindow = self.showWindow(
                title: "Lakeshot Text Capture",
                contentSize: CGSize(width: 920, height: 590),
                styleMask: [.titled, .closable, .resizable],
                rootView: studioView
            )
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
        presentNotice(message)
    }

    /// Message visible on screen and in the menu, for events the user did not trigger or that failed.
    private func presentNotice(_ message: String) {
        presentTransientStatus(message)
        toast.show(message, style: .warning)
    }

    /// Confirms something that leaves no other trace on screen.
    private func confirm(_ message: String) {
        presentTransientStatus(message)
        toast.show(message, style: .success)
    }

    private func startRecordingTimer() {
        recordingTimerTask?.cancel()
        // Measured against the clock: counting one-second sleeps falls behind during long recordings.
        let clock = ContinuousClock()
        let start = clock.now
        recordingTimerTask = Task { @MainActor [weak self] in
            var tick = 1
            while !Task.isCancelled {
                do { try await clock.sleep(until: start + .seconds(tick)) } catch { return }
                guard !Task.isCancelled, let self, self.isRecordingVideo else { break }
                let elapsed = Int((clock.now - start) / .seconds(1))
                self.recordingElapsedSeconds = elapsed
                tick = elapsed + 1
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
