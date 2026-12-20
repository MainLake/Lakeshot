import Carbon
import CoreDomain
import Foundation

/// Kernel-registered Carbon hotkey listener (0.0% idle CPU footprint).
@MainActor
public final class GlobalHotkeyManager {
    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [GlobalHotkeyAction: EventHotKeyRef] = [:]
    private let onTrigger: @MainActor (GlobalHotkeyAction) -> Void

    public init(onTrigger: @escaping @MainActor (GlobalHotkeyAction) -> Void) {
        self.onTrigger = onTrigger
    }

    public func registerDefaultShortcuts() {
        register(bindings: HotkeyBindings())
    }

    /// Replaces every registration with `bindings`. Returns the actions macOS refused to register
    /// (typically because the combination is already taken).
    @discardableResult
    public func register(bindings: HotkeyBindings) -> Set<GlobalHotkeyAction> {
        unregisterAll()
        var failed: Set<GlobalHotkeyAction> = []
        for action in GlobalHotkeyAction.allCases where !register(bindings.combination(for: action), for: action) {
            failed.insert(action)
        }
        return failed
    }

    /// Registers `combination` for `action`, replacing its previous registration.
    /// Returns false (leaving the action unregistered) when macOS rejects the combination.
    @discardableResult
    public func register(_ combination: KeyCombination, for action: GlobalHotkeyAction) -> Bool {
        unregister(action)
        guard installEventHandlerIfNeeded() else { return false }

        let signature: OSType = 0x4C4B5348 // 'LKSH'
        let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
        var hotKeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combination.keyCode,
            combination.modifiers.rawValue,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard status == noErr, let hotKeyRef else { return false }
        registeredRefs[action] = hotKeyRef
        return true
    }

    public func isRegistered(_ action: GlobalHotkeyAction) -> Bool {
        registeredRefs[action] != nil
    }

    public func unregister(_ action: GlobalHotkeyAction) {
        if let ref = registeredRefs.removeValue(forKey: action) {
            UnregisterEventHotKey(ref)
        }
    }

    public func unregisterAll() {
        for ref in registeredRefs.values {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    /// True when `combination` is an enabled macOS system shortcut (Spotlight, screenshots, Mission Control…).
    /// Those always win over app hotkeys, so registering one would succeed but never fire.
    public static func isReservedBySystem(_ combination: KeyCombination) -> Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let entries = unmanaged?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        return entries.contains { entry in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                  let modifiers = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value else {
                return false
            }
            return code == combination.keyCode
                && HotkeyModifiers(rawValue: modifiers).intersection(.all) == combination.modifiers
        }
    }

    private func installEventHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil { return true }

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
        return status == noErr
    }
}

/// Key legends resolved through the active keyboard layout, so a shortcut recorded on a
/// non-US keyboard shows the character actually printed on the key.
@MainActor
public enum KeyboardLayoutKeyNames {
    public static func keyName(forKeyCode keyCode: UInt32) -> String {
        if KeyCombination.hasFixedKeyName(keyCode) {
            return KeyCombination.keyName(forKeyCode: keyCode)
        }
        return translatedCharacter(forKeyCode: keyCode) ?? KeyCombination.keyName(forKeyCode: keyCode)
    }

    public static func displayLabel(for combination: KeyCombination) -> String {
        combination.displayLabel(keyName: keyName(forKeyCode: combination.keyCode))
    }

    private static func translatedCharacter(forKeyCode keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layout,
                UInt16(truncatingIfNeeded: keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return text.isEmpty ? nil : text.uppercased()
    }
}
