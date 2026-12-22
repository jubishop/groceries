"""Verify the time limits bin/check-application gives its steps, that a stop ends the running one, and that a build's
warning fails every run until it is fixed, with simulated tools."""

import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

SOURCE = Path(__file__).resolve().parents[1]
# The Server build step's limit in these tests, and a wait longer than it.
LIMIT_SECONDS = 4
WAIT_SECONDS = 6
# Past any of these runs, even on a busy machine.
HANG_SECONDS = 120
# What a Mac's swift wrapper prints while an unattended call waits for a build slot, and once it takes one.
WAITING = """\
echo 'swift: waiting for one of 2 build slots, held by:' >&2
echo '  pid 101 since 2026-12-21 14:02:11 PST, unattended: xcodebuild test in /example/one' >&2
echo '  pid 102 since 2026-12-21 14:09:40 PST, unattended: xcodebuild test in /example/two' >&2
echo '  It gives up after 120m00s.' >&2
"""
TOOK_SLOT = "echo 'swift: took a build slot after waiting 0m06s' >&2\n"
GAVE_UP = "echo 'swift: gave up after waiting 120m00s for one of 2 build slots' >&2\nexit 75\n"
BUILD = "echo 'Building for debugging...'\necho 'Build complete!'\n"
HANG = "echo 'Building for debugging...'\nexec sleep 600\n"
# Says that it runs, then takes a second to end once it is stopped.
SLOW_TO_STOP = """\
trap ': > "$0.stopping"; sleep 1; exit 1' TERM
echo $$ > "$0.pid"
while :; do sleep 0.1; done
"""
# Says that it runs, then builds once told to.
BUILD_WHEN_TOLD = """\
echo $$ > "$0.pid"
while [ ! -e "$0.finish" ]; do sleep 0.1; done
""" + BUILD
# Like a real build, this prints the linker's warning only when it links, which it skips once its folder holds a program.
WARN_WHEN_LINKING = """\
while [ "$1" != --scratch-path ]; do shift; done
if [ ! -e "$2/program" ]; then
    mkdir -p "$2"
    : > "$2/program"
    echo "ld: warning: search path '/example/missing' not found"
fi
echo 'Build complete!'
"""


class ApplicationCheckTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="groceries application checks ")
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name)
        self.checkout = base / "checkout"
        self.tools = base / "tools"
        for folder in (self.checkout / "bin", self.checkout / "tests", self.tools):
            folder.mkdir(parents=True)
        shutil.copy2(SOURCE / "bin/check-application", self.checkout / "bin")
        for name in ("check-clip-art", "smoke-server"):
            (self.checkout / "bin" / name).write_text("")
        self.script(self.checkout / "bin/check-ios", "echo 'iPhone checks ran'\n")
        (self.checkout / "tests/test_nothing.py").write_text(
            "import unittest\n\n\nclass Nothing(unittest.TestCase):\n    def test_nothing(self):\n        pass\n")
        # With xcodebuild on PATH, the check takes its Mac path on any system.
        self.script(self.tools / "xcodebuild", "")

    def script(self, path, body):
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def start(self, build, limit=LIMIT_SECONDS, **options):
        """Start the check with a swift whose build runs these shell commands within a limit in seconds."""
        self.script(self.tools / "swift", 'case "$*" in *--show-bin-path*) echo /example/bin; exit ;; esac\n' + build)
        # Without /usr/bin, where every Mac has an xcodebuild, a test can take the check's other path.
        environment = {**os.environ, "PATH": f"{self.tools}:/bin", "PYTHONDONTWRITEBYTECODE": "1",
                       "GROCERIES_CHECK_SERVER_BUILD_MINUTES": str(limit / 60)}
        process = subprocess.Popen([sys.executable, str(self.checkout / "bin/check-application")], env=environment,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **options)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process

    def check(self, build):
        """Run the check as start() does, and return its status and output."""
        process = self.start(build)
        output = process.communicate(timeout=HANG_SECONDS)[0]
        return process.returncode, output

    def start_in_build(self, build, **options):
        """Start the check as a terminal does, in a process group of its own, and return it with its running build's
        process ID."""
        process = self.start(build, limit=HANG_SECONDS, start_new_session=True, **options)
        started = self.tools / "swift.pid"
        self.wait_for(lambda: started.exists() and started.read_text().endswith("\n"), "the build to start")
        step = int(started.read_text())
        self.addCleanup(self.kill_group, step)
        started.unlink()
        return process, step

    def wait_for(self, condition, what):
        deadline = time.monotonic() + HANG_SECONDS
        while not condition():
            self.assertLess(time.monotonic(), deadline, f"Gave up waiting for {what}")
            time.sleep(0.05)

    def kill_group(self, group):
        try:
            os.killpg(group, signal.SIGKILL)
        except ProcessLookupError:
            pass

    def test_a_stop_ends_the_running_step(self):
        for sent in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            with self.subTest(signal=sent.name):
                # The check would inherit a signal this suite ignores, SIGHUP under nohup or SIGINT in a shell's
                # background job; it starts with the default for one handled here.
                self.addCleanup(signal.signal, sent, signal.signal(sent, lambda *_: None))
                process, step = self.start_in_build(SLOW_TO_STOP)
                os.killpg(process.pid, sent)
                stopping = self.tools / "swift.stopping"
                self.wait_for(lambda: stopping.exists() or process.poll() is not None, "the step to be stopped")
                self.assertTrue(stopping.exists(), "The check ended without stopping its step")
                # bin/check sends this after a closed terminal's SIGHUP. It can't cut the cleanup short.
                process.send_signal(signal.SIGTERM)
                output = process.communicate(timeout=HANG_SECONDS)[0]
                self.assertEqual(process.returncode, 128 + sent, output)
                with self.assertRaises(ProcessLookupError, msg="The step outlived the check"):
                    os.kill(step, 0)
                stopping.unlink()

    def test_a_signal_the_check_starts_with_ignored_stays_ignored(self):
        # As nohup starts it.
        process, _ = self.start_in_build(BUILD_WHEN_TOLD,
                                         preexec_fn=lambda: signal.signal(signal.SIGHUP, signal.SIG_IGN))
        os.killpg(process.pid, signal.SIGHUP)
        (self.tools / "swift.finish").touch()
        output = process.communicate(timeout=HANG_SECONDS)[0]
        self.assertEqual(process.returncode, 0, output)
        self.assertIn("iPhone checks ran", output)

    def test_a_wait_for_a_build_slot_does_not_count(self):
        status, output = self.check(WAITING + f"sleep {WAIT_SECONDS}\n" + TOOK_SLOT + BUILD)
        self.assertEqual(status, 0, output)
        self.assertIn("iPhone checks ran", output)
        # The run itself says what it waits for, and when it stops waiting.
        self.assertIn("swift: waiting for one of 2 build slots", output)
        self.assertIn("pid 102 since", output)
        self.assertIn("swift: took a build slot", output)
        self.assertNotIn("Build complete!", output)

    def test_a_build_that_hangs_after_its_wait_is_stopped(self):
        status, output = self.check(WAITING + TOOK_SLOT + HANG)
        self.assertEqual(status, 1, output)
        self.assertIn("without finishing", output)
        self.assertNotIn("iPhone checks ran", output)

    def test_a_build_that_hangs_without_a_wait_is_stopped(self):
        status, output = self.check(HANG)
        self.assertEqual(status, 1, output)
        self.assertIn("without finishing", output)
        self.assertNotIn("iPhone checks ran", output)

    def test_a_wait_that_gives_up_says_so(self):
        status, output = self.check(WAITING + GAVE_UP)
        self.assertEqual(status, 1, output)
        self.assertIn("gave up after waiting", output)
        self.assertIn("failed with status 75", output)
        self.assertNotIn("without finishing", output)

    def assert_warning_fails_until_fixed(self, step):
        for _ in range(2):
            status, output = self.check(WARN_WHEN_LINKING)
            self.assertEqual(status, 1, output)
            self.assertIn("ld: warning: search path '/example/missing' not found", output)
            self.assertIn(f"{step} reported 1 warning(s)", output)
        status, output = self.check(BUILD)
        self.assertEqual(status, 0, output)
        # Once a build printed none, later ones keep its output again.
        self.assertNotIn("from scratch", self.check(BUILD)[1])

    def test_a_server_build_warning_fails_every_run_until_it_is_fixed(self):
        self.assert_warning_fails_until_fixed("Server build")

    def test_a_package_test_warning_without_xcode_fails_every_run_until_it_is_fixed(self):
        (self.tools / "xcodebuild").unlink()
        self.assert_warning_fails_until_fixed("Shared package tests")


if __name__ == "__main__":
    unittest.main()
