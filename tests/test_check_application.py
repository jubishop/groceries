"""Verify the time limits bin/check-application gives its steps, that a stop ends the running one and reaches only the
main thread, that a build's warning fails every run until it is fixed, and that on a Mac it becomes bin/check-server,
with simulated tools."""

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
# The Shared package tests step's limit in these tests.
LIMIT_SECONDS = 4
# What the check prints once every step has passed.
PASSED = "The application checks passed"
# Past any of these runs, even on a busy machine.
HANG_SECONDS = 120
BUILD = "echo 'Building for debugging...'\necho 'Build complete!'\n"
HANG = "echo 'Building for debugging...'\nexec sleep 600\n"
# Ends at once, but leaves a process running in its group that holds its output open for a minute.
LEAVE_A_PROCESS = 'echo $$ > "$0.pid"\nsleep 60 &\n' + BUILD
CLOSE_OUTPUT = BUILD + "exec sleep 600 >/dev/null 2>&1\n"
# Prints empty lines faster than the check reads them.
NEVER_QUIET = "exec /usr/bin/yes ''\n"
# Says that it runs, then takes a second to end once it is stopped.
SLOW_TO_STOP = """\
trap ': > "$0.stopping"; sleep 1; exit 1' TERM
echo $$ > "$0.pid"
while :; do sleep 0.1; done
"""
HANG_WITH_ID = 'echo $$ > "$0.pid"\n' + HANG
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
# Python loads this as it starts and makes the file THREADS names. Each thread but the main one runs first() before its
# own work, which appends a line there: the thread's name, then a tab and the name of each stop signal that could reach
# it.
THREAD_HOOK = """
import os, signal, sys, threading


def first(_frame, _event, _argument):
    sys.setprofile(None)
    reaching = {signal.SIGINT, signal.SIGTERM, signal.SIGHUP} - signal.pthread_sigmask(signal.SIG_BLOCK, ())
    with open(os.environ["THREADS"], "a") as stream:
        print(threading.current_thread().name, *sorted(sent.name for sent in reaching), sep="\\t", file=stream)


open(os.environ["THREADS"], "a").close()
threading.setprofile(first)
"""
# Python loads this as it starts. Once the check has started its first package's tests, whose command has a
# --scratch-path, it makes the file STARTED names and goes no further until a stop. bin/run-swift, which loads this too,
# goes on: paused, it would end at the stop without reaping its swift, which a container may then keep as a zombie.
START_HOOK = """
import os, subprocess, sys, time

start = subprocess.Popen.__init__


def pause_once_started(process, command, *arguments, **options):
    start(process, command, *arguments, **options)
    if "--scratch-path" in command and sys.orig_argv[1:] == ["bin/check-application"]:
        open(os.environ["STARTED"], "w").close()
        while True:
            time.sleep(0.05)


subprocess.Popen.__init__ = pause_once_started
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
        for name in ("check-application", "run-swift", "_ios_app.py", "_ios_step.py", "_checks.py", "_knowledge.py"):
            shutil.copy2(SOURCE / "bin" / name, self.checkout / "bin")
        (self.checkout / "tests/test_nothing.py").write_text(
            "import unittest\n\n\nclass Nothing(unittest.TestCase):\n    def test_nothing(self):\n        pass\n")

    def script(self, path, body):
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def start(self, build, limit=LIMIT_SECONDS, environment=None, **options):
        """Start the check with a swift that runs these shell commands, for the shared package within a limit in
        seconds, and with these environment variables added."""
        self.script(self.tools / "swift", build)
        # Without /usr/bin, where every Mac has an xcodebuild, the check runs its own steps on any system.
        environment = {**os.environ, "PATH": f"{self.tools}:/bin", "PYTHONDONTWRITEBYTECODE": "1",
                       "GROCERIES_CHECK_SHARED_MINUTES": str(limit / 60), **(environment or {})}
        # From the checkout's root, as bin/check runs it.
        process = subprocess.Popen([sys.executable, "bin/check-application"], cwd=self.checkout, env=environment,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **options)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process

    def check(self, build, **options):
        """Run the check as start() does, and return its status and output."""
        process = self.start(build, **options)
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

    def wait_for_end(self, step):
        def ended():
            try:
                os.kill(step, 0)
            except ProcessLookupError:
                return True
            return False
        self.wait_for(ended, "the step to end after its check")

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

    def test_a_stop_while_a_step_starts_ends_it(self):
        hooks, started = self.tools / "hooks", self.tools / "started"
        hooks.mkdir()
        (hooks / "sitecustomize.py").write_text(START_HOOK)
        process, step = self.start_in_build(HANG_WITH_ID,
                                            environment={"PYTHONPATH": str(hooks), "STARTED": str(started)})
        self.wait_for(started.exists, "the check to start its step")
        process.terminate()
        output = process.communicate(timeout=HANG_SECONDS)[0]
        self.assertEqual(process.returncode, 128 + signal.SIGTERM, output)
        self.wait_for_end(step)

    def test_a_step_ends_once_its_check_is_killed(self):
        process, step = self.start_in_build(HANG_WITH_ID)
        process.kill()
        process.wait(timeout=HANG_SECONDS)
        self.wait_for_end(step)

    def test_a_stop_reaches_only_the_main_thread(self):
        # Linux may give a stop to any thread that doesn't block it, which doesn't wake the main thread, where Python
        # handles it, from its wait for a step's output. The check starts no thread now; one it gains must block them.
        hooks, threads = self.tools / "hooks", self.tools / "threads"
        hooks.mkdir()
        (hooks / "sitecustomize.py").write_text(THREAD_HOOK)
        status, output = self.check(BUILD, environment={"PYTHONPATH": str(hooks), "THREADS": str(threads)})
        self.assertEqual(status, 0, output)
        # Reading the file fails if Python never loaded the hook.
        reachable = [line for line in threads.read_text().splitlines() if "\t" in line]
        self.assertEqual(reachable, [], "Start these threads with _ios_stops.start()")

    def test_a_signal_the_check_starts_with_ignored_stays_ignored(self):
        # As nohup starts it.
        process, _ = self.start_in_build(BUILD_WHEN_TOLD,
                                         preexec_fn=lambda: signal.signal(signal.SIGHUP, signal.SIG_IGN))
        os.killpg(process.pid, signal.SIGHUP)
        (self.tools / "swift.finish").touch()
        output = process.communicate(timeout=HANG_SECONDS)[0]
        self.assertEqual(process.returncode, 0, output)
        self.assertIn(PASSED, output)

    def test_a_build_that_hangs_is_stopped(self):
        status, output = self.check(HANG)
        self.assertEqual(status, 1, output)
        self.assertIn("without finishing", output)
        self.assertNotIn(PASSED, output)

    def test_a_build_that_never_stops_printing_is_stopped(self):
        status, output = self.check(NEVER_QUIET)
        self.assertEqual(status, 1, output)
        self.assertIn("without finishing", output)
        self.assertNotIn(PASSED, output)

    def test_a_build_that_hangs_after_closing_its_output_is_stopped(self):
        status, output = self.check(CLOSE_OUTPUT)
        self.assertEqual(status, 1, output)
        self.assertIn("without finishing", output)
        self.assertIn("Build complete!", output)
        self.assertNotIn(PASSED, output)

    def test_a_finished_build_whose_output_stays_open_fails_at_its_limit(self):
        status, output = self.check(LEAVE_A_PROCESS)
        self.kill_group(int((self.tools / "swift.pid").read_text()))
        self.assertEqual(status, 1, output)
        self.assertIn("without finishing", output)
        self.assertNotIn(PASSED, output)

    def test_a_warning_fails_every_run_until_it_is_fixed(self):
        for _ in range(2):
            status, output = self.check(WARN_WHEN_LINKING)
            self.assertEqual(status, 1, output)
            self.assertIn("ld: warning: search path '/example/missing' not found", output)
            self.assertIn("Shared package tests reported 1 warning(s)", output)
        status, output = self.check(BUILD)
        self.assertEqual(status, 0, output)
        # Once a build printed none, later ones keep its output again.
        self.assertNotIn("from scratch", self.check(BUILD)[1])

    def test_on_a_mac_it_becomes_the_server_check_after_its_script_tests(self):
        self.script(self.tools / "xcodebuild", "")
        self.script(self.checkout / "bin/check-server", "echo \"Process $$ runs: $*\"\n")
        process = self.start(BUILD)
        output = process.communicate(timeout=HANG_SECONDS)[0]
        self.assertEqual(process.returncode, 0, output)
        self.assertIn("==> Script tests", output)
        # In the check's own process, so that a stop of the check reaches it.
        self.assertIn(f"Process {process.pid} runs: bin/check-ios --landing --reuse", output)
        self.assertNotIn("==> Shared package tests", output)


if __name__ == "__main__":
    unittest.main()
