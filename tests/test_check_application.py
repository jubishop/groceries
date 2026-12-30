"""Verify the time limits bin/check-application gives its steps, that a stop ends the running one and reaches only the
main thread, that a build's warning fails every run until it is fixed, that bin/check-ios builds on the server build,
and that a pass of the server's build and smoke test is reused until a file they read changes, with simulated tools."""

import json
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
BUILD_PROGRAM = """\
while [ "$1" != --scratch-path ]; do shift; done
mkdir -p "$2"
: > "$2/program"
"""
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
# Python loads this as it starts. Once the check has started its server build, which alone gets a --scratch-path, it
# makes the file STARTED names and goes no further until a stop.
START_HOOK = """
import os, subprocess, time

start = subprocess.Popen.__init__


def pause_once_started(process, command, *arguments, **options):
    start(process, command, *arguments, **options)
    if "--scratch-path" in command:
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
        for name in ("check-application", "_ios_app.py", "_ios_step.py", "_checks.py", "_knowledge.py"):
            shutil.copy2(SOURCE / "bin" / name, self.checkout / "bin")
        (self.checkout / "bin/smoke-server").write_text("")
        self.script(self.checkout / "bin/check-ios", "echo 'iPhone checks ran'\n")
        (self.checkout / "tests/test_nothing.py").write_text(
            "import unittest\n\n\nclass Nothing(unittest.TestCase):\n    def test_nothing(self):\n        pass\n")
        # With xcodebuild on PATH, the check takes its Mac path on any system.
        self.script(self.tools / "xcodebuild", "")
        # The check reads the package versions from the files these settings name, once Git tracks them.
        settings = {"project": "ios/App.xcodeproj", "packageTests": ["server"]}
        (self.checkout / ".project-starter.json").write_text(json.dumps({"bundles": {"ios-app": settings}}))
        self.versions = self.checkout / "server/Package.resolved"
        self.versions.parent.mkdir()
        self.versions.write_text("1.0.0\n")
        # The server builds on AppSync only through the shared package.
        for package, manifest in (("server", '.package(path: "../shared")'),
                                  ("shared", '.package(path: "../Packages/AppSync")'), ("Packages/AppSync", "")):
            folder = self.checkout / package
            folder.mkdir(parents=True, exist_ok=True)
            (folder / "Package.swift").write_text(manifest)
        (self.tools / "git").symlink_to(shutil.which("git"))
        (self.checkout / ".gitignore").write_text("build/\n.build/\n")
        self.git("init", "--quiet")
        self.git("add", "server/Package.resolved")

    def git(self, *command):
        # Git's hooks export variables that would name another repository, and the user's own configuration may add
        # hooks and signing.
        environment = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", *command],
                       cwd=self.checkout, env={**environment, "GIT_CONFIG_GLOBAL": os.devnull}, check=True)

    def script(self, path, body):
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def start(self, build, limit=LIMIT_SECONDS, environment=None, **options):
        """Start the check with a swift whose build runs these shell commands within a limit in seconds, and with these
        environment variables added."""
        self.script(self.tools / "swift", 'case "$*" in *--show-bin-path*) echo /example/bin; exit ;; esac\n' + build)
        # Without /usr/bin, where every Mac has an xcodebuild, a test can take the check's other path.
        environment = {**os.environ, "PATH": f"{self.tools}:/bin", "PYTHONDONTWRITEBYTECODE": "1",
                       "GROCERIES_CHECK_SERVER_BUILD_MINUTES": str(limit / 60), **(environment or {})}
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
        self.wait_for(started.exists, "the check to start its build")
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
        # The wait for a build slot starts the build's time limit a second time.
        status, output = self.check(WAITING + TOOK_SLOT + BUILD,
                                    environment={"PYTHONPATH": str(hooks), "THREADS": str(threads)})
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

    def test_a_build_that_never_stops_printing_is_stopped(self):
        status, output = self.check(NEVER_QUIET)
        self.assertEqual(status, 1, output)
        self.assertIn("without finishing", output)
        self.assertNotIn("iPhone checks ran", output)

    def test_a_build_that_hangs_after_closing_its_output_is_stopped(self):
        status, output = self.check(CLOSE_OUTPUT)
        self.assertEqual(status, 1, output)
        self.assertIn("without finishing", output)
        self.assertIn("Build complete!", output)
        self.assertNotIn("iPhone checks ran", output)

    def test_a_finished_build_whose_output_stays_open_fails_at_its_limit(self):
        status, output = self.check(LEAVE_A_PROCESS)
        self.kill_group(int((self.tools / "swift.pid").read_text()))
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

    def test_the_ios_check_builds_on_the_server_build(self):
        # What bin/check-ios does before the server's tests.
        self.script(self.checkout / "bin/check-ios", f"""exec '{sys.executable}' - <<'END'
import sys
sys.path.insert(0, "bin")
import _ios_app as app
builds = app.XCODE_OUTPUT / "packages/server"
app.prepare_builds(builds, app.settings("project", "packageTests"))
print("The iPhone checks build on:", *(path.name for path in builds.glob("*")))
END
""")
        status, output = self.check(BUILD_PROGRAM)
        self.assertEqual(status, 0, output)
        self.assertNotIn("from scratch", output)
        self.assertIn("The iPhone checks build on: program", output)
        # An updated package starts the build over once, before the server's build and not again after it.
        self.versions.write_text("1.0.1\n")
        status, output = self.check(BUILD_PROGRAM)
        self.assertEqual(status, 0, output)
        self.assertEqual(output.count("from scratch"), 1, output)
        self.assertLess(output.index("from scratch"), output.index("==> Server build"), output)
        self.assertIn("The iPhone checks build on: program", output)

    def commit(self):
        self.git("add", "--all")
        self.git("commit", "--quiet", "--message", "Change")

    def assert_server_steps(self, ran):
        """Run the check and report whether it built the server and ran its smoke test, returning its output."""
        status, output = self.check(BUILD)
        self.assertEqual(status, 0, output)
        for step in ("==> Server build", "==> Server smoke test"):
            (self.assertIn if ran else self.assertNotIn)(step, output)
        self.assertIn("iPhone checks ran", output)
        return output

    def test_a_server_pass_is_reused_until_a_file_it_covers_changes(self):
        def use_tools(xcode):
            self.script(self.tools / "xcodebuild", f"echo 'Xcode {xcode}'\n")
        use_tools("27.3")
        self.script(self.tools / "sw_vers", "echo 27.0\n")
        self.commit()
        self.assert_server_steps(ran=True)
        app = self.checkout / "ios/App.swift"
        app.parent.mkdir()
        app.write_text("// Changed\n")
        self.commit()
        output = self.assert_server_steps(ran=False)
        self.assertRegex(output, r"already passed .* with Xcode 27\.3; macOS 27\.0; .* at \d{4}-\d\d-\d\dT")
        for name in ("server/Sources/main.swift", "Packages/AppSync/Sources/Wire.swift", "bin/smoke-server",
                     ".project-starter.json"):
            with self.subTest(changed=name):
                changed = self.checkout / name
                changed.parent.mkdir(parents=True, exist_ok=True)
                changed.write_text((changed.read_text() if changed.exists() else "") + "\n")
                # A pass of uncommitted changes isn't recorded, so their commit runs both again.
                self.assert_server_steps(ran=True)
                self.commit()
                self.assert_server_steps(ran=True)
                self.assert_server_steps(ran=False)
        use_tools("27.4")
        self.assert_server_steps(ran=True)

    def test_a_package_test_warning_without_xcode_fails_every_run_until_it_is_fixed(self):
        (self.tools / "xcodebuild").unlink()
        self.assert_warning_fails_until_fixed("Shared package tests")


if __name__ == "__main__":
    unittest.main()
