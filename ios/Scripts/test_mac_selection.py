"""Run on Linux with real Git trees, independent of the current PR and package list."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import yaml

from mac_selection import decide, selection
from ui_selection import RECORDINGS


class MacWorkflow(unittest.TestCase):
    def test_full_suite_leaves_cleanup_time(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml"
        job = yaml.safe_load(workflow.read_text())["jobs"]["simulator"]
        steps = job["steps"]
        build = next(step for step in steps if step.get("name") == "Build unsigned and run simulator tests")
        self.assertEqual(build["timeout-minutes"], 70)
        before = sum(step["timeout-minutes"] for step in steps[:steps.index(build)])
        self.assertGreaterEqual(job["timeout-minutes"] - before - build["timeout-minutes"], 7)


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
