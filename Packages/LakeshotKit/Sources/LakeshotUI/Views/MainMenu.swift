import AppKit

/// Menu bar agents have no visible main menu, but macOS still resolves ⌘C, ⌘V, ⌘W or ⌘Q through it.
@MainActor
public enum MainMenu {
    public static func make(coordinator: LakeshotCoordinator) -> NSMenu {
        let main = NSMenu()

        let app = addSubmenu("Lakeshot", to: main)
        let settings = app.addItem(withTitle: "Settings…", action: #selector(LakeshotCoordinator.openSettingsWindow), keyEquivalent: ",")
        settings.target = coordinator
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Lakeshot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let edit = addSubmenu("Edit", to: main)
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let window = addSubmenu("Window", to: main)
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        return main
    }

    private static func addSubmenu(_ title: String, to menu: NSMenu) -> NSMenu {
        let submenu = NSMenu(title: title)
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
        return submenu
    }
}
