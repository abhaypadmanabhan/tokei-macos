"""Exercise the navigator's production request methods without launching account services.
Run on M4: python3 -m unittest discover -s tests -p test_notification_overview.py
"""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

APP = Path('AIUsageDashboard/AIUsageDashboardApp')


def method(source, name):
    match = re.search(r'    func ' + name + r'\([^\n]*\) \{', source)
    if not match:
        return ''
    start = match.start()
    end = match.end()
    depth = 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


class NotificationOverviewTests(unittest.TestCase):
    def test_handled_request_does_not_replay_on_second_mount(self):
        source = (APP / 'App/DashboardNavigator.swift').read_text()
        fields = '\n'.join(re.findall(
            r'^    (?:@Published private\(set\) |private )var (?:notificationOverviewRequest|notificationOverviewSequence)[^\n]*',
            source, re.M))
        fields = fields.replace('@Published private(set) ', '').replace('private var', 'var')
        show = method(source, 'showNotificationOverview')
        handled = method(source, 'handledNotificationOverview')
        # Old code has no acknowledgement, so mount completion leaves the request pending.
        if not handled:
            handled = 'func handledNotificationOverview(_ request: Int) {}'
        program = '''
enum Tab { case overview }
class DashboardViewModel {}
class Navigator {
FIELDS
func select(_ tab: Tab, viewModel: DashboardViewModel) {}
SHOW
HANDLED
}
let navigator = Navigator()
let model = DashboardViewModel()
navigator.showNotificationOverview(viewModel: model)
let firstMount = navigator.notificationOverviewRequest
precondition(firstMount > 0)
navigator.handledNotificationOverview(firstMount)
precondition(navigator.notificationOverviewRequest == 0, "second mount must not replay handled request")
navigator.showNotificationOverview(viewModel: model)
let secondClick = navigator.notificationOverviewRequest
precondition(secondClick > firstMount, "later clicks need a fresh task identity")
navigator.handledNotificationOverview(firstMount)
precondition(navigator.notificationOverviewRequest == secondClick, "stale completion must not clear new click")
navigator.handledNotificationOverview(secondClick)
precondition(navigator.notificationOverviewRequest == 0)
'''.replace('FIELDS', fields).replace('SHOW', show).replace('HANDLED', handled)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'main.swift'
            path.write_text(program)
            result = subprocess.run(['swift', str(path)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_scroll_completion_acknowledges_the_handled_request(self):
        overview = (APP / 'UI/Overview/OverviewView.swift').read_text()
        dashboard = (APP / 'UI/Dashboard/DashboardView.swift').read_text()
        self.assertIn('onRouteRequestHandled: navigator.handledNotificationOverview', dashboard)
        self.assertLess(overview.index('proxy.scrollTo("notification-route"'),
                        overview.index('onRouteRequestHandled(routeRequest)'))


if __name__ == '__main__':
    unittest.main()
