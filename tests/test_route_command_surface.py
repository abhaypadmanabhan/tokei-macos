"""Keep the routing command reachable from a shipped screen."""
from pathlib import Path
import unittest

UI = Path("AIUsageDashboard/AIUsageDashboardApp/UI")


class RouteCommandSurfaceTests(unittest.TestCase):
    def test_popover_offers_start_beside_next_with_copy_in_its_menu(self):
        menu = (UI / "MenuBar/MenuBarView.swift").read_text()
        self.assertIn("RouteStartButton(suggestion: suggestion)", menu)
        start = (UI / "Components/RouteStartButton.swift").read_text()
        self.assertIn('Button("Start")', start)
        self.assertIn('Button("Change project folder…")', start)
        self.assertIn('Button("Copy command")', start)
        self.assertIn("RouteTerminalLaunch", start)
        self.assertNotIn("NSAppleScript", start)

    def test_start_offers_installed_terminal_picker_and_uses_its_choice(self):
        start = (UI / "Components/RouteStartButton.swift").read_text()
        self.assertIn('Picker("Open in", selection: terminalSelection)', start)
        self.assertIn("if installedTerminals.count > 1", start)
        self.assertIn("ForEach(installedTerminals", start)
        self.assertIn("RouteTerminalChoice.selected", start)
        self.assertIn("selectedTerminal.rawValue", start)
        self.assertNotIn('withBundleIdentifier: "com.apple.Terminal"', start)
        self.assertIn("withApplicationAt: terminal", start)

    def test_overview_offers_shared_start_with_copy_fallback_only_for_top_recommendation(self):
        overview = (UI / "Overview/OverviewView.swift").read_text()
        route = (UI / "Components/RouteNextView.swift").read_text()
        menu = "\n".join(p.read_text() for p in (UI / "MenuBar").glob("*.swift"))
        self.assertIn("RouteNextView(suggestion: viewModel.routeSuggestion)", overview)
        self.assertIn("var compact = false", route)
        self.assertIn("if !compact, let command = suggestion.copyCommand {", route)
        action = route.split("if !compact, let command = suggestion.copyCommand {", 1)[1].split("}", 1)[0]
        self.assertIn("RouteStartButton(suggestion: suggestion, showsCopyFallback: true)", action)
        self.assertNotIn("RouteCommandButton(", action)
        runners_up = route.split("private func line(for", 1)[1].split("/// Owns transient", 1)[0]
        self.assertNotIn("RouteStartButton", runners_up)
        start = (UI / "Components/RouteStartButton.swift").read_text()
        self.assertIn("var showsCopyFallback = false", start)
        self.assertIn("if let launch {", start)
        self.assertIn("} else if showsCopyFallback, let command = suggestion.copyCommand {", start)
        self.assertIn("RouteCommandButton(command: command, providerName: suggestion.title)", start)
        self.assertIn("guard suggestion.copyCommand != nil, let provider = suggestion.target else { return nil }", start)
        self.assertIn("return launch.isAvailable ? launch : nil", start)
        self.assertIn(r'.accessibilityLabel("Start \(suggestion.title) in \(selectedTerminal.name)")', start)
        self.assertNotIn("RouteNextView(", menu)


if __name__ == "__main__":
    unittest.main()
