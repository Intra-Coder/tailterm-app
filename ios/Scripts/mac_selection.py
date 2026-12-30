"""Decide on Linux whether the tested tree needs the iOS app runner."""
import json
import os
import re
import subprocess
import sys
import urllib.parse
import urllib.request
from pathlib import Path


WORKFLOW = ".github/workflows/ios.yml"
PROJECT = "ios/project.yml"
APP = ("ios/App/", "ios/AppTests/", "ios/Resources/", "ios/UITests/")
# Entry points in ios.yml and the scripts they invoke (including the Mac self-test).
SCRIPTS = {"ios/Scripts/" + name for name in (
    "check.sh", "project.sh", "test-ci.sh", "simulator.py", "simulator-owner.py",
    "record-ipad.py", "ui_selection.py", "mac_results.py", "directory-tests.awk", "contact-sheets.swift",
    "extract-sheets.py",
)}


# Only literal remote pins are known not to reference repository files.
REMOTE = r"(?:https?://|ssh://|git://|git@[\w.-]+:)[\w./:@~-]+"
REVISION = r"[0-9a-fA-F]{40}"
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][\w.+-]+)?"
PINNED = re.compile(
    rf'\.package\s*\(\s*url\s*:\s*"{REMOTE}"\s*,\s*'
    rf'(?:revision\s*:\s*"{REVISION}"|exact\s*:\s*"{VERSION}")\s*\)'
)


def project_pin(package):
    if not isinstance(package, dict) or not re.fullmatch(REMOTE, package.get("url", "")):
        return False
    return any(set(package) == {"url", key} and re.fullmatch(pattern, package[key])
               for key, pattern in (("revision", REVISION), ("exactVersion", VERSION), ("version", VERSION)))


def app_inputs(root):
    import yaml
    project = yaml.safe_load((root / PROJECT).read_text())
    target = project["targets"]["Tailterm"]
    packages = [project["packages"][dep["package"]] for dep in target["dependencies"] if "package" in dep]
    if not packages:
        raise ValueError("unrecognized app dependencies")
    pending = [root / "ios" / package["path"] for package in packages if not project_pin(package)]
    inputs = set()
    for source in target.get("sources", []):
        path = source if isinstance(source, str) else source["path"]
        inputs.add((root / "ios" / path).resolve().relative_to(root).as_posix())
    while pending:
        package = pending.pop().resolve()
        prefix = package.relative_to(root).as_posix() + "/"
        if prefix in inputs:
            continue
        inputs.add(prefix)
        manifest = (package / "Package.swift").read_text()
        # Follow literal local paths even inside macOS-only conditionals. Never
        # execute a PR's Swift manifest on the runner. Unknown syntax needs a Mac.
        paths = re.findall(r'\.package\s*\(\s*(?:name:\s*"[^"]+",\s*)?path\s*:\s*"([\w./-]+)"\s*\)', manifest)
        if "Transport.xcframework" in manifest:
            inputs.add("ios/Transport/")
        known = len(paths) + len(PINNED.findall(manifest))
        if not re.search(r'\bPackage\s*\(', manifest) or known != len(re.findall(r'\.package\b', manifest)):
            raise ValueError("unrecognized package dependency")
        pending.extend(package / path for path in paths)
    check = (root / "ios/Scripts/check.sh").read_text()
    if "Scripts/transport.sh" in check:
        inputs.add("ios/Transport/")
        if "contracts/Transport/" in (root / "ios/Scripts/transport.sh").read_text():
            inputs.add("contracts/Transport/")
    inputs.update("ios/Scripts/" + name for name in re.findall(r'Scripts/([\w.-]+)', check))
    return tuple(inputs)


def decide(root, base, head, push):
    import yaml

    def git(*args):
        return subprocess.check_output(["git", "-C", root, *args], stderr=subprocess.PIPE, timeout=30).decode()

    try:
        if not all(re.fullmatch("[0-9a-f]{40}", sha) for sha in (base, head)):
            raise ValueError("missing commit")
        if push:
            parents = git("show", "-s", "--format=%P", head).split()
            if len(parents) == 2 and git("rev-parse", head + "^{tree}") == git("rev-parse", parents[1] + "^{tree}"):
                return False, "merge com a mesma árvore do segundo pai"
        revisions = [base, head] if push else [base + "..." + head]
        paths = git("diff", "--no-renames", "--name-only", "-z", *revisions, "--").split("\0")[:-1]
        if not paths:
            return True, "diff vazio"
        if any(path in (WORKFLOW, PROJECT) or path.startswith(APP) for path in paths):
            return True, "app, testes, recursos, projeto ou workflow alterado"
        if SCRIPTS.intersection(paths):
            return True, "script usado no Mac alterado"
        inputs = app_inputs(root)
        if any(path.startswith(inputs) for path in paths):
            return True, "dependência local ou entrada do build alterada"
        return False, "nenhuma entrada do build ou dos testes do app mudou"
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError, yaml.YAMLError):
        return True, "não foi possível confirmar o diff ou as dependências"


def api(env, path):
    url = f'{env["GITHUB_API_URL"]}/repos/{env["GITHUB_REPOSITORY"]}/actions/{path}'
    request = urllib.request.Request(url, headers={"Authorization": "Bearer " + env["GH_TOKEN"]})
    with urllib.request.urlopen(request, timeout=10) as response:
        return json.load(response)


def runs(env, **filters):
    return api(env, "workflows/ios.yml/runs?" + urllib.parse.urlencode(filters))["workflow_runs"]


def jobs(env, run, attempt):
    return api(env, f"runs/{run}/attempts/{attempt}/jobs")["jobs"]


def untouched(job):
    return job["conclusion"] == "skipped" or (
        job["conclusion"] == "cancelled" and job["runner_id"] == 0 and not job["steps"])


def copied(env, number, attempt, job):
    """A rerun of failed jobs lists the others again, with the same execution."""
    if attempt == 1:
        return False
    same = ("name", "runner_id", "started_at", "completed_at")
    return any(all(job.get(k) is not None and job.get(k) == other.get(k) for k in same)
               for other in jobs(env, number, attempt - 1))


def executed(env, number, attempt, job):
    # Without a family there is one job, and nothing to tell apart from a copy.
    return not untouched(job) and not (env.get("FAMILY") and copied(env, number, attempt, job))


def source(env, number, attempt, name, entries):
    """The attempt in which this part last ran, or "none"."""
    while attempt:
        job = next((job for job in entries if job["name"] == name), None)
        if job is None or untouched(job):
            return "none"
        if not copied(env, number, attempt, job):
            return f"{number}-{attempt}"
        attempt -= 1
        entries = jobs(env, number, attempt)
    return "none"


# The most Macs of one device, the CAP of `mac_results.py`.
PARTS = 6


def previous(env):
    # Walk back only across attempts proven never to have touched the Mac.
    # A missing receipt from an actual execution must cause a cache miss.
    # A family has up to PARTS jobs, "simulator (iPhone, 1)". The answer then names, for each part,
    # the attempt whose receipt it left: "1234-1,none".
    family = env.get("FAMILY")
    target = f"simulator ({family}, " if family else "macos"
    current = int(env["GITHUB_RUN_ID"])
    history = runs(env, branch=env.get("GITHUB_HEAD_REF") or "main", per_page=20)
    for run in history:
        number = run["id"]
        if number > current:
            return "missing"
        attempt = run["run_attempt"] if number != current else int(env["GITHUB_RUN_ATTEMPT"]) - 1
        while attempt:
            entries = jobs(env, number, attempt)
            found = [job for job in entries
                     if (job["name"].startswith(target) if family else job["name"] == target)]
            if not found:
                ignored = any(job["name"] == "Mac (etiqueta ignorada)" for job in entries)
                not_started = not entries and run.get("conclusion") in ("cancelled", "skipped")
                expression = any(job["name"].startswith("needs.directory.result ==")
                                 and "'macos'" in job["name"] and job["conclusion"] == "skipped"
                                 for job in entries)
                # The Macs were not asked for, as on a draft: the matrix was skipped before it had names.
                unasked = any(job["name"].startswith("simulator (${{") and job["conclusion"] == "skipped"
                              for job in entries)
                if not (ignored or not_started or expression or unasked):
                    return "missing"
            elif any(executed(env, number, attempt, job) for job in found):
                if not family:
                    return f"{number}-{attempt}"
                return ",".join(source(env, number, attempt, target + f"{part})", found) for part in range(1, PARTS + 1))
            attempt -= 1
    # Only the first PR attempt can inherit the default branch's receipt.
    if env.get("GITHUB_EVENT_NAME") == "pull_request" and len(history) < 20:
        return "first"
    return "missing"


def epoch(env):
    # Shared by all PRs. Even a PR that has repeatedly copied the same approval
    # cannot restore a snapshot from before a failed full run on main.
    # Longer than cache retention. A successful retry hides the original
    # conclusion, so the retry must also advance the cache namespace.
    epochs = []
    for event in ("schedule", "workflow_dispatch"):
        for run in runs(env, branch="main", event=event, per_page=30):
            if run["run_attempt"] > 1 or run["conclusion"] not in (None, "success", "skipped"):
                epochs.append(f'{run["id"]}-{run["run_attempt"]}')
                break
    return "-".join(epochs) or "initial"


def cache_keys(env):
    try:
        generation = epoch(env)
        prior = previous(env)
    except (OSError, KeyError, ValueError, TypeError, IndexError) as error:
        print("::warning::Cannot confirm Mac history, running without reuse:", type(error).__name__)
        return "missing", "unknown"
    return prior, generation


def daily(env):
    try:
        history = runs(env, event="schedule", branch="main", status="success", per_page=1)
        return not history or history[0]["head_sha"] != env["GITHUB_SHA"]
    except (OSError, KeyError, ValueError, TypeError, IndexError):
        return True


def selection(root, env):
    draft = env.get("DRAFT") == "true"
    if env["GITHUB_EVENT_NAME"] == "schedule":
        return daily(env), False, "verificação diária da main"
    if env["GITHUB_EVENT_NAME"] == "workflow_dispatch" or env.get("FULL") == "true":
        return True, False, "suíte completa solicitada"
    run, reason = decide(root, env.get("BASE", ""), env.get("HEAD_SHA", ""), env["GITHUB_EVENT_NAME"] == "push")
    return run, draft, reason


def restore_source(env):
    prior, generation = cache_keys(env)
    scope = env["GITHUB_REF"]
    if prior == "first":
        scope = "refs/heads/main"
        prior, inherited = cache_keys(dict(env, GITHUB_HEAD_REF="", GITHUB_EVENT_NAME="push"))
        if inherited != generation:
            return "missing", "unknown", scope
    return prior, generation, scope


if __name__ == "__main__":
    if sys.argv[1:] == ["history"]:
        prior, generation, scope = restore_source(os.environ)
        parts = prior.split(",") if "," in prior else ["none"] * PARTS
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("scope=" + scope, file=out)
            for part, token in enumerate(parts, 1):
                print(f"previous{part}={token}", file=out)
            print("epoch=" + generation, file=out)
        sys.exit(0)
    run, draft, reason = selection(Path.cwd(), os.environ)
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        full = os.environ["GITHUB_EVENT_NAME"] in ("schedule", "workflow_dispatch") or os.getenv("FULL") == "true"
        print("full=" + str(full).lower(), file=out)
        print("run=" + str(run).lower(), file=out)
    report = f"Mac {'necessário' if run else 'dispensado'} — {reason}."
    print(report)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
        print(report, file=out)
