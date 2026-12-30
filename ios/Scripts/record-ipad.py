"""Run xcodebuild and record only the marked parts of each simulator UI test."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

from ui_selection import RECORDINGS


# Only a test that got stuck takes this long. The longest one is meant for less than 60 seconds.
LIMIT = 90


def runner_tmp(device):
    # This is the disposable UITests runner's sandbox, never the owner's app.
    result = subprocess.run(
        ["xcrun", "simctl", "get_app_container", device, "tech.intrador.tailterm.uitests.xctrunner", "data"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=15,
    )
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


def record(device, destination, clips, command):
    pending = set(clips)
    recorder = markers = None
    build = subprocess.Popen(command)
    try:
        while build.poll() is None:
            if not markers or not markers.is_dir():
                markers = runner_tmp(device)
            if markers:
                try:
                    report_stop(device, markers)
                except (OSError, subprocess.SubprocessError) as problem:
                    print("No report:", type(problem).__name__, flush=True)
            if markers and not recorder:
                for clip in pending:
                    if not (markers / f"tailterm-{clip}-start").is_file():
                        continue
                    stop = markers / f"tailterm-{clip}-stop"
                    if stop.exists():
                        raise RuntimeError("Missed the recording window")
                    raw = Path.cwd() / (clip + ".mp4")
                    raw.unlink(missing_ok=True)  # from the other family
                    recorder = subprocess.Popen(["xcrun", "simctl", "io", device, "recordVideo", "--codec=h264", str(raw)])
                    deadline = time.monotonic() + LIMIT
                    break
            if recorder:
                if stop.is_file():
                    recorder.send_signal(signal.SIGINT)
                    if recorder.wait(timeout=20) not in (0, 130, -signal.SIGINT) or not raw.is_file():
                        raise RuntimeError("Simulator video recording failed")
                    pending.remove(clip)
                    recorder = None
                elif time.monotonic() > deadline:
                    raise RuntimeError(f"Recording window exceeded {LIMIT} seconds")
            time.sleep(0.2 if markers else 1)
        status = build.wait()
        if status and not (status == 65 and os.getenv("MAC_RESULTS")):
            sys.exit(status)
        if pending and not status:
            raise RuntimeError(f"Missing recordings: {sorted(pending)}")
    finally:
        for process in [recorder, build]:
            if process and process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()

    # Completed clips can still prove other classes in a failed invocation.
    for clip in clips:
        if clip not in pending:
            name = clip + ".mp4"
            compress(Path.cwd() / name, Path(destination) / name)
    if status:
        sys.exit(status)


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
    record(sys.argv[1], sys.argv[2], clips, sys.argv[3:])
