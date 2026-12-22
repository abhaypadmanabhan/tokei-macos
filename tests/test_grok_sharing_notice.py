"""View wiring regression; run with python3 -m unittest discover -s tests -p test_grok_sharing_notice.py."""
from pathlib import Path
import unittest

APP = Path("AIUsageDashboard/AIUsageDashboardApp")

class GrokSharingNoticeTests(unittest.TestCase):
    def test_detail_surfaces_only_unknown_notice_once_in_neutral_style(self):
        source = (APP / "UI/ProviderDetail/ProviderDetailView.swift").read_text()
        body = source.split("private var scrollingBody: some View", 1)[1].split("private var nonInfoWarnings", 1)[0]
        self.assertEqual(body.count("                headerWithSharingNotice\n"), 1)
        helpers = (APP / "UI/ProviderDetail/ProviderDetailView+Helpers.swift").read_text()
        self.assertEqual(helpers.count("            grokSharingNotice\n"), 1)
        notice = (APP / "UI/ProviderDetail/ProviderDetailView+Helpers.swift").read_text().split("var grokSharingNotice: some View", 1)[1].split("// MARK:", 1)[0]
        self.assertIn("snapshot.warnings.contains", notice)
        self.assertIn("$0.level == .info", notice)
        self.assertIn("$0.message == SharedQuotaPool.unknownGrokFamilyNotice", notice)
        self.assertEqual(notice.count("Text(SharedQuotaPool.unknownGrokFamilyNotice)"), 1)
        self.assertIn(".foregroundColor(PadzyTheme.ink3)", notice)
        self.assertNotIn("ForEach", notice)
        self.assertIn("snapshot.warnings.filter { $0.level != .info }", source)

    def test_unknown_fixture_carries_separate_readings(self):
        source = (APP / "App/DemoFixture.swift").read_text()
        self.assertIn('if variant == "unknown" { return unknownSharingSnapshots', source)
        variant = (APP / "App/DemoFixture+Empty.swift").read_text()
        self.assertIn("SharedQuotaPool.unknownGrokFamilyNotice", variant)
        self.assertIn('isGrok ? "grok_build_credits" : "cursor_auto"', variant)
