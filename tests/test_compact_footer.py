from pathlib import Path
import unittest

class CompactFooterTests(unittest.TestCase):
    def test_footer_is_plain_and_keeps_actions(self):
        folder = Path("AIUsageDashboard/AIUsageDashboardApp/UI/MenuBar")
        source = "\n".join(p.read_text() for p in folder.glob("MenuBarView*.swift"))
        footer = source.split("var footer: some View {", 1)[1].split("// MARK: Building blocks", 1)[0]
        self.assertNotIn(".fill(PadzyTheme.accent)", footer)
        self.assertNotIn(".frame(maxWidth: .infinity)", footer)
        self.assertIn(".keyboardActivation(action: openDashboard)", footer)
        self.assertIn('.keyboardShortcut("q")', footer)
