"""Source contract for the compact Quota row; rendered layout is a Verifier check."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
MENU = ROOT / 'AIUsageDashboard/AIUsageDashboardApp/UI/MenuBar'


class QuotaRowLabelsTests(unittest.TestCase):
    def test_healthy_quota_row_names_the_plan_without_growing(self):
        source = (MENU / 'MenuBarView+Providers.swift').read_text()
        row = source.split('func quotaRow(', 1)[1]
        self.assertIn('Text(snapshot.displayName)', row)
        self.assertIn('.lineLimit(1)', row)
        self.assertIn('.truncationMode(.tail)', row)
        self.assertIn('.frame(width: 76, alignment: .leading)', row)
        self.assertIn('.frame(minHeight: ProviderRowLayout.minHeight)', row)

    def test_warning_replaces_countdown_and_preserves_full_hover(self):
        source = (MENU / 'MenuBarView+Providers.swift').read_text()
        self.assertIn('quotaRow(snapshot, showReset: providerRunOutWarning(snapshot) == nil)', source)
        row = source.split('func quotaRow(', 1)[1]
        self.assertIn('if showReset {', row)
        self.assertIn('Text(resetText(util?.resetAt))', row)
        self.assertIn('Text(compactRunOut(snapshot))', source)
        self.assertIn('.help(rowAccessibilityValue(snapshot))', source)
        spoken = (MENU / 'MenuBarView+Quota.swift').read_text()
        self.assertIn('resets in \\(resetText(util?.resetAt))', spoken)
        self.assertIn('providerRunOutWarning(snapshot)', spoken)

    def test_no_reading_row_still_names_the_plan(self):
        source = (MENU / 'MenuBarView+Quota.swift').read_text()
        row = source.split('func nameOnlyRow(', 1)[1].split('func statusRow(', 1)[0]
        self.assertIn('Text(snapshot.displayName)', row)
        self.assertNotIn('if agentMetric == .tokens', row)
