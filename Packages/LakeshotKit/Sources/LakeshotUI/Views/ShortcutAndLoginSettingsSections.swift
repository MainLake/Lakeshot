import AppKit
import CoreDomain
import LakeshotDesignSystem
import MacSystemBridge
import SwiftUI

extension GlobalHotkeyAction {
    var settingsTitle: String {
        switch self {
        case .captureArea: return "Capture Area"
        case .captureWindow: return "Capture Window"
        case .captureFullscreen: return "Capture Fullscreen"
        case .toggleRecording: return "Start / Stop Screen Recording"
        case .captureText: return "Copy Text (OCR)"
        case .captureScrolling: return "Scrolling Capture"
        case .recordArea: return "Record Area"
        }
    }
}

extension HotkeyModifiers {
    init(eventFlags: NSEvent.ModifierFlags) {
        var modifiers: HotkeyModifiers = []
        if eventFlags.contains(.control) { modifiers.insert(.control) }
        if eventFlags.contains(.option) { modifiers.insert(.option) }
        if eventFlags.contains(.shift) { modifiers.insert(.shift) }
        if eventFlags.contains(.command) { modifiers.insert(.command) }
        self = modifiers
    }
}

/// Captures the next key combination typed in the Settings window for one action at a time.
@MainActor
@Observable
final class ShortcutRecorderModel {
    private(set) var recordingAction: GlobalHotkeyAction?
    private(set) var heldModifiers: HotkeyModifiers = []
    private(set) var messages: [GlobalHotkeyAction: String] = [:]

    @ObservationIgnored private var eventMonitor: Any?
    @ObservationIgnored private weak var coordinator: LakeshotCoordinator?

    func toggleRecording(for action: GlobalHotkeyAction, coordinator: LakeshotCoordinator) {
        let wasRecordingThisAction = recordingAction == action
        cancel()
        guard !wasRecordingThisAction else { return }

        self.coordinator = coordinator
        messages[action] = nil
        recordingAction = action
        heldModifiers = []
        // Carbon hotkeys swallow their combination before the window sees it, so pause them while recording.
        coordinator.beginHotkeyRecording()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func cancel() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
        eventMonitor = nil
        recordingAction = nil
        heldModifiers = []
        coordinator?.endHotkeyRecording()
    }

    func reset(_ action: GlobalHotkeyAction, coordinator: LakeshotCoordinator) {
        cancel()
        apply(action.defaultCombination, to: action, coordinator: coordinator)
    }

    /// Returns true when the event was consumed by the recorder.
    func handle(_ event: NSEvent) -> Bool {
        guard let action = recordingAction, let coordinator else { return false }
        let modifiers = HotkeyModifiers(eventFlags: event.modifierFlags)

        guard event.type == .keyDown else {
            heldModifiers = modifiers
            return false
        }
        if event.isARepeat { return true }

        let escapeKeyCode: UInt16 = 53
        if event.keyCode == escapeKeyCode, modifiers.isEmpty {
            cancel()
            return true
        }

        let combination = KeyCombination(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        guard combination.isValidGlobalShortcut else {
            // Keep listening so the user can simply try again with a modifier held.
            messages[action] = Self.message(for: .missingModifier, combination: combination)
            return true
        }

        cancel()
        apply(combination, to: action, coordinator: coordinator)
        return true
    }

    private func apply(_ combination: KeyCombination, to action: GlobalHotkeyAction, coordinator: LakeshotCoordinator) {
        messages[action] = coordinator.setHotkey(combination, for: action).map {
            Self.message(for: $0, combination: combination)
        }
    }

    static func message(for error: HotkeyUpdateError, combination: KeyCombination) -> String {
        let label = KeyboardLayoutKeyNames.displayLabel(for: combination)
        switch error {
        case .missingModifier:
            return "Hold ⌃, ⌥ or ⌘ together with a key. Shift alone is not enough."
        case .usedByAnotherAction(let other):
            return "\(label) is already assigned to “\(other.settingsTitle)”."
        case .reservedBySystem:
            return "\(label) is a macOS system shortcut. Pick another combination, or turn it off in System Settings > Keyboard > Keyboard Shortcuts."
        case .registrationFailed:
            return "macOS could not register \(label); another app is probably using it. The previous shortcut was kept."
        }
    }
}

/// "Global Shortcuts" settings: one click-to-record field per action with a restore-default button.
struct GlobalShortcutsSettingsSection: View {
    let coordinator: LakeshotCoordinator
    @State private var recorder = ShortcutRecorderModel()

    var body: some View {
        Section {
            ForEach(GlobalHotkeyAction.allCases, id: \.self) { action in
                row(for: action)
            }
        } header: {
            Text("Global Shortcuts")
        } footer: {
            Text("Click a shortcut, then press the new combination. Press Esc to cancel.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .onDisappear { recorder.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            recorder.cancel()
        }
    }

    private func row(for action: GlobalHotkeyAction) -> some View {
        let isRecording = recorder.recordingAction == action
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(action.settingsTitle)
                Spacer()

                Button {
                    recorder.toggleRecording(for: action, coordinator: coordinator)
                } label: {
                    Text(fieldText(for: action, isRecording: isRecording))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isRecording ? LakeshotTheme.accentPrimary : Color.primary)
                        .frame(minWidth: 108)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                                .fill(isRecording ? LakeshotTheme.accentPrimary.opacity(0.14) : LakeshotTheme.elevatedControlFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                                .strokeBorder(
                                    isRecording ? LakeshotTheme.accentPrimary : Color.primary.opacity(0.16),
                                    lineWidth: isRecording ? 1.5 : 1
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isRecording ? "Press the new shortcut, or Esc to cancel" : "Click to record a new shortcut")
                .accessibilityLabel("\(action.settingsTitle) shortcut")
                .accessibilityValue(isRecording ? "Recording" : coordinator.shortcutLabel(for: action))

                Button {
                    recorder.reset(action, coordinator: coordinator)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless)
                .disabled(coordinator.settings.hotkeys.isDefault(action) && !coordinator.unregisteredHotkeyActions.contains(action))
                .help("Restore default (\(KeyboardLayoutKeyNames.displayLabel(for: action.defaultCombination)))")
                .accessibilityLabel("Restore default shortcut for \(action.settingsTitle)")
            }

            if let message = recorder.messages[action] {
                notice(message, systemImage: "exclamationmark.triangle.fill", color: LakeshotTheme.recordingRed)
            } else if coordinator.unregisteredHotkeyActions.contains(action), !isRecording {
                notice(
                    "\(coordinator.shortcutLabel(for: action)) is taken by another app, so this shortcut is not active. Record a different one.",
                    systemImage: "exclamationmark.triangle.fill",
                    color: .orange
                )
            }
        }
    }

    private func fieldText(for action: GlobalHotkeyAction, isRecording: Bool) -> String {
        guard isRecording else { return coordinator.shortcutLabel(for: action) }
        return recorder.heldModifiers.isEmpty ? "Type shortcut…" : recorder.heldModifiers.displayLabel + "…"
    }

    private func notice(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.system(size: 11))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// "Open at Login" toggle driven by the state macOS reports, not only by the saved preference.
struct LaunchAtLoginSettingsSection: View {
    let coordinator: LakeshotCoordinator

    var body: some View {
        Section("Startup") {
            Toggle(
                "Open Lakeshot at login",
                isOn: Binding(
                    get: { coordinator.loginItemState == .enabled || coordinator.loginItemState == .requiresApproval },
                    set: { coordinator.setLaunchAtLogin($0) }
                )
            )

            if coordinator.loginItemState == .requiresApproval {
                HStack {
                    Label(
                        "Allow Lakeshot in System Settings > General > Login Items to finish enabling this.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)

                    Spacer()

                    Button("Open Login Items…") {
                        coordinator.openLoginItemsSystemSettings()
                    }
                    .controlSize(.small)
                }
            }

            if let error = coordinator.loginItemErrorMessage {
                Label("Could not change the login item: \(error)", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(LakeshotTheme.recordingRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { coordinator.refreshLoginItemState() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The user may have changed Login Items in System Settings while we were in the background.
            coordinator.refreshLoginItemState()
        }
    }
}
