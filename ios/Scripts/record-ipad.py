"""Run xcodebuild and record only the marked parts of each simulator UI test."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

from ui_selection import RECORDINGS


# Only a test that got stuck takes this long. The longest one is meant for less than 60 seconds.
LIMIT = 90
LOOKUP_TIMEOUT = 15
START_TIMEOUT = 30
STOP_TIMEOUT = 20
TERMINATE_TIMEOUT = 10


def runner_tmp(device):
    # This is the disposable UITests runner's sandbox, never the owner's app.
    try:
        result = subprocess.run(
            ["xcrun", "simctl", "get_app_container", device, "tech.intrador.tailterm.uitests.xctrunner", "data"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=LOOKUP_TIMEOUT,
        )
    except subprocess.TimeoutExpired:
        # subprocess.run has already killed and reaped the lookup.
        return None
    except OSError:
        return None
    if result.returncode == 0 and result.stdout.strip():
        return Path(result.stdout.strip()) / "tmp"


def report_stop(device, markers):
    """A UI test failed and left the app as it was. Print where its main thread is, once."""
    marker = markers / "tailterm-failed"
    if not marker.is_file():
        return
    marker.unlink()
    jobs = subprocess.run(["xcrun", "simctl", "spawn", device, "launchctl", "list"],
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=15).stdout
    pid = next((line.split()[0] for line in jobs.splitlines()
                if "UIKitApplication:tech.intrador.tailterm.teste[" in line and line.split()[0].isdigit()), None)
    if not pid:
        return print("The app is not running", flush=True)
    text = subprocess.run(["sample", pid, "2", "-mayDie"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          text=True, timeout=60).stdout
    graph = text.partition("Call graph:")[2].partition("Total number in stack")[0].splitlines()
    print("Where the app is after the failure:")
    print("\n".join(line[:220] for line in graph[:140]), flush=True)


def reap(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=TERMINATE_TIMEOUT)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


class Recording:
    def __init__(self, markers, clip):
        self.markers = markers
        self.clip = clip
        self.raw = Path.cwd() / (clip + ".mp4")
        self.output = None
        self.process = None
        self.offset = 0
        self.line = b""
        self.ready = False

    def marker(self, phase):
        return self.markers / f"tailterm-{self.clip}-{phase}"

    def start(self, device):
        self.raw.unlink(missing_ok=True)
        self.output = tempfile.TemporaryFile()
        self.process = subprocess.Popen(
            ["xcrun", "simctl", "io", device, "recordVideo", "--codec=h264", str(self.raw)],
            stdout=self.output, stderr=subprocess.STDOUT,
        )
        self.deadline = time.monotonic() + START_TIMEOUT

    def read_output(self):
        # A separate read offset lets simctl continue writing, even while it closes the movie.
        data = os.pread(self.output.fileno(), 65536, self.offset)
        self.offset += len(data)
        if data:
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
        lines = (self.line + data).split(b"\n")
        self.line = lines.pop()
        return any(line.strip() == b"Recording started" for line in lines)

    def poll(self):
        started = self.read_output()
        if self.marker("unavailable").exists():
            raise RuntimeError("The test runner gave up waiting for recording")
        if self.process.poll() is not None:
            raise RuntimeError("Simulator video recording failed")
        if self.ready and time.monotonic() > self.deadline:
            raise RuntimeError(f"Recording window exceeded {LIMIT} seconds")
        if self.marker("stop").is_file():
            if not self.ready:
                raise RuntimeError("Recording stopped before it started")
            self.process.send_signal(signal.SIGINT)
            if self.process.wait(timeout=STOP_TIMEOUT) not in (0, 130, -signal.SIGINT) or not self.raw.is_file():
                raise RuntimeError("Simulator video recording failed")
            return True
        if not self.ready and started:
            self.marker("ready").touch()
            self.ready = True
            self.deadline = time.monotonic() + LIMIT
        if not self.ready and time.monotonic() > self.deadline:
            raise RuntimeError("Simulator video recording did not start")
        return False

    def close(self):
        try:
            if self.process:
                reap(self.process)
        finally:
            if self.output:
                with self.output:
                    self.read_output()
                self.output = None


def record(device, destination, clips, command):
    pending = set(clips)
    completed = set()
    recorder = markers = None
    build = subprocess.Popen(command, env=dict(os.environ, TEST_RUNNER_TAILTERM_CLIPS=",".join(clips)))
    try:
        while True:
            running = build.poll() is None
            # A failed test is still reported after the last clip, until the build ends.
            if not recorder and not running:
                break
            if running and (not markers or not markers.is_dir()):
                markers = runner_tmp(device)
            if markers:
                try:
                    report_stop(device, markers)
                except (OSError, subprocess.SubprocessError) as problem:
                    print("No report:", type(problem).__name__, flush=True)
            if markers and not recorder:
                for clip in clips:
                    if clip in pending and (markers / f"tailterm-{clip}-start").is_file():
                        recorder = Recording(markers, clip)
                        break
            if recorder:
                finished = False
                try:
                    if recorder.process is None:
                        if recorder.marker("stop").exists():
                            raise RuntimeError("Missed the recording window")
                        recorder.start(device)
                    finished = recorder.poll()
                    if finished:
                        completed.add(recorder.clip)
                except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                    if isinstance(error, subprocess.TimeoutExpired):
                        error = "Simulator video recording did not stop"
                    print(f"{recorder.clip}: {error}", flush=True)
                    try:
                        recorder.marker("unavailable").touch()
                    except OSError:
                        pass  # The runner can also leave its bounded wait on its own.
                    finished = True
                if finished or not running:
                    recorder.close()
                    pending.remove(recorder.clip)
                    recorder = None
            wait_for_build(build, 0.2 if markers else 1)
        status = build.wait()
    finally:
        try:
            if recorder:
                recorder.close()
        finally:
            reap(build)

    if status and not (status == 65 and os.getenv("MAC_RESULTS")):
        sys.exit(status)

    missing = set(clips)
    for clip in clips:
        name = clip + ".mp4"
        movie = destination / name
        try:
            movie.unlink(missing_ok=True)
            if clip in completed:
                with tempfile.TemporaryDirectory(dir=destination) as folder:
                    compressed = Path(folder) / name
                    compress(Path.cwd() / name, compressed)
                    compressed.replace(movie)
                missing.remove(clip)
        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
            print(f"{clip}: {error}", flush=True)
    if missing:
        print(f"Missing recordings: {sorted(missing)}", flush=True)
        incomplete = os.getenv("TAILTERM_INCOMPLETE_RECORDINGS")
        if not status and incomplete:
            Path(incomplete).write_text(", ".join(sorted(missing)) + "\n")
        if not status:
            sys.exit(1)
    if status:
        sys.exit(status)


def wait_for_build(build, timeout):
    try:
        build.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        pass


def compress(raw, destination):
    for preset in ["Preset1280x720", "Preset960x540", "Preset640x480", "PresetMediumQuality", "PresetLowQuality"]:
        subprocess.run(["avconvert", "--source", str(raw), "--preset", preset,
                        "--output", destination, "--replace"], check=True, timeout=90)
        if 0 < Path(destination).stat().st_size <= 3_900_000:
            return
    raise RuntimeError("Recording exceeded 3.9 MB after compression")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    clips = os.environ["TAILTERM_CLIPS"].split(",")
    # A draft can ask for part of one family's list, never for an unknown clip.
    if len(set(clips)) != len(clips) or not any(set(clips) <= set(known) for known in RECORDINGS.values()):
        raise ValueError("Unexpected recording list")
    record(sys.argv[1], Path(sys.argv[2]), clips, sys.argv[3:])
