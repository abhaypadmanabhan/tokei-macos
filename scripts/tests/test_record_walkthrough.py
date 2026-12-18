import importlib.machinery
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch


path = Path(__file__).resolve().parents[1] / "record-walkthrough"
loader = importlib.machinery.SourceFileLoader("recorder", str(path))
spec = importlib.util.spec_from_loader(loader.name, loader)
recorder = importlib.util.module_from_spec(spec)
loader.exec_module(recorder)


class RecordingSafetyTests(unittest.TestCase):
    def test_encode_only_needs_no_app_or_window_helper(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "output"
            captures = Path(directory) / "captures"
            with patch.object(sys, "argv", [str(path), str(output), "--encode-only", str(captures)]), \
                 patch.object(recorder.shutil, "which", return_value="/tool"), \
                 patch.object(recorder, "debug_binary") as inspect_app, \
                 patch.object(recorder, "encode") as encode:
                recorder.main()
                inspect_app.assert_not_called()
                encode.assert_called_once_with(captures.resolve(), output.resolve())

    def test_helper_errors_stop_without_retrying(self):
        with tempfile.TemporaryDirectory() as directory:
            process = Mock(pid=123, poll=Mock(return_value=None))
            failure = Mock(returncode=1, stdout="", stderr="permission denied")
            with patch.object(recorder.subprocess, "Popen", return_value=process), \
                 patch.object(recorder.subprocess, "run", return_value=failure) as commands, \
                 patch.object(recorder.time, "sleep"):
                with self.assertRaisesRegex(RuntimeError, "Window helper failed: permission denied"):
                    recorder.record(Path("/own/Tokei"), "/authorized/hc", Path(directory), Path("/own/helper"))
                commands.assert_called_once()
                process.terminate.assert_called_once()

    def test_installed_app_is_rejected_before_inspection_or_launch(self):
        with patch.object(recorder.subprocess, "run") as run:
            with self.assertRaisesRegex(ValueError, "outside /Applications"):
                recorder.debug_binary(Path("/Applications/Tokei.app"))
            run.assert_not_called()

    def test_release_app_is_rejected_without_launch(self):
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "Tokei.app/Contents/MacOS/Tokei"
            binary.parent.mkdir(parents=True)
            binary.touch()
            with patch.object(recorder.subprocess, "run", return_value=Mock(stdout=b"release")):
                with self.assertRaisesRegex(ValueError, "No Debug DemoFixture"):
                    recorder.debug_binary(binary.parents[2])

    def test_capture_failure_stops_only_spawned_app_and_has_no_fallback(self):
        with tempfile.TemporaryDirectory() as directory:
            process = Mock(pid=123, poll=Mock(return_value=None))
            def run(command, **kwargs):
                if "/usr/sbin/screencapture" in command:
                    self.assertIn("-l456", command)
                    self.assertEqual(command[:2], ["/authorized/hc", "exec"])
                    raise subprocess.CalledProcessError(1, command)
                return Mock(returncode=0, stdout="456\n")
            with patch.object(recorder.subprocess, "Popen", return_value=process) as launch, \
                 patch.object(recorder.subprocess, "run", side_effect=run) as commands, \
                 patch.object(recorder.time, "sleep"):
                with self.assertRaises(subprocess.CalledProcessError):
                    recorder.record(Path("/own/Tokei"), "/authorized/hc", Path(directory), Path("/own/window-helper"))
                argv = launch.call_args.args[0]
                self.assertEqual(argv[argv.index("-TokeiProofFixture") + 1], "demo")
                process.terminate.assert_called_once()
                process.wait.assert_called_once()
                self.assertEqual(commands.call_count, 2)


if __name__ == "__main__":
    unittest.main()
