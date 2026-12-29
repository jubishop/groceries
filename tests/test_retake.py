"""Verify that ios/Screenshots/retake leaves no Simulator behind when it is stopped while bin/new-simulator makes it, and
that it names a failing xcodebuild, with simulated tools."""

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
# Past any of these runs, even on a busy machine.
HANG_SECONDS = 60
# In place of bin/new-simulator and its Simulator, a file. Like the real one, it holds back a stop while it clones, then
# deletes the clone unless it has printed which it is.
NEW_SIMULATOR = """\
import os
from pathlib import Path
import sys
import time
import _ios_stops as stops

SIMULATOR = Path(os.environ["SIMULATOR"])
AT = os.environ.get("STOP_AT")


def reach(moment):
    if AT == moment:
        Path(os.environ["REACHED"]).touch()
        # Longer than subprocess.run lets a stopped command go on.
        time.sleep(1)


stops.catch()
try:
    with stops.held():
        SIMULATOR.touch()
        reach("cloning")
    with stops.held():
        print("UDID", flush=True)
        reach("printed")
except KeyboardInterrupt:
    if AT == "cloning":
        SIMULATOR.unlink()
    sys.exit(130)
"""
XCRUN = """\
if [ "$*" = "simctl delete UDID" ]; then rm "$SIMULATOR"; fi
"""
# As xcodebuild ends when a test fails, unless it is given SDKROOT.
XCODEBUILD = """\
if [ -n "${SDKROOT+set}" ]; then exit 1; fi
exit 65
"""


class RetakeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="groceries retake ")
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name)
        self.checkout = base / "checkout"
        self.tools = base / "tools"
        self.simulator = base / "simulator"
        self.reached = base / "reached"
        for folder in (self.checkout / "bin", self.checkout / "ios/Screenshots", self.tools):
            folder.mkdir(parents=True)
        shutil.copy2(SOURCE / "ios/Screenshots/retake", self.checkout / "ios/Screenshots")
        shutil.copy2(SOURCE / "bin/_ios_stops.py", self.checkout / "bin")
        self.script(self.checkout / "bin/new-simulator", f"#!{sys.executable}\n{NEW_SIMULATOR}")
        self.script(self.tools / "xcrun", f"#!/bin/sh\n{XCRUN}")
        self.script(self.tools / "xcodebuild", f"#!/bin/sh\n{XCODEBUILD}")

    def script(self, path, text):
        path.write_text(text)
        path.chmod(0o755)

    def start(self, **environment):
        environment = {**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}", "PYTHONDONTWRITEBYTECODE": "1",
                       "SIMULATOR": str(self.simulator), "REACHED": str(self.reached), **environment}
        process = subprocess.Popen([sys.executable, self.checkout / "ios/Screenshots/retake"], env=environment,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                                   start_new_session=True)
        self.addCleanup(process.stderr.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process

    def test_a_stop_while_the_simulator_is_made_leaves_none(self):
        for moment in ("cloning", "printed"):
            for send in (os.kill, os.killpg):
                with self.subTest(stopped=moment, send=send.__name__):
                    self.reached.unlink(missing_ok=True)
                    self.simulator.unlink(missing_ok=True)
                    process = self.start(STOP_AT=moment)
                    deadline = time.monotonic() + HANG_SECONDS
                    while not self.reached.exists():
                        self.assertLess(time.monotonic(), deadline, "Gave up waiting for the clone")
                        time.sleep(0.01)
                    self.assertTrue(self.simulator.exists())
                    send(process.pid, signal.SIGTERM)
                    error = process.communicate(timeout=HANG_SECONDS)[1]
                    self.assertEqual(process.returncode, 130, error)
                    self.assertFalse(self.simulator.exists(), "The Simulator was left")

    def test_a_failing_xcodebuild_is_named(self):
        process = self.start(SDKROOT="/example/sdk")
        error = process.communicate(timeout=HANG_SECONDS)[1]
        self.assertIn("ios/Screenshots/retake: xcodebuild failed with status 65.", error.splitlines()[-1])
        self.assertFalse(self.simulator.exists(), "The Simulator was left")


if __name__ == "__main__":
    unittest.main()
