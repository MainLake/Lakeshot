import Carbon
import CoreDomain
import CoreGraphics
import Foundation
@testable import LakeshotUI
import MacSystemBridge
import SwiftUI
import Testing

@Suite("Custom Global Shortcuts & Open at Login")
struct HotkeyAndLoginItemTests {
    // MARK: - Defaults

    @Test("Factory shortcuts are ⌃⇧ plus 4 / 5 / 3 / R / T / S / E and match Carbon key codes")
    func factoryDefaults() {
        let expected: [GlobalHotkeyAction: (label: String, keyCode: Int)] = [
            .captureArea: ("⌃⇧4", kVK_ANSI_4),
            .captureWindow: ("⌃⇧5", kVK_ANSI_5),
            .captureFullscreen: ("⌃⇧3", kVK_ANSI_3),
            .toggleRecording: ("⌃⇧R", kVK_ANSI_R),
            .captureText: ("⌃⇧T", kVK_ANSI_T),
            .captureScrolling: ("⌃⇧S", kVK_ANSI_S),
            .recordArea: ("⌃⇧E", kVK_ANSI_E)
        ]
        #expect(expected.count == GlobalHotkeyAction.allCases.count)

        let settings = LakeshotSettings()
        for (action, want) in expected {
            let combination = settings.hotkeys.combination(for: action)
            #expect(combination == action.defaultCombination)
            #expect(combination.keyCode == UInt32(want.keyCode))
            #expect(combination.modifiers == [.control, .shift])
            #expect(combination.displayLabel == want.label)
            #expect(action.shortcutLabel == want.label)
            #expect(settings.hotkeys.isDefault(action))
        }
        #expect(settings.hotkeys.overrides.isEmpty)
        #expect(settings.launchAtLogin == false)
    }

    @Test("Modifier masks are the Carbon masks RegisterEventHotKey expects")
    func modifierMasksMatchCarbon() {
        #expect(HotkeyModifiers.command.rawValue == UInt32(cmdKey))
        #expect(HotkeyModifiers.shift.rawValue == UInt32(shiftKey))
        #expect(HotkeyModifiers.option.rawValue == UInt32(optionKey))
        #expect(HotkeyModifiers.control.rawValue == UInt32(controlKey))
    }

    // MARK: - Label formatting

    @Test("Shortcut labels list modifiers in macOS order ⌃⌥⇧⌘ followed by the key name")
    func labelFormatting() {
        #expect(KeyCombination(keyCode: UInt32(kVK_ANSI_A), modifiers: [.command, .shift, .option, .control]).displayLabel == "⌃⌥⇧⌘A")
        #expect(KeyCombination(keyCode: UInt32(kVK_ANSI_S), modifiers: [.command, .shift]).displayLabel == "⇧⌘S")
        #expect(KeyCombination(keyCode: UInt32(kVK_Space), modifiers: [.option]).displayLabel == "⌥Space")
        #expect(KeyCombination(keyCode: UInt32(kVK_F5), modifiers: [.control]).displayLabel == "⌃F5")
        #expect(KeyCombination(keyCode: UInt32(kVK_LeftArrow), modifiers: [.control, .command]).displayLabel == "⌃⌘←")
        #expect(KeyCombination(keyCode: UInt32(kVK_Return), modifiers: [.command]).displayLabel == "⌘↩")
        #expect(KeyCombination(keyCode: UInt32(kVK_ANSI_Comma), modifiers: [.command]).displayLabel == "⌘,")
        #expect(KeyCombination(keyCode: 999, modifiers: [.command]).displayLabel == "⌘Key 999")
        #expect(KeyCombination(keyCode: UInt32(kVK_ANSI_Semicolon), modifiers: [.control]).displayLabel(keyName: "Ñ") == "⌃Ñ")
    }

    @Test("Every letter and digit key code maps to its own legend")
    func letterAndDigitKeyNames() {
        let keys: [(Int, String)] = [
            (kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"),
            (kVK_ANSI_F, "F"), (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"),
            (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"), (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"),
            (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"), (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"),
            (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"), (kVK_ANSI_Y, "Y"),
            (kVK_ANSI_Z, "Z"),
            (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"), (kVK_ANSI_4, "4"),
            (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"),
            (kVK_F1, "F1"), (kVK_F12, "F12"), (kVK_F19, "F19"), (kVK_Escape, "⎋"), (kVK_Delete, "⌫"), (kVK_Tab, "⇥")
        ]
        for (code, name) in keys {
            #expect(KeyCombination.keyName(forKeyCode: UInt32(code)) == name)
        }
        #expect(KeyCombination.hasFixedKeyName(UInt32(kVK_F5)))
        #expect(!KeyCombination.hasFixedKeyName(UInt32(kVK_ANSI_A)))
    }

    @Test("A global shortcut needs ⌃, ⌥ or ⌘; a bare key or Shift+key is rejected")
    func modifierValidation() {
        let key = UInt32(kVK_ANSI_K)
        #expect(!KeyCombination(keyCode: key, modifiers: []).isValidGlobalShortcut)
        #expect(!KeyCombination(keyCode: key, modifiers: [.shift]).isValidGlobalShortcut)
        #expect(KeyCombination(keyCode: key, modifiers: [.control]).isValidGlobalShortcut)
        #expect(KeyCombination(keyCode: key, modifiers: [.option, .shift]).isValidGlobalShortcut)
        #expect(KeyCombination(keyCode: key, modifiers: [.command]).isValidGlobalShortcut)
        // Unknown bits (caps lock, fn…) never leak into a stored combination.
        #expect(KeyCombination(keyCode: key, modifiers: HotkeyModifiers(rawValue: UInt32(alphaLock | cmdKey))).modifiers == [.command])
    }

    // MARK: - Persistence

    @Test("Settings round-trip through JSON with custom shortcuts and the login flag")
    func settingsCodableRoundTrip() throws {
        var settings = LakeshotSettings(launchAtLogin: true)
        let custom = KeyCombination(keyCode: UInt32(kVK_ANSI_A), modifiers: [.command, .option])
        settings.hotkeys.set(custom, for: .captureArea)

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(LakeshotSettings.self, from: data)

        #expect(decoded == settings)
        #expect(decoded.launchAtLogin)
        #expect(decoded.hotkeys.combination(for: .captureArea) == custom)
        #expect(decoded.hotkeys.combination(for: .toggleRecording) == GlobalHotkeyAction.toggleRecording.defaultCombination)

        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hotkeys = try #require(json["hotkeys"] as? [String: Any])
        let overrides = try #require(hotkeys["overrides"] as? [String: Any])
        #expect(Array(overrides.keys) == ["captureArea"])
    }

    @Test("Only overrides are stored: unknown or missing actions fall back to factory shortcuts")
    func bindingsFallBackToDefaults() throws {
        let json = #"{"overrides":{"toggleRecording":{"keyCode":15,"modifiers":4352},"someFutureAction":{"keyCode":1,"modifiers":256}}}"#
        var bindings = try JSONDecoder().decode(HotkeyBindings.self, from: Data(json.utf8))

        #expect(bindings.combination(for: .toggleRecording).displayLabel == "⌃⌘R")
        #expect(!bindings.isDefault(.toggleRecording))
        #expect(bindings.isDefault(.captureArea))

        bindings.reset(.toggleRecording)
        #expect(bindings.isDefault(.toggleRecording))

        bindings.set(KeyCombination(keyCode: UInt32(kVK_ANSI_X), modifiers: [.control]), for: .captureWindow)
        bindings.set(GlobalHotkeyAction.captureWindow.defaultCombination, for: .captureWindow)
        #expect(bindings.overrides["captureWindow"] == nil)
    }

    @Test("A combination already used by another action is detected")
    func duplicateDetection() {
        let bindings = HotkeyBindings()
        let areaDefault = GlobalHotkeyAction.captureArea.defaultCombination
        #expect(bindings.action(using: areaDefault, excluding: .toggleRecording) == .captureArea)
        #expect(bindings.action(using: areaDefault, excluding: .captureArea) == nil)
        #expect(bindings.action(using: KeyCombination(keyCode: UInt32(kVK_F19), modifiers: [.control]), excluding: .captureArea) == nil)
    }

    // MARK: - Carbon registration

    @Test("GlobalHotkeyManager reports a combination that is already registered and can re-register after release")
    @MainActor
    func managerReportsTakenCombination() {
        let everyModifier: HotkeyModifiers = [.control, .option, .shift, .command]
        let taken = KeyCombination(keyCode: UInt32(kVK_F19), modifiers: everyModifier)
        let free = KeyCombination(keyCode: UInt32(kVK_F20), modifiers: everyModifier)

        let owner = GlobalHotkeyManager { _ in }
        let other = GlobalHotkeyManager { _ in }
        defer {
            owner.unregisterAll()
            other.unregisterAll()
        }

        #expect(owner.register(taken, for: .captureArea))
        #expect(owner.isRegistered(.captureArea))

        #expect(!other.register(taken, for: .captureWindow))
        #expect(!other.isRegistered(.captureWindow))

        // Moving the owner to another combination frees the first one.
        #expect(owner.register(free, for: .captureArea))
        #expect(other.register(taken, for: .captureWindow))
    }

    // MARK: - Coordinator

    @Test("Coordinator validates, persists and rejects shortcut changes")
    @MainActor
    func coordinatorShortcutUpdates() {
        let repo = RecordingSettingsRepo()
        let coordinator = Self.makeCoordinator(repo: repo, loginItems: FakeLoginItemService(state: .disabled))

        #expect(coordinator.setHotkey(KeyCombination(keyCode: UInt32(kVK_ANSI_K), modifiers: [.shift]), for: .captureArea) == .missingModifier)
        #expect(
            coordinator.setHotkey(GlobalHotkeyAction.captureWindow.defaultCombination, for: .captureArea)
                == .usedByAnotherAction(.captureWindow)
        )
        #expect(coordinator.settings.hotkeys.isDefault(.captureArea))
        #expect(repo.saved.isEmpty)

        let custom = KeyCombination(keyCode: UInt32(kVK_F18), modifiers: [.control, .option, .shift, .command])
        #expect(coordinator.setHotkey(custom, for: .captureArea) == nil)
        #expect(coordinator.settings.hotkeys.combination(for: .captureArea) == custom)
        #expect(repo.saved.last?.hotkeys.combination(for: .captureArea) == custom)
        #expect(coordinator.shortcutLabel(for: .captureArea) == "⌃⌥⇧⌘F18")
        #expect(!coordinator.unregisteredHotkeyActions.contains(.captureArea))

        // A second coordinator in this process cannot take the same combination: the change is refused.
        let rival = Self.makeCoordinator(repo: RecordingSettingsRepo(), loginItems: FakeLoginItemService(state: .disabled))
        #expect(rival.setHotkey(custom, for: .toggleRecording) == .registrationFailed)
        #expect(rival.settings.hotkeys.isDefault(.toggleRecording))

        // Recording pauses every shortcut and puts them back afterwards.
        coordinator.beginHotkeyRecording()
        coordinator.endHotkeyRecording()
        #expect(!coordinator.unregisteredHotkeyActions.contains(.captureArea))

        coordinator.beginHotkeyRecording()
        coordinator.endHotkeyRecording()
    }

    @Test("Shortcut recorder rejects modifier-less keys, cancels on Esc and applies a valid combination")
    @MainActor
    func recorderHandlesKeyEvents() throws {
        let repo = RecordingSettingsRepo()
        let coordinator = Self.makeCoordinator(repo: repo, loginItems: FakeLoginItemService(state: .disabled))
        let recorder = ShortcutRecorderModel()
        defer { recorder.cancel() }

        func keyDown(_ keyCode: Int, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(keyCode)
            ))
        }

        // Not recording: events pass through untouched.
        #expect(!recorder.handle(try keyDown(kVK_ANSI_K, [.command])))

        recorder.toggleRecording(for: .captureFullscreen, coordinator: coordinator)
        #expect(recorder.recordingAction == .captureFullscreen)

        #expect(recorder.handle(try keyDown(kVK_ANSI_K, [.shift])))
        #expect(recorder.recordingAction == .captureFullscreen)
        #expect(recorder.messages[.captureFullscreen] != nil)
        #expect(repo.saved.isEmpty)

        #expect(recorder.handle(try keyDown(kVK_Escape, [])))
        #expect(recorder.recordingAction == nil)
        #expect(coordinator.settings.hotkeys.isDefault(.captureFullscreen))

        recorder.toggleRecording(for: .captureFullscreen, coordinator: coordinator)
        #expect(recorder.messages[.captureFullscreen] == nil)
        #expect(recorder.handle(try keyDown(kVK_F17, [.control, .option, .shift, .command, .capsLock])))
        #expect(recorder.recordingAction == nil)
        #expect(recorder.messages[.captureFullscreen] == nil)
        #expect(coordinator.shortcutLabel(for: .captureFullscreen) == "⌃⌥⇧⌘F17")

        // Duplicate of another action: refused with an explanation, previous value kept.
        recorder.toggleRecording(for: .captureWindow, coordinator: coordinator)
        #expect(recorder.handle(try keyDown(kVK_F17, [.control, .option, .shift, .command])))
        #expect(recorder.messages[.captureWindow]?.contains("already assigned") == true)
        #expect(coordinator.settings.hotkeys.isDefault(.captureWindow))

        // Restoring the default either succeeds or, if the default is taken (other tests in this process
        // may hold ⌃⇧3), keeps the custom shortcut and explains why.
        recorder.reset(.captureFullscreen, coordinator: coordinator)
        let restored = coordinator.settings.hotkeys.isDefault(.captureFullscreen)
        #expect(restored == (recorder.messages[.captureFullscreen] == nil))
        #expect(restored || coordinator.shortcutLabel(for: .captureFullscreen) == "⌃⌥⇧⌘F17")
    }

    @Test("Settings window lays out with the shortcut recorders and login toggle")
    @MainActor
    func settingsViewLaysOut() {
        let coordinator = Self.makeCoordinator(repo: RecordingSettingsRepo(), loginItems: FakeLoginItemService(state: .requiresApproval))
        let hosting = NSHostingController(rootView: LakeshotSettingsView(coordinator: coordinator))
        hosting.view.layoutSubtreeIfNeeded()
        #expect(Int(hosting.view.fittingSize.width) == 630)
    }

    @Test("Open at Login toggle follows the state the system reports, not the saved flag")
    @MainActor
    func coordinatorLoginItemState() {
        let loginItems = FakeLoginItemService(state: .enabled)
        let repo = RecordingSettingsRepo(initial: LakeshotSettings(launchAtLogin: false))
        let coordinator = Self.makeCoordinator(repo: repo, loginItems: loginItems)

        // Saved flag said "off" but the system says "on": the system wins and the flag is corrected.
        #expect(coordinator.loginItemState == .enabled)
        #expect(coordinator.settings.launchAtLogin)

        coordinator.setLaunchAtLogin(false)
        #expect(loginItems.state == .disabled)
        #expect(coordinator.loginItemState == .disabled)
        #expect(!coordinator.settings.launchAtLogin)
        #expect(repo.saved.last?.launchAtLogin == false)

        loginItems.stateAfterEnabling = .requiresApproval
        coordinator.setLaunchAtLogin(true)
        #expect(coordinator.loginItemState == .requiresApproval)
        #expect(coordinator.settings.launchAtLogin)
        #expect(coordinator.loginItemErrorMessage == nil)

        coordinator.setLaunchAtLogin(false)
        loginItems.failure = FakeLoginItemService.Failure()
        coordinator.setLaunchAtLogin(true)
        #expect(coordinator.loginItemState == .disabled)
        #expect(!coordinator.settings.launchAtLogin)
        #expect(coordinator.loginItemErrorMessage != nil)

        // Changed behind our back in System Settings.
        loginItems.state = .enabled
        coordinator.refreshLoginItemState()
        #expect(coordinator.loginItemState == .enabled)
        #expect(coordinator.settings.launchAtLogin)
    }

    @MainActor
    private static func makeCoordinator(repo: RecordingSettingsRepo, loginItems: FakeLoginItemService) -> LakeshotCoordinator {
        let engine = IdleCaptureEngine()
        let exportService = MacClipboardAndExportService(
            pasteboardName: NSPasteboard.Name("com.mainlake.lakeshot.test.hotkeys.\(UUID().uuidString)")
        )
        return LakeshotCoordinator(
            captureUseCase: CaptureScreenUseCase(captureEngine: engine, exportService: exportService, settingsRepository: repo),
            captureEngine: engine,
            recordingEngine: IdleRecorder(),
            exportService: exportService,
            permissionService: GrantedPermissionService(),
            settingsRepository: repo,
            loginItemService: loginItems
        )
    }
}

import AppKit

private final class FakeLoginItemService: LoginItemServiceProtocol, @unchecked Sendable {
    struct Failure: Error {}

    var state: LoginItemState
    var stateAfterEnabling: LoginItemState = .enabled
    var failure: Failure?

    init(state: LoginItemState) { self.state = state }

    func currentState() -> LoginItemState { state }

    func setEnabled(_ enabled: Bool) throws {
        if let failure { throw failure }
        state = enabled ? stateAfterEnabling : .disabled
    }
}

private final class RecordingSettingsRepo: SettingsRepositoryProtocol, @unchecked Sendable {
    private let initial: LakeshotSettings
    private(set) var saved: [LakeshotSettings] = []

    init(initial: LakeshotSettings = LakeshotSettings()) { self.initial = initial }

    func loadSettings() -> LakeshotSettings { saved.last ?? initial }
    func saveSettings(_ settings: LakeshotSettings) { saved.append(settings) }
}

private final class IdleCaptureEngine: ScreenCaptureEngineProtocol, @unchecked Sendable {
    func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot { throw LakeshotError.noDisplayAvailable }
    func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] { [] }
    func captureActiveDisplay() async throws -> CapturedArtifact { throw LakeshotError.noDisplayAvailable }
    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact { throw LakeshotError.windowNotFound }
    func captureMultipleWindows(windowIDs: [UInt32], layout: MultiWindowLayoutStyle, includeShadow: Bool) async throws -> CapturedArtifact { throw LakeshotError.windowNotFound }
    func listCapturableApplications() async throws -> [CapturableApplication] { [] }
}

private final class IdleRecorder: ScreenRecordingEngineProtocol, @unchecked Sendable {
    var isRecording: Bool { false }
    func availableMicrophones() async -> [AudioInputDevice] { [] }
    func startRecording(target: RecordingTarget, configuration: RecordingConfiguration, outputDirectoryURL: URL) async throws {}
    func stopRecording() async throws -> [URL] { [] }
}

private final class GrantedPermissionService: PermissionServiceProtocol, @unchecked Sendable {
    func currentStatus() async -> PermissionStatus {
        PermissionStatus(screenCaptureGranted: true, microphoneGranted: true, accessibilityGranted: true)
    }
    func requestScreenCaptureAccess() async -> Bool { true }
    func requestMicrophoneAccess() async -> Bool { true }
    func requestAccessibilityAccessIfNeeded() -> Bool { true }
}
