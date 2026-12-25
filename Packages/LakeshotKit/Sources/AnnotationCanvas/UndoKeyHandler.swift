import AppKit
import SwiftUI

/// ⌘Z and ⇧⌘Z for the editor. A SwiftUI button shortcut ignores presses while the button is still flashing
/// from the previous one, so quick repeated undos were lost.
struct UndoKeyHandler: NSViewRepresentable {
    let onUndo: () -> Void
    let onRedo: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onUndo = onUndo
        view.onRedo = onRedo
    }

    final class KeyView: NSView {
        var onUndo: () -> Void = {}
        var onRedo: () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "z" else { return false }
            switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
            case .command: onUndo()
            case [.command, .shift]: onRedo()
            default: return false
            }
            return true
        }
    }
}
