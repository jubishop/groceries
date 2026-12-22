"""Verify the time limits bin/check-application gives its steps, with simulated tools."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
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


class StepLimitTests(unittest.TestCase):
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

    def check(self, build):
        """Run the check with a swift whose build runs these shell commands, and return its status and output."""
        self.script(self.tools / "swift", 'case "$*" in *--show-bin-path*) echo /example/bin; exit ;; esac\n' + build)
        environment = {**os.environ, "PATH": f"{self.tools}:/usr/bin:/bin", "PYTHONDONTWRITEBYTECODE": "1",
                       "GROCERIES_CHECK_SERVER_BUILD_MINUTES": str(LIMIT_SECONDS / 60)}
        result = subprocess.run([sys.executable, str(self.checkout / "bin/check-application")], env=environment,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=HANG_SECONDS)
        return result.returncode, result.stdout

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


if __name__ == "__main__":
    unittest.main()
