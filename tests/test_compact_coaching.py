"""Popover coaching ownership regression. Run with python3 -m unittest discover -s tests -p test_compact_coaching.py."""
from pathlib import Path
import unittest

APP = Path('AIUsageDashboard/AIUsageDashboardApp/UI')

class CompactCoachingTests(unittest.TestCase):
    def test_popover_has_no_full_coaching(self):
        source = (APP / 'MenuBar/MenuBarView.swift').read_text()
        self.assertNotIn('RouteNextView(', source)
        self.assertNotIn('MorningBriefing.make(', source)
        self.assertNotIn('Text(sentence)', source)
        self.assertIn('compactActionLine', source)

    def test_overview_keeps_full_route_and_unused_sentence(self):
        source = (APP / 'Overview/OverviewView.swift').read_text()
        self.assertIn('RouteNextView(suggestion: viewModel.routeSuggestion)', source)
        self.assertIn('Text(sentence)', source)
        self.assertIn('viewModel.unusedPaidPlansSentence', source)

    def test_next_reserves_quota_and_dollars_and_opens_overview(self):
        source = (APP / 'MenuBar/MenuBarView.swift').read_text()
        row = source.split('var compactActionLine: some View {')[1].split('// MARK: Body')[0]
        self.assertIn('Text(route.remaining)', row)
        self.assertIn('Text(route.name)', row)
        self.assertIn('.truncationMode(.tail)', row)
        self.assertGreaterEqual(row.count('.fixedSize()'), 4)
        self.assertIn('Button(action: openOverview)', row)
        self.assertIn('.keyboardActivation(action: openOverview)', row)
        self.assertIn('DashboardNavigator.shared.select(.overview, viewModel: viewModel)', row)
        self.assertIn('.help(suggestion.spoken)', row)
