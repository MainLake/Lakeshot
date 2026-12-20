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
    /// Metadata of the captures kept in the on-disk history, newest first. Pixels stay on disk.
    public private(set) var recentCaptures: [CaptureHistoryEntry] = []

    /// Optional callback registered by the AppKit MenuBar agent so popovers close automatically before capturing.
    public var onDismissMenuPopover: (() -> Void)?

    private let captureUseCase: CaptureScreenUseCase
    private let captureEngine: ScreenCaptureEngineProtocol
    private let recordingEngine: ScreenRecordingEngineProtocol
    private let exportService: ClipboardAndExportServiceProtocol
    private let permissionService: PermissionServiceProtocol
    private let settingsRepository: SettingsRepositoryProtocol
    private let historyStore: CaptureHistoryStoreProtocol?
    @ObservationIgnored private var historyRegisteredIDs: Set<UUID> = []
    @ObservationIgnored private var historyWorkTail: Task<Void, Never>?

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
        historyStore: CaptureHistoryStoreProtocol? = nil
    ) {
        self.captureUseCase = captureUseCase
        self.captureEngine = captureEngine
        self.recordingEngine = recordingEngine
        self.exportService = exportService
        self.permissionService = permissionService
        self.settingsRepository = settingsRepository
        self.historyStore = historyStore
        self.settings = settingsRepository.loadSettings()

        let hk = GlobalHotkeyManager { [weak self] action in
            self?.handleGlobalHotkey(action)
        }
        hk.registerDefaultShortcuts()
        self.hotkeyManager = hk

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
            // The annotated version takes the place of its original in the history (no duplicates).
            self.recordCaptureInHistory(editedArtifact, replacing: artifact.id)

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
            try? coordinator.exportService.copyImageToClipboard(artifact)
            coordinator.presentTransientStatus("Copied capture to clipboard")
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
            _ = try? store.add(artifact, replacing: replacedID, limits: limits)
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

    private func presentPostCaptureExperience(for artifact: CapturedArtifact, forceOverlay: Bool = false) {
        recordCaptureInHistory(artifact)
        if !settings.showQuickAccessOverlay && !forceOverlay {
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
