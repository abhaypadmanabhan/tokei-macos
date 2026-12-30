"""Settings wiring checks; injected service behavior lives in LoginItemTests."""
from pathlib import Path
import unittest

SETTINGS = Path("AIUsageDashboard/AIUsageDashboardApp/UI/Settings")


class BriefingLoginWiringTests(unittest.TestCase):
    def test_both_sections_receive_the_drawers_login_item(self):
        drawer = (SETTINGS / "SettingsDrawer.swift").read_text()
        self.assertIn("MorningBriefingSection(loginItem: loginItem)", drawer)
        self.assertIn("LaunchAtLoginSection(loginItem: loginItem)", drawer)
        sections = (SETTINGS / "SettingsSections.swift").read_text()
        self.assertNotIn("SMAppService.mainApp", sections)

    def test_briefing_offers_the_explicit_login_action(self):
        sections = (SETTINGS / "SettingsSections.swift").read_text()
        self.assertIn("Tokei has to be open to brief you. It won't open by itself after a restart.", sections)
        self.assertIn('Button("Open at login") { loginItem.setEnabled(true) }', sections)


if __name__ == "__main__":
    unittest.main()
