#!/usr/bin/env python3
"""Exercise the real build script with isolated tools; never access signing keys."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'build-app.sh'


class BuildAppTests(unittest.TestCase):
    def run_build(self, release=False, sign_failure=False, build_failure=False):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        (root / 'scripts').mkdir()
        (root / 'scripts/build-app.sh').write_bytes(SCRIPT.read_bytes())
        (root / 'scripts/verify-app.sh').write_text('exit 0\n')
        bin_dir = root / 'bin'
        bin_dir.mkdir()
        stubs = {
            'security': 'echo \'1) ABC "Developer ID Application: Test"\'\n',
            'codesign': 'echo "codesign $*" >> "$TRACE"\n'
                        'if [ "$SIGN_FAIL" = 1 ]; then echo "stub signing: interaction unavailable" >&2; exit 9; fi\n',
            'xcodegen': 'echo xcodegen >> "$TRACE"\n',
            'xcodebuild': 'echo "xcodebuild $*" >> "$TRACE"\n'
                          'echo "early build stdout"\n'
                          'if [ "$BUILD_FAIL" = 1 ]; then echo "error: stub early build failure"; fi\n'
                          'for i in {1..100}; do echo "later output $i"; done\n'
                          'if [ "$BUILD_FAIL" = 1 ]; then exit 65; fi\n',
            'ditto': 'mkdir -p "$2"\n',
        }
        for name, body in stubs.items():
            tool = bin_dir / name
            tool.write_text('#!/bin/bash\n' + body)
            tool.chmod(0o755)
        trace = root / 'trace'
        env = dict(os.environ, PATH=str(bin_dir) + ':' + os.environ['PATH'],
                   TOKEI_RELEASE=str(int(release)), SIGN_FAIL=str(int(sign_failure)),
                   BUILD_FAIL=str(int(build_failure)), TRACE=str(trace))
        result = subprocess.run(['bash', str(root / 'scripts/build-app.sh')], env=env,
                                capture_output=True, text=True)
        return result, trace.read_text(), root

    def test_release_signing_failure_stops_before_build(self):
        result, trace, _ = self.run_build(release=True, sign_failure=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('stub signing: interaction unavailable', result.stdout + result.stderr)
        self.assertNotIn('xcodebuild', trace)
        self.assertNotIn('xcodegen', trace)

    def test_build_failure_retains_full_log_and_reports_error(self):
        result, _, root = self.run_build(build_failure=True)
        self.assertEqual(result.returncode, 65)
        self.assertIn('error: stub early build failure', result.stdout + result.stderr)
        logs = list((root / 'build').glob('**/xcodebuild.log'))
        self.assertEqual(len(logs), 1)
        log = logs[0].read_text()
        self.assertIn('early build stdout', log)
        self.assertIn('error: stub early build failure', log)
        self.assertIn('later output 100', log)

    def test_local_build_keeps_adhoc_settings_without_probe(self):
        result, trace, _ = self.run_build()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('--sign', trace)
        self.assertIn('CODE_SIGN_IDENTITY=-', trace)
        self.assertIn('ENABLE_HARDENED_RUNTIME=NO', trace)

    def test_release_build_keeps_identity_and_runtime(self):
        result, trace, _ = self.run_build(release=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('CODE_SIGN_IDENTITY=Developer ID Application: Test', trace)
        self.assertIn('ENABLE_HARDENED_RUNTIME=YES', trace)
        self.assertLess(trace.index('codesign --force'), trace.index('xcodebuild'))


if __name__ == '__main__':
    unittest.main()
