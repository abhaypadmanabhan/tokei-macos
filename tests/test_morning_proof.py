"""Run the built Debug demo and check its permission-independent morning text.

Usage: TOKEI_PROOF_APP=/path/to/Tokei.app/Contents/MacOS/Tokei python3 tests/test_morning_proof.py
"""
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest


class MorningProofTests(unittest.TestCase):
    def test_picks_sentence_requires_the_demo_flag(self):
        app = Path(os.environ["TOKEI_PROOF_APP"])
        sentence = "You used 4 of last week's 5 morning picks."
        for picks in (False, True):
            with self.subTest(picks=picks), tempfile.TemporaryFile(mode="w+") as output:
                flags = ["-TokeiProofFixture", "demo", "-TokeiProofMorning", "YES",
                         "-TokeiProofMorningSummary", "YES", "-TokeiDemoCapacityTwoWeeks", "YES",
                         "-ApplePersistenceIgnoreState", "YES"]
                if picks:
                    flags += ["-TokeiProofMorningPicks", "YES"]
                process = subprocess.Popen([str(app), *flags], stdout=output, stderr=output)
                try:
                    deadline = time.monotonic() + 30
                    line = None
                    while time.monotonic() < deadline:
                        output.seek(0)
                        line = next((s for s in output.read().splitlines()
                                     if s.startswith("MORNING-PROOF ")), None)
                        if line is not None or process.poll() is not None:
                            break
                        time.sleep(0.1)
                    self.assertIsNotNone(line, "The demo must print its morning proof before permission checks")
                    print(f"picks={picks}: {line}", flush=True)
                    self.assertIn("Last 7 days:", line)
                    self.assertEqual(sentence in line, picks, line)
                finally:
                    if process.poll() is None:
                        process.terminate()
                        try:
                            process.wait(timeout=5)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()


if __name__ == "__main__":
    unittest.main()
