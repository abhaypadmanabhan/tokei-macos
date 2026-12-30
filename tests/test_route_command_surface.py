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

    def test_overview_exposes_copy_command_without_expanding_the_popover(self):
        overview = (UI / "Overview/OverviewView.swift").read_text()
        route = (UI / "Components/RouteNextView.swift").read_text()
        menu = "\n".join(p.read_text() for p in (UI / "MenuBar").glob("*.swift"))
        self.assertIn("RouteNextView(suggestion: viewModel.routeSuggestion)", overview)
        self.assertIn("var compact = false", route)
        self.assertIn("if !compact, let command = suggestion.copyCommand {", route)
        action = route.split("if !compact, let command = suggestion.copyCommand {", 1)[1].split("}", 1)[0]
        self.assertIn("RouteCommandButton(command: command, providerName: suggestion.title)", action)
        self.assertNotIn("RouteNextView(", menu)


if __name__ == "__main__":
    unittest.main()
