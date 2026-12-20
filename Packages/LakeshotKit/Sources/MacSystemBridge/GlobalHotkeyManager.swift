import Carbon
import Foundation

/// Global hotkey actions supported across macOS without requiring Input Monitoring permissions.
public enum GlobalHotkeyAction: UInt32, Sendable, CaseIterable {
    case captureArea = 1
    case captureWindow = 2
    case captureFullscreen = 3
    case toggleRecording = 4

    public var shortcutLabel: String {
        switch self {
        case .captureArea: return "⌃⇧4"
        case .captureWindow: return "⌃⇧5"
        case .captureFullscreen: return "⌃⇧3"
        case .toggleRecording: return "⌃⇧R"
        }
    }
}

/// Kernel-registered Carbon hotkey listener (0.0% idle CPU footprint).
@MainActor
public final class GlobalHotkeyManager {
    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [EventHotKeyRef] = []
    private let onTrigger: @MainActor (GlobalHotkeyAction) -> Void

    public init(onTrigger: @escaping @MainActor (GlobalHotkeyAction) -> Void) {
        self.onTrigger = onTrigger
    }

    public func registerDefaultShortcuts() {
        unregisterAll()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr,
                      let action = GlobalHotkeyAction(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }

                MainActor.assumeIsolated {
                    let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                    manager.onTrigger(action)
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )

        guard status == noErr else { return }

        let modifiers = UInt32(controlKey | shiftKey)
        registerKey(keyCode: UInt32(kVK_ANSI_4), modifiers: modifiers, action: .captureArea)
        registerKey(keyCode: UInt32(kVK_ANSI_5), modifiers: modifiers, action: .captureWindow)
        registerKey(keyCode: UInt32(kVK_ANSI_3), modifiers: modifiers, action: .captureFullscreen)
        registerKey(keyCode: UInt32(kVK_ANSI_R), modifiers: modifiers, action: .toggleRecording)
    }

    public func unregisterAll() {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func registerKey(keyCode: UInt32, modifiers: UInt32, action: GlobalHotkeyAction) {
        let signature: OSType = 0x4C4B5348 // 'LKSH'
        let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
        var hotKeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr, let hotKeyRef {
            registeredRefs.append(hotKeyRef)
        }
    }
}
