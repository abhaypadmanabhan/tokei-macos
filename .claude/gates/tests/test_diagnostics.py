"""Exercise the gate without Xcode; no builds or provider accounts required."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class DiagnosticsTests(unittest.TestCase):
    def test_failure_surfaces_early_output_and_bundle_messages(self):
        gates = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'AIUsageDashboard').mkdir()
            binaries = root / 'bin'
            binaries.mkdir()
            commands = {
                'mktemp': '/usr/bin/mktemp -d "$FIXTURE_ROOT/result.XXXXXX"',
                'git': 'echo "$FIXTURE_ROOT"',
                'xcodegen': 'exit 0',
                'xcodebuild': "echo 'Expected rendered online sync, got empty'; i=0; while [ $i -lt 100 ]; do echo noise; i=$((i+1)); done; exit 65",
                'xcrun': 'case "$*" in *"get test-results"*) echo "ASSERTION: hosted probe failed"; exit 1;; esac',
            }
            for name, body in commands.items():
                executable = binaries / name
                executable.write_text('#!/bin/bash\n' + body + '\n')
                executable.chmod(0o755)
            env = dict(os.environ, PATH=str(binaries) + ':' + os.environ['PATH'],
                       FIXTURE_ROOT=str(root), TMPDIR=str(root))
            result = subprocess.run(['bash', str(gates / 'test.sh')], env=env,
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn('Expected rendered online sync, got empty', result.stderr)
            self.assertIn('ASSERTION: hosted probe failed', result.stderr)
            self.assertIn('FAIL tests failed', result.stderr)


if __name__ == '__main__':
    unittest.main()
