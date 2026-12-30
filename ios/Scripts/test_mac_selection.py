"""Run on Linux with real Git trees, independent of the current PR and package list."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import yaml

import mac_selection as history
from mac_selection import decide, selection
from ui_selection import CLASS, RECORDINGS


class MacWorkflow(unittest.TestCase):
    def test_full_suite_leaves_cleanup_time(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml"
        job = yaml.safe_load(workflow.read_text())["jobs"]["simulator"]
        steps = job["steps"]
        build = next(step for step in steps if step.get("name") == "Build unsigned and run simulator tests")
        self.assertEqual(build["timeout-minutes"], 100)
        before = sum(step["timeout-minutes"] for step in steps[:steps.index(build)])
        self.assertGreaterEqual(job["timeout-minutes"] - before - build["timeout-minutes"], 7)


def prova_examples(sources):
    """XCTest methods in the top-level classes and extensions of the UI bundle."""
    classes = {name for source in sources for name in CLASS.findall(source)}
    bodies = re.compile(r"^(?:[\w@()]+ +)*(?:class|extension) +(\w+)\b[^\n]*\{[ \t]*\n(.*?)^}", re.M | re.S)
    methods = re.compile(r"^[ \t]+(?:@\w+ +)*func +(test\w+)\s*\(", re.M)
    return {f"{name}/{method}" for source in sources for name, body in bodies.findall(source)
            if name in classes for method in methods.findall(body) if not re.search(r"_P\d{3}$", method)}


class ProvaSelection(unittest.TestCase):
    def test_project_skips_exactly_the_examples_in_the_ui_bundle(self):
        ios = Path(__file__).resolve().parents[1]
        project = yaml.safe_load((ios / "project.yml").read_text())
        paths = []
        for source in project["targets"]["TailtermUITests"]["sources"]:
            path = ios / (source if isinstance(source, str) else source["path"])
            paths.extend(sorted(path.rglob("*.swift")) if path.is_dir() else [path])
        targets = project["schemes"]["TailtermProva"]["test"]["targets"]
        target = next(item for item in targets if isinstance(item, dict) and item["name"] == "TailtermUITests")
        self.assertCountEqual(target["skippedTests"], prova_examples([path.read_text() for path in paths]))

    def test_example_inventory_includes_extensions_and_new_classes_but_not_numbered_tests(self):
        sources = ["""class MachinesUITests: XCTestCase {
    func testExample() {}
    @MainActor func testSave_P030() {}
}
""", """extension MachinesUITests {
    func testAnotherExample() {}
    func testReopen_P031() {}
}
final class WorkspaceExampleTests: XCTestCase {
    func testWorkspaceExample() {}
}
"""]
        expected = ["MachinesUITests/testExample", "MachinesUITests/testAnotherExample",
                    "WorkspaceExampleTests/testWorkspaceExample"]
        self.assertCountEqual(expected, prova_examples(sources))
        for stale in (expected[:-1], [*expected, "MachinesUITests/testRemoved"],
                      [*expected, "MachinesUITests/testSave_P030"], [*expected, expected[0]]):
            with self.subTest(stale=stale), self.assertRaises(AssertionError):
                self.assertCountEqual(stale, prova_examples(sources))


class MacSelection(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.git("init", "-q")
        self.write("ios/project.yml", """
packages:
  Machines: {path: Packages/Machines}
  Unused: {path: Packages/Shell}
targets:
  Tailterm:
    sources: [../app/fonts/regular.ttf, {path: Shared}]
    dependencies: [{package: Machines}]
""")
        self.write("ios/Packages/Machines/Package.swift",
                   'let package = Package(dependencies: [.package(path: "../TailtermKit")])')
        self.write("ios/Packages/TailtermKit/Package.swift", 'let package = Package(name: "Kit")')
        self.write("ios/Scripts/check.sh", "generate")
        self.base = self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", "-C", self.root, "-c", "user.name=CI",
                                        "-c", "user.email=owner@example.com", *args], text=True).strip()

    def write(self, name, content="changed"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def commit(self):
        self.git("add", ".")
        self.git("commit", "-qm", "test")
        return self.git("rev-parse", "HEAD")

    def test_pull_request(self):
        cases = [
            ("shell-only", False, ["contracts/Shell/README.md", "ios/Packages/Shell/Sources/Shell/KeyStroke.swift",
                              "ios/Packages/TerminalInput/Package.swift"]),
            ("app-storage", True, ["contracts/Drafts/README.md", "ios/App/Protection/AppleVault.swift"]),
            ("contracts", False, ["contracts/App/README.md"]),
            ("direct", True, ["ios/Packages/Machines/file"]),
            ("transitive", True, ["ios/Packages/TailtermKit/file"]),
            ("external font", True, ["app/fonts/regular.ttf"]),
            ("source folder", True, ["ios/Shared/Helper.swift"]),
            ("unused transport", False, ["ios/Transport/go.mod"]),
            ("Linux only", False, ["ios/Scripts/check-platform.swift"]),
            ("empty", True, []),
        ]
        for path in ["ios/project.yml", ".github/workflows/ios.yml", "ios/App/file", "ios/AppTests/file",
                     "ios/Resources/file", "ios/UITests/file", "ios/Scripts/project.sh", "ios/Scripts/check.sh",
                     "ios/Scripts/test-ci.sh", "ios/Scripts/record-ipad.py", "ios/Scripts/simulator.py",
                     "ios/Scripts/simulator-owner.py", "ios/Scripts/contact-sheets.swift",
                     "ios/Scripts/directory-tests.awk", "ios/Scripts/ui_selection.py",
                     "ios/Scripts/extract-sheets.py"]:
            cases.append((path, True, [path]))
        for name, expected, paths in cases:
            with self.subTest(case=name):
                self.git("reset", "--hard", self.base)
                for path in paths:
                    self.write(path)
                head = self.commit() if paths else self.base
                self.assertEqual(decide(self.root, self.base, head, False)[0], expected)

    def test_uncertainty_and_transport(self):
        self.write("ios/Transport/go.mod")
        head = self.commit()
        self.assertTrue(decide(self.root, "0" * 40, head, False)[0])
        self.write("ios/Scripts/check.sh", '"$ios/Scripts/transport.sh" "$work" product')
        self.write("ios/Scripts/transport.sh", "gomobile bind")
        self.assertTrue(decide(self.root, self.base, head, False)[0])
        self.write("ios/Scripts/check.sh", "generate")
        self.write("ios/Packages/Machines/Package.swift", 'let package = Package(dependencies: [.package(path: computed)])')
        self.assertTrue(decide(self.root, self.base, head, False)[0])
        self.write("ios/project.yml", "packages: {Bad: bad}\ntargets: {Tailterm: {dependencies: [{package: Bad}]}}")
        self.assertTrue(decide(self.root, self.base, head, False)[0])
        (self.root / "ios/project.yml").unlink()
        self.assertTrue(decide(self.root, self.base, head, False)[0])

    def test_mixed_dependency_pins(self):
        # TerminalInput mixes a local dependency with the same pin as Shell.
        revision = "2ac12e98beadedc67cd56e622285a38f369075b8"
        url = "https://github.com/migueldeicaza/SwiftTerm.git"
        remote = f'.package(url: "{url}",\n                 revision: "{revision}")'
        self.write("ios/project.yml", """
packages:
  TerminalInput: {path: Packages/TerminalInput}
targets:
  Tailterm:
    dependencies: [{package: TerminalInput}]
""")
        terminal = "ios/Packages/TerminalInput/Package.swift"
        shell = "ios/Packages/Shell/Package.swift"
        self.write(terminal, f'Package(dependencies: [.package(path: "../Shell")] + (emulator ? [{remote}] : []))')
        manifest = f'Package(dependencies: differential ? [{remote}] : [])'
        self.write(shell, manifest)
        base = self.commit()
        self.write("README.md")
        docs = self.commit()
        self.assertFalse(decide(self.root, base, docs, False)[0])
        self.write(shell, manifest.replace(revision, "f" * 40))
        self.assertTrue(decide(self.root, docs, self.commit(), False)[0])
        for requirement, run in [('exact: "1.99.6"', False), ('branch: "main"', True),
                                 ('revision: computed', True), ('from: "1.0.0"', True)]:
            with self.subTest(requirement=requirement):
                self.git("reset", "--hard", base)
                self.write(shell, manifest.replace(f'revision: "{revision}"', requirement))
                start = self.commit()
                self.write("README.md")
                self.assertEqual(decide(self.root, start, self.commit(), False)[0], run)

    def test_project_pin(self):
        for key, pin in [("revision", "a" * 40), ("exactVersion", "1.2.3"), ("version", "1.2.3"),
                         ("branch", "main"), ("revision", "unknown")]:
            with self.subTest(key=key, pin=pin):
                self.git("reset", "--hard", self.base)
                self.write("ios/project.yml", f"""
packages:
  Remote: {{url: "https://example.org/Remote.git", {key}: "{pin}"}}
targets:
  Tailterm:
    dependencies: [{{package: Remote}}]
""")
                base = self.commit()
                self.write("README.md", key)
                head = self.commit()
                self.assertEqual(decide(self.root, base, head, False)[0], pin in ("main", "unknown"))
                self.assertTrue(decide(self.root, self.base, base, False)[0])

    def test_transport_contract(self):
        self.write("contracts/Transport/Transport.objc.h")
        head = self.commit()
        self.assertFalse(decide(self.root, self.base, head, False)[0])
        self.write("ios/Scripts/check.sh", '"$ios/Scripts/transport.sh" "$work" product')
        self.write("ios/Scripts/transport.sh", "gomobile bind")
        self.assertFalse(decide(self.root, self.base, head, False)[0])
        self.write("ios/Scripts/transport.sh", 'diff -u "$ios/../contracts/Transport/Transport.objc.h" "$header"')
        self.assertTrue(decide(self.root, self.base, head, False)[0])

    def test_real_scripts(self):
        # Each file alone needs the Mac with the scripts as they are, not only with the samples above.
        for name in ["check.sh", "transport.sh"]:
            self.write("ios/Scripts/" + name, Path(__file__).with_name(name).read_text())
        base = self.commit()
        for path, expected in [("contracts/Transport/Transport.objc.h", True),
                               ("ios/Scripts/extract-sheets.py", True), ("contracts/App/README.md", False)]:
            with self.subTest(path=path):
                self.git("reset", "--hard", base)
                self.write(path)
                self.assertEqual(decide(self.root, base, self.commit(), False)[0], expected)

    def test_history_of_divided_jobs(self):
        env = dict(GITHUB_RUN_ID="300", GITHUB_RUN_ATTEMPT="1", GITHUB_HEAD_REF="feature", FAMILY="iPhone")
        def job(part, conclusion="success", runner=7, at="10"):
            return dict(name=f"simulator (iPhone, {part})", conclusion=conclusion, runner_id=runner,
                        steps=[{}] if runner else [], started_at=at, completed_at=at + "1")
        cancelled = lambda part: job(part, "cancelled", 0, "0")
        other = dict(job(1), name="simulator (iPad, 1)")

        def previous(attempts):
            runs = [{"id": 200, "run_attempt": len(attempts)}]
            with patch.object(history, "runs", return_value=runs), patch.object(
                    history, "jobs", side_effect=lambda env, run, attempt: attempts[attempt - 1]):
                return history.previous(env)

        self.assertEqual(previous([[job(1), job(2, "failure"), other]]), "200-1,200-1,none,none,none,none")
        self.assertEqual(previous([[job(1), other]]), "200-1,none,none,none,none,none")
        self.assertEqual(previous([[job(1), cancelled(2)]]), "200-1,none,none,none,none,none")
        # A rerun of the failed job lists the other one again. Its receipt stays in the attempt that ran it.
        first = [job(1), job(2, "failure", 8)]
        self.assertEqual(previous([first, [job(1), job(2, runner=9, at="20")]]), "200-1,200-2,none,none,none,none")
        # The last part of the largest division is found too.
        self.assertEqual(previous([[job(1), job(history.PARTS)]]), "200-1,none,none,none,none,200-1")
        # Cancelled in the queue twice: only the copy of the first job is left in between.
        self.assertEqual(previous([[job(1), cancelled(2)], [job(1), cancelled(2)]]), "200-1,none,none,none,none,none")

    def test_workflow_keeps_the_jobs_of_a_device_apart(self):
        import yaml
        jobs = yaml.safe_load((Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml").read_text())["jobs"]
        simulator, directory = jobs["simulator"], jobs["directory"]
        self.assertEqual(simulator["strategy"]["matrix"], "${{ fromJSON(needs.directory.outputs.matrix) }}")
        self.assertFalse(simulator["strategy"]["fail-fast"])
        self.assertEqual(simulator["timeout-minutes"], 131)
        build = next(s for s in simulator["steps"] if s.get("name") == "Build unsigned and run simulator tests")
        self.assertEqual((build["timeout-minutes"], build["env"]["MAC_CLASSES"]), (100, "${{ matrix.classes }}"))
        import mac_results
        self.assertEqual(mac_results.CAP, dict.fromkeys(("iPhone", "iPad"), history.PARTS))
        parts = range(1, history.PARTS + 1)
        self.assertEqual(set(simulator["outputs"]), {f"{f}_{p}" for f in ("iPhone", "iPad") for p in parts})
        for name, value in simulator["outputs"].items():
            self.assertEqual(value, "${{ steps.finish.outputs.%s }}" % name)
        self.assertEqual(simulator["env"]["MAC_PLAN"], "${{ matrix.plan }}")
        cache = "actions/cache/"
        restores = [s["with"]["key"] for s in simulator["steps"] if s.get("uses", "").startswith(cache + "restore")]
        self.assertEqual([key.rsplit("-", 2)[1] for key in restores], [str(p) for p in parts])
        save = next(s for s in simulator["steps"] if s.get("uses", "").startswith(cache + "save"))
        self.assertTrue(save["with"]["key"].endswith("-${{ matrix.part }}-end"))
        upload = next(s for s in simulator["steps"] if s.get("id") == "upload")
        self.assertIn("${{ matrix.part }}", upload["with"]["name"])
        # Linux reads the receipts under the same keys.
        planned = {s["with"]["key"].split("-${{")[0] + s["with"]["key"][-6:] for s in directory["steps"]
                   if s.get("uses", "").startswith(cache + "restore")}
        self.assertEqual(planned, {f"ios-results-v1-{f}{p}-end" for f in ("iPhone", "iPad") for p in (f"-{n}" for n in parts)})
        for job, variable in ((simulator, "$FAMILY"), (directory, None)):
            restored = [s for s in job["steps"] if s.get("uses", "").startswith(cache + "restore")]
            for step in restored:
                part = step["with"]["key"].rsplit("-", 2)[1]
                self.assertIn(f".outputs.previous{part} }}}}-{part}-end", step["with"]["key"])
                self.assertIn(f".outputs.previous{part} != 'none'", step["if"])
                keep = job["steps"][job["steps"].index(step) + 1]
                self.assertEqual(keep["if"], f"steps.{step['id']}.outputs.cache-hit == 'true'")
                family = variable or step["id"].split("_")[1]
                self.assertIn(f".mac-results-{family}-{part}.json", keep["run"])
        self.assertIn("steps.split.outputs.matrix", directory["outputs"]["matrix"])
        macos = jobs["macos"]
        self.assertIn("|| 'macos' }}", macos["name"])
        self.assertIn("always()", macos["if"])
        self.assertIn('needs.simulator.result }}" = success', macos["steps"][0]["run"])
        self.assertTrue(macos["steps"][-1]["run"].endswith("mac_results.py verify"))
        self.assertNotIn("if", macos["steps"][-1])
        for place in (macos, macos["steps"][-1]):
            self.assertNotIn("continue-on-error", place)

    def test_a_draft_asks_for_macs_only_with_the_label(self):
        workflow = yaml.safe_load((Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml").read_text())
        jobs = workflow["jobs"]
        # YAML 1.1 reads the key `on` as true.
        types = workflow[True]["pull_request"]["types"]
        self.assertEqual(set(types), {"opened", "synchronize", "reopened", "labeled", "ready_for_review"})

        def evaluate(expression, event, action="", draft=False, labels=(), label="", needs=()):
            """The value of a GitHub expression made of comparisons, !, && and || over the event."""
            text = " ".join(expression.split()).removeprefix("${{").removesuffix("}}").replace("always()", "True")
            text = text.replace("contains(github.event.pull_request.labels.*.name, 'ios-full')", str("ios-full" in labels))
            for name, value in [*needs, ("github.event.pull_request.draft", draft), ("github.event.label.name", label),
                                ("github.event_name", event), ("github.event.action", action)]:
                text = text.replace(name, repr(value))
            text = re.sub(r"!(?!=)", " not ", text.replace("&&", " and ").replace("||", " or "))
            return eval(text.strip(), {"__builtins__": {}})

        directory = jobs["directory"]
        asks = directory["outputs"]["macs"]
        cancels = workflow["concurrency"]["cancel-in-progress"]
        pr = "pull_request"
        for case, asked, context in [
            ("draft", False, dict(event=pr, action="synchronize", draft=True)),
            ("draft, another label", False, dict(event=pr, action="opened", draft=True, labels=["docs"])),
            ("draft with the label", True, dict(event=pr, action="labeled", draft=True, labels=["ios-full"], label="ios-full")),
            ("push to a draft with the label", True, dict(event=pr, action="synchronize", draft=True, labels=["ios-full"])),
            ("marked ready", True, dict(event=pr, action="ready_for_review")),
            ("ready", True, dict(event=pr, action="synchronize")),
            ("main", True, dict(event="push")),
            ("by hand", True, dict(event="workflow_dispatch")),
            ("daily", True, dict(event="schedule")),
            ("merge queue", True, dict(event="merge_group")),
        ]:
            with self.subTest(case):
                self.assertEqual(evaluate(asks, **context), asked)
        # Marking as ready or adding the label runs the same commit again, behind whatever is running.
        for case, stops, context in [
            ("push", True, dict(event=pr, action="synchronize")),
            ("marked ready", False, dict(event=pr, action="ready_for_review")),
            ("any label", False, dict(event=pr, action="labeled", label="docs")),
        ]:
            with self.subTest(case):
                self.assertEqual(evaluate(cancels, **context), stops)
        # Another label asks nothing of Linux either, in a group of its own.
        self.assertFalse(evaluate(directory["if"], event=pr, action="labeled", label="docs"))
        self.assertTrue(evaluate(directory["if"], event=pr, action="labeled", label="ios-full"))
        self.assertTrue(evaluate(directory["if"], event=pr, action="ready_for_review"))
        self.assertIn("github.event.label.name != 'ios-full' && github.run_id", workflow["concurrency"]["group"])

        self.assertIn("needs.directory.outputs.macs == 'true'", jobs["simulator"]["if"])
        # `macos` runs and fails on such a draft: a skipped required check counts as approved.
        for case, context, macs, mac_needed in [
            ("draft", dict(event=pr, action="synchronize", draft=True), "false", "true"),
            ("draft marked ready", dict(event=pr, action="ready_for_review"), "true", "true"),
            ("label added", dict(event=pr, action="labeled", draft=True, label="ios-full", labels=["ios-full"]), "true", "true"),
            ("main", dict(event="push"), "true", "false"),
        ]:
            with self.subTest(case):
                needs = [("needs.directory.outputs.macs", macs), ("needs.directory.outputs.mac", mac_needed),
                         ("needs.directory.result", "success")]
                self.assertTrue(evaluate(jobs["macos"]["if"], needs=needs, **context))
        step = jobs["macos"]["steps"][0]["run"]

        def macos(directory_result, macs, simulator):
            script = step
            for name, value in [("needs.directory.result", directory_result), ("needs.directory.outputs.macs", macs),
                                ("needs.simulator.result", simulator)]:
                script = script.replace("${{ %s }}" % name, value)
            return subprocess.run(["bash", "-eo", "pipefail", "-c", script], capture_output=True, text=True, timeout=30)

        refused = macos("success", "false", "skipped")
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("::error::Macs não pedidos: rascunho sem ios-full", refused.stdout)
        self.assertEqual(macos("success", "true", "success").returncode, 0)
        for failed in [("failure", "", "skipped"), ("success", "true", "skipped"), ("success", "true", "failure")]:
            result = macos(*failed)
            self.assertNotEqual(result.returncode, 0, failed)
            self.assertNotIn("Macs não pedidos", result.stdout)

    def test_no_job_of_ios_repeats_the_name_of_a_job_of_another_workflow(self):
        # The merge queue requires success of every check with a required name, and a skipped one is not that.
        def names(path):
            found = set()
            for key, job in yaml.safe_load(path.read_text())["jobs"].items():
                name = job.get("name", key)
                # A name written as an expression is one of the texts in it.
                found |= set(re.findall(r"'([^']*)'", name)) if "${{" in name else {name}
                found.add(key)
            return found

        workflows = Path(__file__).resolve().parents[2] / ".github/workflows"
        others = set().union(*(names(p) for p in workflows.glob("*.yml") if p.name != "ios.yml"))
        self.assertIn("build", others)
        self.assertEqual(names(workflows / "ios.yml") & others, set())

    def test_one_job_compiles_for_the_others_and_its_failure_stops_nothing(self):
        jobs = yaml.safe_load((Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml").read_text())["jobs"]
        build, simulator, macos = jobs["ios-package"], jobs["simulator"], jobs["macos"]
        self.assertTrue(build["continue-on-error"])
        self.assertEqual(" ".join(build["if"].split()),
                         "needs.directory.result == 'success' && needs.directory.outputs.macs == 'true' && "
                         "needs.directory.outputs.package == 'true' && "
                         "(github.event_name != 'schedule' || needs.directory.outputs.mac == 'true')")
        limits = sum(step.get("timeout-minutes", 0) for step in build["steps"])
        self.assertGreater(build["timeout-minutes"], limits)
        upload, = [s for s in build["steps"] if s.get("uses", "").startswith("actions/upload-artifact@")]
        self.assertEqual((upload["with"]["name"], upload["with"]["retention-days"]), ("test-products", 1))
        self.assertEqual(build["outputs"]["hash"], "${{ steps.pack.outputs.hash }}")
        # A build that failed or was skipped still lets every job test.
        self.assertEqual(simulator["needs"], ["directory", "ios-package"])
        self.assertEqual(" ".join(simulator["if"].split()),
                         "!cancelled() && needs.directory.result == 'success' && needs.directory.outputs.macs == 'true' && "
                         "(github.event_name != 'schedule' || needs.directory.outputs.mac == 'true')")
        fetch, = [s for s in simulator["steps"] if s.get("uses", "").startswith("actions/download-artifact@")]
        self.assertTrue(fetch["continue-on-error"])
        self.assertEqual(fetch["with"]["name"], "test-products")
        run = next(s for s in simulator["steps"] if s.get("name") == "Build unsigned and run simulator tests")
        self.assertEqual(run["env"]["PACKAGE_HASH"], "${{ needs.ios-package.outputs.hash }}")
        self.assertIn(fetch["with"]["path"], run["env"]["PACKAGE_DIR"])
        self.assertIn("ios-package", macos["needs"])
        self.assertNotIn("needs.ios-package.result", macos["steps"][0]["run"])
        self.assertEqual(macos["steps"][-1]["env"]["PACKAGE_HASH"], "${{ needs.ios-package.outputs.hash }}")

    def test_the_checks_of_the_scripts_do_not_see_the_package_of_the_job(self):
        check = Path(__file__).with_name("check.sh").read_text()
        line, = [line for line in check.splitlines() if line.startswith("env -u") and "test-ci.sh" in line]
        for name in ("PACKAGE_DIR", "PACKAGE_HASH", "MAC_CLASSES", "MAC_PART"):
            self.assertIn(f"-u {name} ", line)

    def test_history_passes_over_a_run_that_asked_for_no_mac(self):
        env = dict(GITHUB_RUN_ID="300", GITHUB_RUN_ATTEMPT="1", GITHUB_HEAD_REF="feature", FAMILY="iPhone")
        ran = dict(name="simulator (iPhone, 1)", conclusion="success", runner_id=7, steps=[{}],
                   started_at="10", completed_at="11")
        unasked = dict(name="simulator (${{ matrix.family }}, ${{ matrix.part }})", conclusion="skipped")
        entries = {200: [unasked, dict(name="macos", conclusion="failure")], 100: [ran]}
        runs = [{"id": 200, "run_attempt": 1}, {"id": 100, "run_attempt": 1}]
        with patch.object(history, "runs", return_value=runs), patch.object(
                history, "jobs", side_effect=lambda env, run, attempt: entries[run]):
            self.assertEqual(history.previous(env).split(",")[0], "100-1")

    def test_main_concurrency(self):
        # A shared group can evict a pending push even with cancellation disabled.
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml"
        group = yaml.safe_load(workflow.read_text())["concurrency"]["group"]
        self.assertIn("${{ github.event_name == 'push' && github.run_id ||", group)

    def test_sheets_step(self):
        # Run the real step with a fake xcrun. Every class has media, not only WorkspaceUITests.
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml"
        steps = yaml.safe_load(workflow.read_text())["jobs"]["simulator"]["steps"]
        step, = [step for step in steps if "contact-sheets.swift" in step.get("run", "")]
        self.assertEqual(step["if"], "always()")
        self.assertLessEqual(set(step), {"name", "if", "shell", "run"})
        self.write("bin/xcrun", """#!/bin/bash
echo "$@" >> "$GITHUB_WORKSPACE/printed"
if [[ $6 == iPhone && ${FAIL_PHONE:-} == yes ]]; then exit 17; fi
""")
        (self.root / "bin/xcrun").chmod(0o755)
        env = dict(os.environ, GITHUB_WORKSPACE=str(self.root), JOB_FOLDER="job",
                   PATH=f"{self.root}/bin:{os.environ['PATH']}")
        command = ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step["run"]]
        printed = self.root / "printed"
        self.write("job/results/ui-classes", "")
        subprocess.run(command, check=True, env=env)
        self.assertFalse(printed.exists())
        self.write("job/results/ui-classes", "iPhone:MachineUITests;iPad:ManualNoticeUITests")
        batch = self.root / "job/results/rest"
        for family, name in [("iPhone", "MachineUITests"), ("iPad", "ManualNoticeUITests")]:
            self.write(f"job/results/rest/ui-classes-{family}", name)
            self.write(f"job/results/rest/{family}.log", "test")
            self.write(f"job/results/rest/ok-{family}")
        for scenario in ("success", "failure", "partial"):
            with self.subTest(scenario=scenario):
                printed.unlink(missing_ok=True)
                for marker in batch.glob("sheets-ok-*"):
                    marker.unlink()
                if scenario == "partial":
                    (batch / "partial-iPhone").touch()
                status = subprocess.run(command, env=dict(env, FAIL_PHONE="yes" if scenario == "failure" else "")).returncode
                self.assertEqual(status, 17 if scenario == "failure" else 0)
                self.assertEqual((batch / "sheets-ok-iPhone").exists(), scenario == "success")
                self.assertTrue((batch / "sheets-ok-iPad").exists())
                mode = "partial" if scenario == "partial" else "strict"
                prefix = f"swift source/ios/Scripts/contact-sheets.swift {self.root}/job/results"
                self.assertEqual(printed.read_text().splitlines(),
                                 [f"{prefix} {mode} rest iPhone", f"{prefix} strict rest iPad"])

    def test_mixed_ui_file(self):
        # Run the production selector on a real Swift file and a Git diff.
        script = Path(__file__).with_name("ui_selection.py")
        self.write("ios/Scripts/ui_selection.py", script.read_text())
        marks = " ".join(f'"{clip}-start"' for names in RECORDINGS.values() for clip in names)
        self.write("ios/UITests/Other.swift", "final class Other: XCTestCase {}\n// " + marks)
        base = self.commit()
        file = "ios/UITests/Changed.swift"
        shared = [
            "class Base: XCTestCase {}", "final class Child: Base {}", "extension Other {}",
            "#if DEBUG\n    extension Other {}\n#endif", "private(set) var shared = 1",
            "final class Another: XCTestCase {} class Base {}",
            # Comments must not hide a declaration.
            "func shared() -> Bool { false } // was private", "/* shared */ func shared() {}",
            "/*\n// */ func shared() {}", "private extension Other {\n    /*\n    // */ internal func shared() {}\n}",
            "final class /* UI */ More: XCTestCase {}",
            "final class // UI\n    More: XCTestCase {}", "final class More: /* UI */ XCTestCase {}",
            # Neither can the layout, a string or a private neighbor.
            "    func shared() {}", "#if DEBUG\n    func shared() {}\n#endif", "private let a = 1; func shared() {}",
            "private extension Other {\n    }\n    func shared() {\n}", "private extension Other {\n} ; func shared() {\n}",
            "private extension Other {\n    }; func shared() {\n}",
            "private extension Other {\n    internal func shared() {}\n}", "@MainActor\nfunc shared() {}",
            'private let a = """\n    private extension Other {\n    """\nfunc shared() {}',
            'private extension Other {\n    // a\n    func a() {} // """\n    internal func shared() {}\n    """\n}',
            'private extension Other {\n    var a: String { #"\\"# } }; func shared() { //"\n}\n}', "private extension Other {",
            # The two texts inside texts hide one brace each.
            'private extension Other {\n    func a() { b("\\(c("//"))") }\n}\n'
            'func shared() {\n    if b("\\(c("//"))") {\n    }\n}',
        ]
        local = [
            "", "/// The last class to run.", "// extension Other {}", "private let shown = 1 // for the first test",
            'private extension Other {\n    var shown: String { "{" } // }\n\n    // class func\n    func hide() {}\n}',
            'private func open() {\n    open()\n    print("""\n        extension {\n        """)\n}',
            "@MainActor private func shown() {\n    print(1)\n}", "fileprivate final class Helper {}",
        ]
        for extra in shared + local:
            with self.subTest(extra=extra):
                self.write(file, "final class Changed: XCTestCase {}\n" + extra)
                head = self.commit()
                output = self.root / "selection"
                env = dict(os.environ, GITHUB_EVENT_NAME="pull_request", GITHUB_STEP_SUMMARY="",
                           UI_DRAFT="true", UI_BASE=base, UI_HEAD=head)
                subprocess.run([sys.executable, "ios/Scripts/ui_selection.py", output], cwd=self.root,
                               check=True, stdout=subprocess.PIPE, env=env)
                self.assertEqual(output.read_text(), "all" if extra in shared else "Changed")

    def test_suite(self):
        self.write("ios/App/changed")
        env = dict(BASE=self.base, HEAD_SHA=self.commit(), GITHUB_EVENT_NAME="pull_request")
        for draft, full, short in [("true", "false", True), ("true", "true", False), ("false", "false", False)]:
            with self.subTest(draft=draft, full=full):
                self.assertEqual(selection(self.root, dict(env, DRAFT=draft, FULL=full))[:2], (True, short))

    def test_main(self):
        self.write("ios/App/changed")
        pr = self.commit()
        self.assertTrue(decide(self.root, self.base, pr, True)[0])
        same = self.git("commit-tree", "HEAD^{tree}", "-p", self.base, "-p", pr, "-m", "same")
        self.assertFalse(decide(self.root, self.base, same, True)[0])
        self.write("contracts/extra")
        self.commit()
        different = self.git("commit-tree", "HEAD^{tree}", "-p", self.base, "-p", pr, "-m", "different")
        self.assertTrue(decide(self.root, self.base, different, True)[0])
        self.git("reset", "--hard", self.base)
        self.write("contracts/only")
        self.assertFalse(decide(self.root, self.base, self.commit(), True)[0])


if __name__ == "__main__":
    unittest.main()
