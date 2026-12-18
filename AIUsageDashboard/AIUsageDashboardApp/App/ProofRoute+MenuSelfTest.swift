#if DEBUG
import AppKit
import AIUsageDashboardCore

extension ProofRoute {
    // MARK: Menu self-test

    /// Checks every dashboard shortcut is a menu item with the right key, then fires the
    /// shortcuts through the main menu the way a key press does and reads where the window
    /// went. Prints one PASS/FAIL line per check and exits 0 only when all pass.
    @MainActor
    static func runMenuSelfTest(navigator: DashboardNavigator, viewModel: DashboardViewModel) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        var failures = 0
        func check(_ name: String, _ passed: Bool) {
            print("\(passed ? "PASS" : "FAIL") \(name)")
            if !passed { failures += 1 }
        }
        func settle() async { try? await Task.sleep(nanoseconds: 600_000_000) }
        await settle()
        let dashboard = NSApp.windows.first { $0.identifier?.rawValue == DashboardWindow.id }
        print("INFO app active=\(NSApp.isActive) window key=\(dashboard?.isKeyWindow ?? false)"
            + " visible=\(NSApp.occlusionState.contains(.visible))")

        for command in commandMap {
            let found = menuItem(command.menu, command.title)
            check(
                "\(command.menu) › \(command.title) is ⌘\(command.key.uppercased())",
                found?.keyEquivalent == command.key && found?.keyEquivalentModifierMask == .command
            )
        }

        check("Go › Back is disabled on a tab", menuItem("Go", "Back")?.isEnabled == false)
        press("2", keyCode: 19)
        await settle()
        check("⌘2 shows Burn", navigator.homeTab == .burn && navigator.section == .burn)
        press("3", keyCode: 20)
        await settle()
        check("⌘3 shows Value", navigator.homeTab == .value && navigator.section == .value)

        // Drill in, then press ⌘[ before anything opens or reads the Go menu: the shortcut
        // must work straight from the keyboard.
        navigator.open(.claudeCode, viewModel: viewModel)
        await settle()
        press("[", keyCode: 33)
        await settle()
        check("⌘[ returns to Value", navigator.section == .value)
        navigator.open(.claudeCode, viewModel: viewModel)
        await settle()
        check("Go › Back is enabled in a drill-in", menuItem("Go", "Back")?.isEnabled == true)
        navigator.back(viewModel: viewModel)

        press("4", keyCode: 21)
        await settle()
        check("⌘4 shows Agents", navigator.section == .connections)
        navigator.open(.claudeCode, viewModel: viewModel)
        await settle()
        press("\u{1b}", keyCode: 53, modifiers: [])
        await settle()
        check("Esc returns to Agents", navigator.section == .connections)
        press("1", keyCode: 18)
        await settle()
        check("⌘1 shows Overview", navigator.section == .overview)

        await checkCloseCommands(viewModel: viewModel, dashboard: dashboard, settle: settle, check: check)
        print(failures == 0 ? "SELFTEST PASS" : "SELFTEST FAIL (\(failures))")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    @MainActor
    private static func checkCloseCommands(
        viewModel: DashboardViewModel, dashboard: NSWindow?,
        settle: () async -> Void, check: (String, Bool) -> Void
    ) async {
        let closeItems = menuItems("File").filter { $0.title == "Close" }
        check(
            "File has exactly one Close with ⌘W",
            closeItems.count == 1 && closeItems.first?.keyEquivalent == "w"
                && closeItems.first?.keyEquivalentModifierMask == .command
        )
        for name in ["File", "Window"] {
            print("MENU \(name)")
            for item in menuItems(name) {
                print("ITEM title=\(String(reflecting: item.title)) key=\(String(reflecting: item.keyEquivalent))"
                    + " modifiers=\(item.keyEquivalentModifierMask.rawValue)")
            }
        }
        press(",", keyCode: 43)
        await settle()
        check("⌘, opens Settings", viewModel.showingSettings && dashboard?.isVisible == true)
        if let content = dashboard?.contentView, let field = editableField(in: content) {
            check("Settings text field accepts focus", dashboard?.makeFirstResponder(field) == true)
        } else {
            check("Settings text field accepts focus", false)
        }
        press("w", keyCode: 13)
        await settle()
        check(
            "Cmd-W with Settings open closes Settings alone, Dashboard stays visible",
            !viewModel.showingSettings && dashboard?.isVisible == true
        )
        press("w", keyCode: 13)
        await settle()
        check("Cmd-W without Settings closes Dashboard", dashboard?.isVisible == false)
    }

    @MainActor
    private static func editableField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for child in view.subviews {
            if let field = editableField(in: child) { return field }
        }
        return nil
    }

    /// One row of the command map: a menu item and its ⌘ key.
    private struct MenuCommand {
        let menu: String
        let title: String
        let key: String
    }

    private static let commandMap: [MenuCommand] = [
        MenuCommand(menu: "View", title: "Overview", key: "1"),
        MenuCommand(menu: "View", title: "Burn", key: "2"),
        MenuCommand(menu: "View", title: "Value", key: "3"),
        MenuCommand(menu: "View", title: "Agents", key: "4"),
        MenuCommand(menu: "View", title: "Sync Now", key: "r"),
        MenuCommand(menu: "File", title: "Close", key: "w"),
        MenuCommand(menu: "Go", title: "Back", key: "[")
    ]

    /// Reads an item the way a person sees it: SwiftUI applies an item's enabled state when
    /// the menu is about to show (`menuNeedsUpdate`), not when the model changes.
    @MainActor
    private static func menuItem(_ menu: String, _ title: String) -> NSMenuItem? {
        menuItems(menu).first { $0.title == title }
    }

    @MainActor
    private static func menuItems(_ menu: String) -> [NSMenuItem] {
        let submenu = NSApp.mainMenu?.item(withTitle: menu)?.submenu
        if let submenu { submenu.delegate?.menuNeedsUpdate?(submenu) }
        return submenu?.items ?? []
    }

    /// Posts ⌘<key> (or a bare key) through `NSApp.sendEvent`, the path a real key press
    /// takes (key window, then the main menu's key equivalents), to the dashboard window.
    @MainActor
    private static func press(_ key: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = .command) {
        let window = NSApp.windows.first { $0.identifier?.rawValue == DashboardWindow.id }
        window?.makeKeyAndOrderFront(nil)
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode
        ) else { return }
        NSApp.sendEvent(event)
    }
}
#endif
