"""Verify that ios/Screenshots/retake leaves no Simulator behind when it is stopped while bin/new-simulator makes it, at
any line after that, or while it deletes it, and that it names a failing xcodebuild, with simulated tools."""

import itertools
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
HANG_SECONDS = 120
# In place of bin/new-simulator and its Simulator, a file. Like the real one, it holds back a stop while it clones, then
# deletes the clone unless it has printed which it is.
NEW_SIMULATOR = """\
import os
from pathlib import Path
import sys
import time
import _ios_stops as stops

SIMULATOR = Path(os.environ["SIMULATOR"])
REACHED = Path(os.environ["REACHED"])
AT = os.environ.get("STOP_AT")


def reach(moment):
    if AT == moment:
        REACHED.touch()
        # The test deletes it once it has sent the stop.
        while REACHED.exists():
            time.sleep(0.01)
        # Longer than subprocess.run lets a stopped command go on.
        time.sleep(0.5)


stops.catch()
try:
    with stops.held():
        SIMULATOR.touch()
        reach("cloning")
    if AT == "cloning":
        # As slow as making a template, so that only a stop ends it in time.
        time.sleep(300)
    with stops.held():
        print("UDID", flush=True)
        reach("printed")
    maker = os.getpid()
    if AT == "read" and not os.fork():
        # Hold the output open past the maker's end, so that the stop comes while retake reads it.
        while os.getppid() == maker:
            time.sleep(0.01)
        reach("read")
except KeyboardInterrupt:
    if AT == "cloning":
        SIMULATOR.unlink()
    sys.exit(130)
"""
# Runs retake, and sends it a stop at the Nth line that its main runs after bin/new-simulator's end, whose line number it
# prints. It prints none when main runs fewer.
STOP_ONCE_MADE = """\
import runpy
import signal
import sys

lines, RETAKE = int(sys.argv.pop(1)), sys.argv.pop(1)


def trace(frame, event, _argument):
    global lines
    if frame.f_code.co_filename != RETAKE:
        return None
    maker = frame.f_locals.get("maker")
    if event == "line" and maker and maker.returncode is not None:
        lines -= 1
        if not lines:
            sys.settrace(None)
            print(frame.f_lineno, flush=True)
            signal.raise_signal(signal.SIGTERM)
    return trace


sys.settrace(trace)
runpy.run_path(RETAKE, run_name="__main__")
"""
# Deleting a booted Simulator takes seconds, and ending simctl meanwhile leaves it.
XCRUN = """\
if [ "$*" = "simctl delete UDID" ]; then
    if [ "$STOP_AT" = deleting ]; then
        : > "$REACHED"
        while [ -e "$REACHED" ]; do sleep 0.01; done
        sleep 0.5
    fi
    rm "$SIMULATOR"
fi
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
        for module in (SOURCE / "bin").glob("_*.py"):
            shutil.copy2(module, self.checkout / "bin")
        self.script(self.checkout / "bin/new-simulator", f"#!{sys.executable}\n{NEW_SIMULATOR}")
        self.script(self.tools / "xcrun", f"#!/bin/sh\n{XCRUN}")
        self.script(self.tools / "xcodebuild", f"#!/bin/sh\n{XCODEBUILD}")

    def script(self, path, text):
        path.write_text(text)
        path.chmod(0o755)

    def start(self, *wrapper, **environment):
        environment = {**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}", "PYTHONDONTWRITEBYTECODE": "1",
                       "SIMULATOR": str(self.simulator), "REACHED": str(self.reached), **environment}
        process = subprocess.Popen([sys.executable, *wrapper, self.checkout / "ios/Screenshots/retake"],
                                   env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                   start_new_session=True)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.stderr.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process

    def test_a_stop_while_the_simulator_is_made_or_deleted_leaves_none(self):
        for moment in ("cloning", "printed", "read", "deleting"):
            for send in (os.kill, os.killpg):
                with self.subTest(stopped=moment, send=send.__name__):
                    self.simulator.unlink(missing_ok=True)
                    process = self.start(STOP_AT=moment)
                    deadline = time.monotonic() + HANG_SECONDS
                    while not self.reached.exists():
                        self.assertLess(time.monotonic(), deadline, f"Gave up waiting for {moment}")
                        time.sleep(0.01)
                    self.assertTrue(self.simulator.exists())
                    send(process.pid, signal.SIGTERM)
                    self.reached.unlink()
                    error = process.communicate(timeout=HANG_SECONDS)[1]
                    self.assertEqual(process.returncode, 130, error)
                    self.assertFalse(self.simulator.exists(), "The Simulator was left")

    def test_a_stop_at_any_line_once_the_simulator_is_made_leaves_none(self):
        for count in itertools.count(1):
            self.simulator.unlink(missing_ok=True)
            process = self.start("-c", STOP_ONCE_MADE, str(count))
            line, error = process.communicate(timeout=HANG_SECONDS)
            if not line:
                break
            with self.subTest(line=int(line)):
                self.assertEqual(process.returncode, 130, error)
                self.assertFalse(self.simulator.exists(), "The Simulator was left")
        self.assertGreater(count, 1, error)

    def test_a_failing_xcodebuild_is_named(self):
        process = self.start(SDKROOT="/example/sdk")
        error = process.communicate(timeout=HANG_SECONDS)[1]
        self.assertIn("ios/Screenshots/retake: xcodebuild failed with status 65.", error.splitlines()[-1])
        self.assertFalse(self.simulator.exists(), "The Simulator was left")


if __name__ == "__main__":
    unittest.main()
