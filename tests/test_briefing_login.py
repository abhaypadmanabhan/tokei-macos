"""Settings wiring checks; injected service behavior lives in LoginItemTests."""
from pathlib import Path
import unittest

SETTINGS = Path("AIUsageDashboard/AIUsageDashboardApp/UI/Settings")


class BriefingLoginWiringTests(unittest.TestCase):
    def test_popover_offers_login_and_reuses_settings_recovery(self):
        menu = Path("AIUsageDashboard/AIUsageDashboardApp/UI/MenuBar/MenuBarView.swift").read_text()
        self.assertIn("briefingLoginLine", menu)
        prompt = Path("AIUsageDashboard/AIUsageDashboardApp/UI/MenuBar/MenuBarView+Login.swift").read_text()
        self.assertIn('Text("The morning briefing needs Tokei running.")', prompt)
        self.assertIn('Button("Open at login") { loginItem.answerPopoverOffer(enable: true) }', prompt)
        self.assertIn('Button("Not now") { loginItem.answerPopoverOffer(enable: false) }', prompt)
        self.assertIn("wasteLinePresent: viewModel.unusedPaidPlansSentence != nil", prompt)
        self.assertIn("LoginItemFailureRow(loginItem: loginItem)", prompt)
        self.assertIn("LoginItemApprovalRow(loginItem: loginItem)", prompt)

    def test_popover_login_stack_fills_width_before_adding_row_padding(self):
        prompt = Path("AIUsageDashboard/AIUsageDashboardApp/UI/MenuBar/MenuBarView+Login.swift").read_text()
        self.assertRegex(
            prompt,
            r"\}\s*\.frame\(maxWidth: \.infinity, alignment: \.leading\)"
            r"\s*\.padding\(\.horizontal, 16\)",
        )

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
