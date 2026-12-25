import Foundation

/// Global hotkey actions supported across macOS without requiring Input Monitoring permissions.
public enum GlobalHotkeyAction: UInt32, Sendable, CaseIterable, Hashable {
    case captureArea = 1
    case captureWindow = 2
    case captureFullscreen = 3
    case toggleRecording = 4
    case captureText = 5
    case captureScrolling = 6
    case recordArea = 7

    /// Stable identifier used when persisting a custom binding (never rename once shipped).
    public var storageKey: String {
        switch self {
        case .captureArea: return "captureArea"
        case .captureWindow: return "captureWindow"
        case .captureFullscreen: return "captureFullscreen"
        case .toggleRecording: return "toggleRecording"
        case .captureText: return "captureText"
        case .captureScrolling: return "captureScrolling"
        case .recordArea: return "recordArea"
        }
    }

    /// Factory binding used until the user records their own combination.
    public var defaultCombination: KeyCombination {
        let modifiers: HotkeyModifiers = [.control, .shift]
        switch self {
        case .captureArea: return KeyCombination(keyCode: 21, modifiers: modifiers) // 4
        case .captureWindow: return KeyCombination(keyCode: 23, modifiers: modifiers) // 5
        case .captureFullscreen: return KeyCombination(keyCode: 20, modifiers: modifiers) // 3
        case .toggleRecording: return KeyCombination(keyCode: 15, modifiers: modifiers) // R
        case .captureText: return KeyCombination(keyCode: 17, modifiers: modifiers) // T
        case .captureScrolling: return KeyCombination(keyCode: 1, modifiers: modifiers) // S
        case .recordArea: return KeyCombination(keyCode: 14, modifiers: modifiers) // E
        }
    }

    /// Label of the factory binding. Prefer `HotkeyBindings.combination(for:)` to show what is really registered.
    public var shortcutLabel: String {
        defaultCombination.displayLabel
    }
}

/// Modifier keys of a global shortcut. Raw values match Carbon's `cmdKey`, `shiftKey`, `optionKey`
/// and `controlKey` masks so they can be handed to `RegisterEventHotKey` unchanged.
public struct HotkeyModifiers: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let command = HotkeyModifiers(rawValue: 1 << 8)
    public static let shift = HotkeyModifiers(rawValue: 1 << 9)
    public static let option = HotkeyModifiers(rawValue: 1 << 11)
    public static let control = HotkeyModifiers(rawValue: 1 << 12)

    public static let all: HotkeyModifiers = [.command, .shift, .option, .control]

    /// Symbols in the order macOS menus use: ⌃⌥⇧⌘.
    public var displayLabel: String {
        var label = ""
        if contains(.control) { label += "⌃" }
        if contains(.option) { label += "⌥" }
        if contains(.shift) { label += "⇧" }
        if contains(.command) { label += "⌘" }
        return label
    }
}

/// A virtual key code plus modifiers that triggers a global action.
public struct KeyCombination: Sendable, Hashable, Codable {
    /// Hardware-independent macOS virtual key code (`kVK_*`).
    public var keyCode: UInt32
    public var modifiers: HotkeyModifiers

    public init(keyCode: UInt32, modifiers: HotkeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(.all)
    }

    /// A global shortcut needs ⌃, ⌥ or ⌘: a bare key or Shift+key would hijack normal typing.
    public var isValidGlobalShortcut: Bool {
        !modifiers.isDisjoint(with: [.control, .option, .command])
    }

    /// Label using the US key names, e.g. "⌃⇧4".
    public var displayLabel: String {
        displayLabel(keyName: Self.keyName(forKeyCode: keyCode))
    }

    /// Label with a caller-supplied key name (e.g. resolved from the active keyboard layout).
    public func displayLabel(keyName: String) -> String {
        modifiers.displayLabel + keyName
    }

    /// Layout-independent name of a virtual key code (US ANSI legends for printable keys).
    public static func keyName(forKeyCode keyCode: UInt32) -> String {
        keyNames[keyCode] ?? "Key \(keyCode)"
    }

    /// Keys whose legend is the same on every layout; never ask the keyboard layout to translate these.
    public static func hasFixedKeyName(_ keyCode: UInt32) -> Bool {
        fixedKeyNames[keyCode] != nil
    }

    private static let keyNames: [UInt32: String] = printableKeyNames.merging(fixedKeyNames) { _, fixed in fixed }

    private static let printableKeyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        10: "§", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N",
        46: "M", 47: ".", 50: "`"
    ]

    private static let fixedKeyNames: [UInt32: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 76: "⌤", 117: "⌦",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
        65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 71: "Keypad Clear", 75: "Keypad /",
        78: "Keypad -", 81: "Keypad =", 82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2",
        85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6", 89: "Keypad 7",
        91: "Keypad 8", 92: "Keypad 9"
    ]
}

/// User-recorded global shortcuts. Only overrides are stored, so an action without an entry
/// (including actions added in later versions) falls back to its factory binding.
public struct HotkeyBindings: Sendable, Equatable, Codable {
    public private(set) var overrides: [String: KeyCombination]

    public init(overrides: [String: KeyCombination] = [:]) {
        self.overrides = overrides
    }

    public func combination(for action: GlobalHotkeyAction) -> KeyCombination {
        overrides[action.storageKey] ?? action.defaultCombination
    }

    public func isDefault(_ action: GlobalHotkeyAction) -> Bool {
        combination(for: action) == action.defaultCombination
    }

    public mutating func set(_ combination: KeyCombination, for action: GlobalHotkeyAction) {
        if combination == action.defaultCombination {
            overrides[action.storageKey] = nil
        } else {
            overrides[action.storageKey] = combination
        }
    }

    public mutating func reset(_ action: GlobalHotkeyAction) {
        overrides[action.storageKey] = nil
    }

    /// The other action already using `combination`, if any.
    public func action(using combination: KeyCombination, excluding excluded: GlobalHotkeyAction) -> GlobalHotkeyAction? {
        GlobalHotkeyAction.allCases.first { $0 != excluded && self.combination(for: $0) == combination }
    }
}

/// Why a new shortcut was not applied.
public enum HotkeyUpdateError: Error, Equatable, Sendable {
    case missingModifier
    case usedByAnotherAction(GlobalHotkeyAction)
    case reservedBySystem
    case registrationFailed
}

/// Real "Open at Login" state as reported by the system, not just the saved preference.
public enum LoginItemState: Sendable, Equatable {
    case enabled
    case disabled
    /// Registered, but the user must allow it in System Settings > General > Login Items.
    case requiresApproval
    /// The system cannot register this build (e.g. the app bundle is not where macOS expects it).
    case unavailable
}
