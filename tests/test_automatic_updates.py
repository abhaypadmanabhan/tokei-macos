"""Production Settings wiring; injected updater behavior lives in AutomaticUpdateTests."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SETTINGS = ROOT / "AIUsageDashboard/AIUsageDashboardApp/UI/Settings"


class AutomaticUpdateWiringTests(unittest.TestCase):
    def test_version_section_uses_the_live_sparkle_updater(self):
        drawer = (SETTINGS / "SettingsDrawer.swift").read_text()
        version = drawer[drawer.index("private var versionSection:"):]
        self.assertIn("AutomaticUpdateSection(updater: updater)", version)
        self.assertIn("AppDelegate.shared?.updater.updater", version)

    def test_fresh_install_explicitly_opts_out(self):
        project = (ROOT / "AIUsageDashboard/project.yml").read_text()
        self.assertIn("SUAutomaticallyUpdate: false", project)

    def test_switch_uses_the_shared_settings_style(self):
        section = (SETTINGS / "AutomaticUpdateSettings.swift").read_text()
        self.assertIn(".toggleStyle(.padzy)", section)

    def test_switch_visibility_and_binding_use_the_injected_settings(self):
        section = (SETTINGS / "AutomaticUpdateSettings.swift").read_text()
        self.assertIn("if settings.isVisible {", section)
        self.assertIn('Toggle("Install updates automatically", isOn: Binding(', section)
        self.assertIn("get: { settings.isOn }, set: { settings.isOn = $0 }", section)
        self.assertNotIn("@AppStorage", section)


if __name__ == "__main__":
    unittest.main()
