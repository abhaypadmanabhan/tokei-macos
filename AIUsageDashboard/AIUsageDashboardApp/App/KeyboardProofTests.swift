#if DEBUG
import AppKit
import ApplicationServices
import AIUsageDashboardCore

/// Optional built-app test, outside the gated XCTest suite:
/// `-TokeiProofFixture demo -TokeiSelfTest keyboard -TokeiKeyboardProofOut <directory>`.
/// Never changes Full Keyboard Access, VoiceOver or permission settings.
@MainActor
enum KeyboardProofTests {
    private static var failures = 0
    private static var unavailable = 0

    static func run(navigator: DashboardNavigator, viewModel: DashboardViewModel) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard DemoFixture.isActive else {
            print("FAIL keyboard self-test requires the isolated demo fixture")
            exit(1)
        }
        print("INFO Full Keyboard Access=\(NSApp.isFullKeyboardAccessEnabled); settings left unchanged")
        print("INFO keyboard: activating the test app")
        NSApp.activate(ignoringOtherApps: true)
        await settle()
        guard let dashboard = NSApp.windows.first(where: { $0.identifier?.rawValue == DashboardWindow.id }) else {
            print("FAIL Dashboard window missing")
            exit(1)
        }
        dashboard.makeKeyAndOrderFront(nil)
        print("INFO keyboard: Dashboard key=\(dashboard.isKeyWindow) visible=\(dashboard.isVisible)")
        await walkFocus(in: dashboard, name: "Dashboard", navigator: navigator, viewModel: viewModel)

        // Open the real MenuBarExtra window, not ProofRoute's plain-window replica.
        let statusButton = NSApp.windows.compactMap { $0.contentView }
            .flatMap(descendants).compactMap { $0 as? NSStatusBarButton }.first
        if let statusButton {
            statusButton.performClick(nil)
            await settle()
            if let popover = NSApp.windows.first(where: {
                $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtra")
            }) {
                await walkFocus(in: popover, name: "Popover", navigator: navigator, viewModel: viewModel)
                if !popover.isVisible { statusButton.performClick(nil); await settle() }
                press("\u{1b}", code: 53, in: popover)
                await settle()
                check("Popover Esc closes the popover", !popover.isVisible)
                if popover.isVisible { popover.close() }
            } else {
                skip("Popover Tab, Return, focus rings and Esc", "native popover did not open")
            }
        } else {
            skip("Popover Tab, Return, focus rings and Esc", "own status button not exposed as NSStatusBarButton")
        }
        dashboard.makeKeyAndOrderFront(nil)
        await checkRefresh(in: dashboard, viewModel: viewModel)
        print("KEYBOARD SELFTEST \(failures == 0 && unavailable == 0 ? "PASS" : "INCOMPLETE")"
            + " failures=\(failures) notRunnable=\(unavailable)")
        fflush(stdout)
        exit(failures > 0 ? 1 : (unavailable > 0 ? 2 : 0))
    }

    private static func walkFocus(
        in window: NSWindow, name: String, navigator: DashboardNavigator, viewModel: DashboardViewModel
    ) async {
        window.makeKeyAndOrderFront(nil)
        var stops: [NSObject] = []
        var activated = false
        for index in 0..<24 {
            print("INFO keyboard: \(name) sending Tab \(index + 1)")
            press("\t", code: 48, in: window)
            await settle()
            print("INFO keyboard: reading the native focused element")
            let element = (NSApp as NSAccessibilityProtocol).accessibilityApplicationFocusedUIElement()
            guard let focused = element as? NSObject,
                  let accessible = focused as? NSAccessibilityProtocol,
                  let role = accessible.accessibilityRole(),
                  focusRoles.contains(role) else { continue }
            if stops.contains(where: { $0 === focused }) { break }
            stops.append(focused)
            let label = accessible.accessibilityLabel() ?? accessible.accessibilityTitle() ?? "unlabelled"
            print("INFO \(name) Tab \(index + 1): \(role.rawValue) \(label)")
            snapshot(window, name: "\(name.lowercased())-focus-\(stops.count)")
            if !activated, let provider = viewModel.snapshots.first(where: { label.contains($0.displayName) }) {
                let before = navigator.section
                press("\r", code: 36, in: window)
                await settle()
                check("\(name) Return activates focused provider row",
                      before != .provider(provider.providerID) && navigator.section == .provider(provider.providerID))
                activated = true
                if !window.isVisible { break }
            }
        }
        if NSApp.isFullKeyboardAccessEnabled {
            check("\(name) Tab moves between controls", stops.count >= 2)
            if !activated { check("\(name) Return activates focused provider row", false) }
        } else {
            skip("\(name) full Tab traversal", "Full Keyboard Access is off; observed \(stops.count) controls")
            if !activated { skip("\(name) Return activates focused provider row", "Full Keyboard Access is off") }
        }
        // Focus identity or a non-none focusRingType cannot prove painted pixels. Save the
        // own-view images for inspection; never turn that weaker signal into a PASS.
        skip("\(name) focus rings are drawn", stops.isEmpty
             ? "no keyboard focus stop; Full Keyboard Access=\(NSApp.isFullKeyboardAccessEnabled)"
             : "inspect the saved focus images; automatic pixel judgement is unavailable")
    }

    private static func checkRefresh(in window: NSWindow, viewModel: DashboardViewModel) async {
        let capture = AnnouncementCapture()
        let observer = capture.start()
        defer {
            if let observer {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
        let before = viewModel.lastSyncedAt
        press("r", code: 15, in: window, modifiers: .command)
        for _ in 0..<20 {
            await settle()
            if !viewModel.isLoading && viewModel.lastSyncedAt != before { break }
        }
        check("Dashboard Cmd-R finishes a refresh", !viewModel.isLoading && viewModel.lastSyncedAt != before)
        await settle()
        if observer != nil {
            check("Cmd-R posts a VoiceOver completion announcement", capture.messages.contains {
                $0.localizedCaseInsensitiveContains("sync") || $0.localizedCaseInsensitiveContains("refresh")
            })
            for message in capture.messages { print("INFO announcement: \(message)") }
        } else {
            skip("Cmd-R posts a VoiceOver completion announcement", capture.reason)
        }
    }

    private final class AnnouncementCapture {
        var messages: [String] = []
        var reason = "accessibility observer unavailable"

        func start() -> AXObserver? {
            // A read-only check. Never request trust or display a permission prompt.
            guard AXIsProcessTrusted() else { reason = "Accessibility permission is not granted"; return nil }
            var observer: AXObserver?
            let created = AXObserverCreateWithInfoCallback(getpid(), { _, _, _, info, context in
                guard let context else { return }
                let capture = Unmanaged<AnnouncementCapture>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    if let message = (info as NSDictionary)[kAXAnnouncementKey as String] as? String {
                        capture.messages.append(message)
                    }
                }
            }, &observer)
            guard created == .success, let observer else {
                reason = "AX observer creation failed (\(created.rawValue))"; return nil
            }
            let registered = AXObserverAddNotification(
                observer, AXUIElementCreateApplication(getpid()), kAXAnnouncementRequestedNotification as CFString,
                Unmanaged.passUnretained(self).toOpaque()
            )
            guard registered == .success else {
                reason = "AX announcement observation failed (\(registered.rawValue))"; return nil
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            return observer
        }
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private static let focusRoles: Set<NSAccessibility.Role> = [
        .button, .radioButton, .checkBox, .popUpButton, .row, .textField
    ]

    private static func snapshot(_ window: NSWindow, name: String) {
        guard let path = UserDefaults.standard.string(forKey: "TokeiKeyboardProofOut"),
              let content = window.contentView,
              let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("\(name).png"))
        } catch { print("INFO focus image unavailable: \(error.localizedDescription)") }
    }

    private static func press(
        _ key: String, code: UInt16, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []
    ) {
        window.makeKeyAndOrderFront(nil)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
            ) else { continue }
            NSApp.sendEvent(event)
        }
    }

    private static func settle() async { try? await Task.sleep(nanoseconds: 150_000_000) }
    private static func check(_ name: String, _ passed: Bool) {
        print("\(passed ? "PASS" : "FAIL") \(name)")
        if !passed { failures += 1 }
    }
    private static func skip(_ name: String, _ reason: String) {
        print("NOT RUNNABLE \(name): \(reason)")
        unavailable += 1
    }
}
#endif
