"""Exercise the actual Mac inputs, plus damaged receipts and interrupted Xcode output."""
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import mac_results as mac
import mac_selection as history


class Results(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = mac.inputs()

    def keys(self, **edits):
        try:
            mac.dependencies(self.files, mac.APP)
        except (KeyError, ValueError):
            # test_round_trip verifies the mandatory unfiltered plan for this layout.
            self.skipTest("Unrecognized package graph, no selective keys")
        return mac.keys({**self.files, **edits}, "Xcode", "iPhone", "17/26.1")

    def changed(self, path, data=b"broken"):
        before = self.keys()
        after = self.keys(**{path: data})
        return {name for name in before if before[name] != after[name]}

    def test_only_edited_class(self):
        for name in ("MachineUITests", "ConnectionTests", "SlowDeviceTests"):
            path = mac.source(name)
            self.assertEqual(self.changed(path, self.files[path] + b"\n// correction"), {name})

    def test_module(self):
        path = "ios/Packages/WorkspaceLayout/Sources/WorkspaceLayout/Back.swift"
        defect = self.files[path] + b"\n#error(\"broken navigation\")\n"
        changed = self.changed(path, defect)
        self.assertIn("WorkspaceTests", changed)
        self.assertIn("Release", changed)
        self.assertNotIn("BridgeTests", changed)
        self.assertIn("BridgeTests", self.changed("ios/Packages/Access/Sources/Access/Access.swift"))

    def test_shared_and_unknown(self):
        for path in ["ios/UITests/TestSignal.swift", "ios/UITests/NewTests.swift",
                     "ios/Packages/Access/Sources/Access/New.swift", "ios/project.yml",
                     "ios/Scripts/terminal.sh", "ios/Transport/testserver/new.go"]:
            self.assertTrue(set(mac.MODULES) <= self.changed(path), path)
        for name, addition in [("ManualNoticeUITests", "extension XCUIApplication {}"),
                               ("ConnectionTests", "extension Machine {}")]:
            path = mac.source(name)
            self.assertTrue(set(mac.MODULES) <= self.changed(path, self.files[path] + addition.encode()))
        self.assertFalse(mac.recognized({**self.files, "ios/AppTests/Another.swift": b"class Another: XCTestCase {}"}))
        self.assertEqual(set(mac.methods(self.files)), set(mac.MODULES))

    def test_dependency_declarations(self):
        # The app provides TestComposition.access. The tests never import its dialer.
        path = "ios/Packages/TransportBridge/Sources/TransportBridge/Bridge.swift"
        changed = self.changed(path, self.files[path] + b"\n#error(\"broken write\")\n")
        self.assertTrue({"BridgeTests", "EndedShellTests", "ConnectionWindowTests"} <= changed)
        for name, roots in mac.MODULES.items():
            required = mac.required_modules(self.files, name)
            self.assertLessEqual(required, mac.dependencies(self.files, roots), name)
        for name in ("EndedShellTests", "ConnectionWindowTests"):
            self.assertIn("TransportBridge", mac.required_modules(self.files, name))

    def test_environment_is_part_of_each_key(self):
        baseline = self.keys()
        other_xcode = mac.keys(self.files, "another Xcode", "iPhone", "17/26.1")
        other_runtime = mac.keys(self.files, "Xcode", "iPhone", "17/26.2")
        for name in mac.MODULES:
            self.assertNotEqual(baseline[name], other_runtime[name])
            self.assertNotEqual(baseline[name], other_xcode[name])
        self.assertNotEqual(baseline["Release"], other_xcode["Release"])

    def test_history(self):
        env = dict(GITHUB_RUN_ID="300", GITHUB_RUN_ATTEMPT="1", GITHUB_SHA="new", GITHUB_HEAD_REF="feature")
        with patch.object(history, "runs", return_value=[{"head_sha": "old"}]):
            self.assertTrue(history.daily(env))
            self.assertFalse(history.daily(dict(env, GITHUB_SHA="old")))
        runs = [{"id": run, "run_attempt": 1} for run in (300, 200, 100)]
        for skipped in [{"conclusion": "skipped"}, {"conclusion": "cancelled", "steps": [], "runner_id": 0}]:
            with patch.object(history, "runs", return_value=runs), patch.object(history, "jobs", side_effect=[
                    [dict(skipped, name="macos")], [dict(name="macos", conclusion="success")]]):
                self.assertEqual(history.previous(env), "100-1")
        expression = "needs.directory.result == 'skipped' && 'Mac (etiqueta ignorada)' || 'macos'"
        with patch.object(history, "runs", return_value=runs), patch.object(history, "jobs", side_effect=[
                [dict(name=expression, conclusion="skipped", runner_id=None, steps=[])],
                [dict(name="macos", conclusion="success")]]):
            self.assertEqual(history.previous(env), "100-1")
        cancelled = [runs[0], dict(runs[1], conclusion="cancelled"), runs[2]]
        with patch.object(history, "runs", return_value=cancelled), patch.object(history, "jobs", side_effect=[
                [], [dict(name="macos", conclusion="success")]]):
            self.assertEqual(history.previous(env), "100-1")
        with patch.object(history, "runs", return_value=runs), patch.object(history, "jobs", return_value=[
                dict(name="macos", conclusion="cancelled", runner_id=51, steps=[{}])]):
            self.assertEqual(history.previous(env), "200-1")
        with patch.object(history, "runs", return_value=[]):
            before = history.epoch(env)
        with patch.object(history, "runs", return_value=[{"id": 400, "run_attempt": 1, "conclusion": "failure"}]):
            self.assertNotEqual(before, history.epoch(env))
            self.assertEqual(history.epoch(env), history.epoch(dict(env, GITHUB_HEAD_REF="other")))

        with patch.object(history, "runs", return_value=[{"id": 400, "run_attempt": 2, "conclusion": "success"}]):
            self.assertNotEqual(before, history.epoch(env))
        def manual(env, **query):
            return [dict(id=500, run_attempt=1, conclusion="failure")] if query["event"] == "workflow_dispatch" else []
        with patch.object(history, "runs", side_effect=manual):
            self.assertNotEqual(before, history.epoch(env))
        with patch.object(history, "runs", side_effect=OSError), patch("builtins.print"):
            self.assertEqual(history.cache_keys(env)[0], "missing")
            self.assertTrue(history.daily(env))

    def test_pad_only_cases(self):
        for suite, method in [("FilesUITests", "testNoRowIsTheCurrentOneWhileInDoubt"),
                              ("FilesUITests", "testProtectionNoticeBesideAnOpenFolder"),
                              ("ConnectionUITests", "testNoRowIsTheCurrentOneWhileInDoubt"),
                              ("SessionUITests", "testTheKeyboardOfTheIPadLeavesTheExtraKeysWhole")]:
            with self.subTest(suite=suite, method=method):
                log = f"""Test Suite '{suite}' started at 12.
Test Case '-[TailtermUITests.{suite} {method}]' skipped (0.055 seconds).
Test Suite '{suite}' passed at 12."""
                self.assertEqual(mac.outcomes(log, {suite: [method]}, "iPhone"), (set(), {suite}))
                self.assertEqual(mac.outcomes(log, {suite: [method]}, "iPad"), (set(), set()))

    def test_declared_skip(self):
        log = """Test Suite 'FilesUITests' started at 12.
Test Case '-[TailtermUITests.FilesUITests testFilesWidths]' skipped (0.055 seconds).
Test Case '-[TailtermUITests.FilesUITests testOpen]' passed (0.1 seconds).
Test Suite 'FilesUITests' passed at 12."""
        expected = {"FilesUITests": ["testFilesWidths", "testOpen"]}
        self.assertEqual(mac.outcomes(log, expected, "iPhone"), (set(), {"FilesUITests"}))
        for bad in [log.replace("passed (", "failed ("), log.replace("passed (", "skipped ("),
                    log.replace("testFilesWidths", "testOther"), log.split("testOpen")[0]]:
            self.assertEqual(mac.outcomes(bad, expected, "iPhone"), (set(), set()))
        self.assertEqual(mac.outcomes(log, expected, "iPad"), (set(), set()))

    def test_finish_requires_batch_and_sheets(self):
        name = "iPad/ManualNoticeUITests"
        _, initial = self.make_plan({"passes": {}, "failures": []})
        if not initial["supported"]:
            self.skipTest("Unfiltered scheme")
        previous = {"passes": {n: [key, "123"] for n, key in initial["keys"].items() if n != name}, "failures": []}
        output, plan = self.make_plan(previous)
        folder = output / "rest"
        self.assertEqual((folder / "minimum-iPad").read_text(), "5")
        cases = "\n".join(
            f"Test Case '-[TailtermUITests.ManualNoticeUITests {method}]' passed (0.2 seconds)."
            for method in plan["expected"]["ManualNoticeUITests"]
        )
        log = f"Test Suite 'ManualNoticeUITests' started at 12.\n{cases}\nTest Suite 'ManualNoticeUITests' passed at 12."
        cache = output / "receipt"
        with patch.dict(os.environ, GITHUB_RUN_ID="456", GITHUB_STEP_SUMMARY=str(output / "summary"),
                        GITHUB_SERVER_URL="https://github.com", GITHUB_REPOSITORY="sample/repo"):
            for stage in ("missing", "only-log", "no-sheets", "complete"):
                if stage == "only-log":
                    (folder / "iPad.log").write_text(log)
                if stage == "no-sheets":
                    (folder / "ok-iPad").touch()
                if stage == "complete":
                    (folder / "sheets-ok-iPad").touch()
                    mac.finish(output, cache, "ref")
                    self.assertIn(name, mac.read(cache, "ref")["passes"])
                else:
                    with self.assertRaises(SystemExit, msg=stage):
                        mac.finish(output, cache, "ref")
                    self.assertNotIn(name, mac.read(cache, "ref")["passes"])

    def test_failed_class_precedes_its_uncertified_batch(self):
        output, plan = self.make_plan({"passes": {}, "failures": []})
        if not plan["supported"]:
            self.skipTest("Unfiltered scheme")
        (output / "rest/iPhone.log").write_text("""Test Suite 'MachineUITests' started at 12.
Test Case '-[TailtermUITests.MachineUITests testMachinePreferencesSurviveRelaunch]' failed (0.2 seconds).
Test Suite 'MachineUITests' failed at 12.""")
        cache = output / "receipt"
        with patch.dict(os.environ, GITHUB_RUN_ID="456", GITHUB_STEP_SUMMARY=str(output / "summary"),
                        GITHUB_SERVER_URL="https://github.com", GITHUB_REPOSITORY="sample/repo"):
            with self.assertRaises(SystemExit):
                mac.finish(output, cache, "ref")
        retry, _ = self.make_plan(mac.read(cache, "ref"))
        self.assertEqual((retry / "first/arguments-iPhone").read_text(),
                         "-only-testing:TailtermUITests/MachineUITests\n")
        self.assertIn("BridgeTests", (retry / "rest/arguments-iPhone").read_text())

    def test_skipped_class_is_not_persisted(self):
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder)
            batch = out / "rest"
            batch.mkdir()
            (batch / "classes-iPhone").write_text("SessionUITests")
            (batch / "ok-iPhone").touch()
            (batch / "sheets-ok-iPhone").touch()
            (batch / "iPhone.log").write_text("""Test Suite 'SessionUITests' started at 12.
Test Case '-[TailtermUITests.SessionUITests testTheKeyboardOfTheIPadLeavesTheExtraKeysWhole]' skipped (0.055 seconds).
Test Suite 'SessionUITests' passed at 12.""")
            name = "iPhone/SessionUITests"
            (out / "plan.json").write_text(json.dumps(dict(keys={name: "key"}, reused={}, supported=True,
                                                           expected={"SessionUITests": ["testTheKeyboardOfTheIPadLeavesTheExtraKeysWhole"]})))
            with patch.dict(os.environ, GITHUB_RUN_ID="456", GITHUB_STEP_SUMMARY=str(out / "summary")):
                mac.finish(out, out / "receipt", "ref")
            receipt = mac.read(out / "receipt", "ref")
            self.assertNotIn(name, receipt["passes"])
            self.assertNotIn(name, receipt["failures"])
            self.assertIn(name, (out / "summary").read_text())

    def test_failure_does_not_discard_a_passing_sibling(self):
        _, initial = self.make_plan({"passes": {}, "failures": []})
        if not initial["supported"]:
            self.skipTest("Unfiltered scheme")
        pending = {"iPhone/MachineUITests", "iPhone/ManualNoticeUITests", "iPad/ManualNoticeUITests"}
        previous = {"passes": {n: [v, "123"] for n, v in initial["keys"].items() if n not in pending}, "failures": []}
        out, plan = self.make_plan(previous)
        folder = out / "rest"
        cases = "\n".join(
            f"Test Case '-[TailtermUITests.ManualNoticeUITests {method}]' passed (0.2 seconds)."
            for method in plan["expected"]["ManualNoticeUITests"]
        )
        good = f"Test Suite 'ManualNoticeUITests' started at 12.\n{cases}\nTest Suite 'ManualNoticeUITests' passed at 12."
        bad = """Test Suite 'MachineUITests' started at 12.
Test Case '-[TailtermUITests.MachineUITests testMachinePreferencesSurviveRelaunch]' failed (1 seconds).
Test Suite 'MachineUITests' failed at 12."""
        for family in mac.RECORDINGS:
            (folder / (family + ".log")).write_text(good + ("\n" + bad if family == "iPhone" else ""))
            (folder / ("ok-" + family)).touch()
            (folder / ("sheets-ok-" + family)).touch()
        result, _, _ = mac.collect(out, plan, "456")
        self.assertEqual(result["failures"], ["iPhone/MachineUITests"])
        (folder / "sheets-ok-iPhone").unlink()
        result, _, _ = mac.collect(out, plan, "456")
        self.assertEqual(set(result["failures"]), pending - {"iPad/ManualNoticeUITests"})
        with patch("builtins.print") as minimum:
            mac.failed_batch(folder, "iPhone")
            minimum.assert_called_once_with(6)
        (folder / "iPhone.log").write_text(good + "\n" + bad + "\nxcodebuild: error: Failed to save result bundle.")
        with self.assertRaises(SystemExit):
            mac.failed_batch(folder, "iPhone")

    def test_exit_65_requires_attributed_and_complete_results(self):
        good = """Test Suite 'EndedShellTests' started at 12.
Test Case '-[TailtermTests.EndedShellTests testLateKeyAndTurnDoNotHoldTheConnection]' passed (1 seconds).
Test Suite 'EndedShellTests' passed at 12."""
        bad = "Test Suite 'MachineUITests' failed at 12."
        failed_run = "\u200b✘ Test run with 2 tests failed after 1 second with 1 issue."
        with tempfile.TemporaryDirectory() as output:
            root = Path(output)
            folder = root / "rest"
            folder.mkdir()
            (root / "plan.json").write_text(json.dumps(dict(supported=True, expected=mac.methods(self.files))))
            for reason, names, log in [
                ("no failure", "EndedShellTests", good),
                ("incomplete", "EndedShellTests,MachineUITests", good.rsplit("\n", 1)[0] + "\n" + bad),
                ("unattributed Swift run", "MachineUITests", bad + "\n" + failed_run),
                ("unknown issue", "MachineUITests", bad + "\n✘ «unknown» recorded an issue at test.swift:1"),
            ]:
                with self.subTest(reason=reason), self.assertRaises(SystemExit):
                    (folder / "classes-iPhone").write_text(names)
                    (folder / "iPhone.log").write_text(log)
                    mac.failed_batch(folder, "iPhone")
            for name, failure in [("SlowDeviceTests", "✘ Suite SlowDeviceTests failed after 1 second."),
                                  ("publishedVectors", "✘ Test publishedVectors() failed after 1 second.")]:
                with self.subTest(name=name), patch("builtins.print") as minimum:
                    (folder / "classes-iPhone").write_text(name)
                    (folder / "iPhone.log").write_text("\u200b" + failure + "\n" + failed_run)
                    mac.failed_batch(folder, "iPhone")
                    minimum.assert_called_once_with(0)

    def test_no_capture_on_phone(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertFalse(mac.batch(Path(folder), "iPhone", {"WorkspaceWindowUITests"}, False))

    def test_receipt(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "results"
            mac.save(path, "ref", {"passes": {"one": ["key", "123"]}, "failures": []})
            self.assertTrue(mac.read(path, "ref")["passes"])
            self.assertFalse(mac.read(path, "other")["passes"])
            path.write_text(path.read_text().replace("key", "bad"))
            self.assertFalse(mac.read(path, "ref")["passes"])
            path.write_bytes(b"\xff")
            self.assertFalse(mac.read(path, "ref")["passes"])

    def test_cancelled(self):
        first = """Test Suite 'MachineUITests' started at 12.
Test Case '-[TailtermUITests.MachineUITests testMachinePreferencesSurviveRelaunch]' passed (1 seconds).
Test Suite 'MachineUITests' passed at 12.
"""
        second = """Test Suite 'WorkspaceUITests' started at 12.
Test Case '-[TailtermUITests.WorkspaceUITests testNavigationAndAppearance]' passed (1 seconds).
"""
        methods = mac.methods(self.files)
        self.assertEqual(mac.outcomes(first + second, methods, "iPhone")[0], {"MachineUITests"})
        for bad in ["failed", "skipped"]:
            self.assertFalse(mac.outcomes(first.replace("passed (", bad + " (") + first, methods, "iPhone")[0])
        output, plan = self.make_plan({"passes": {}, "failures": []})
        (output / "rest/iPhone.log").write_text(first + second)
        # A later cancellation cannot invalidate an earlier successful batch.
        self.assertFalse(mac.collect(output, plan, "123")[0]["passes"])
        (output / "rest/ok-iPhone").touch()
        (output / "rest/sheets-ok-iPhone").touch()
        checkpoint, _, _ = mac.collect(output, plan, "123")
        self.assertEqual(set(checkpoint["passes"]), {"iPhone/MachineUITests"})
        (output / "rest/iPhone.log").write_text(first.replace("passed (", "failed ("))
        self.assertFalse(mac.collect(output, plan, "123")[0]["passes"])
        self.assertFalse(mac.outcomes(first.split("passed at")[0], methods, "iPhone")[0])
        self.assertFalse(mac.outcomes(second + "Test Suite 'WorkspaceUITests' passed at 12.", methods, "iPhone")[0])

    def make_plan(self, previous, full=False, files=None):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        output = Path(temp.name)
        runtime = {"identifier": "x.SimRuntime.iOS-26-0", "version": "26.0", "isAvailable": True,
                   "supportedDeviceTypes": [{"identifier": "x.SimDeviceType." + f} for f in mac.RECORDINGS]}
        with patch("builtins.print"):
            mac.plan(output, files or self.files, "Xcode", {"runtimes": [runtime]}, previous, full)
        return output, json.loads((output / "plan.json").read_text())

    def test_round_trip(self):
        output, plan = self.make_plan({"passes": {}, "failures": []})
        if not plan["supported"]:
            for family in mac.RECORDINGS:
                self.assertEqual((output / "rest" / ("arguments-" + family)).read_text(), "")
            self.assertFalse(plan["reused"])
            return
        self.assertEqual(len(plan["keys"]), 2 * len(mac.MODULES) + 2)
        self.assertNotEqual(plan["keys"]["iPad/BridgeTests"], plan["keys"]["iPhone/BridgeTests"])
        self.assertEqual((output / "rest/arguments-iPad").read_text(), "")
        previous = {"passes": {n: [key, "123"] for n, key in plan["keys"].items()}, "failures": []}
        warm, cached = self.make_plan(previous)
        self.assertFalse(any((warm / folder).exists() for folder in ["release", "debug", "first", "rest"]))
        self.assertEqual(mac.collect(warm, cached, "456")[0], previous)
        (warm / "debug-started").touch()
        self.assertNotIn("Debug", mac.collect(warm, cached, "456")[0]["passes"])
        path = mac.source("ManualNoticeUITests")
        changed, partial = self.make_plan(previous, files={**self.files, path: self.files[path] + b"\n// edit"})
        self.assertEqual(len(partial["reused"]), len(plan["keys"]) - 2)
        for family in mac.RECORDINGS:
            self.assertEqual((changed / "rest" / ("arguments-" + family)).read_text(),
                             "-only-testing:TailtermUITests/ManualNoticeUITests\n")
        forced, all_tests = self.make_plan(previous, True)
        self.assertFalse(all_tests["reused"])
        cancelled, _, _ = mac.collect(forced, all_tests, "456")
        self.assertFalse(cancelled["passes"])
        self.assertTrue((forced / "release").exists())
        previous["failures"] = ["iPhone/ConnectionUITests"]
        del previous["passes"]["iPhone/ConnectionUITests"]
        del previous["passes"]["iPhone/BridgeTests"]
        retry, _ = self.make_plan(previous)
        self.assertEqual((retry / "first/arguments-iPhone").read_text(), "-only-testing:TailtermUITests/ConnectionUITests\n")
        self.assertEqual((retry / "rest/arguments-iPhone").read_text(), "-only-testing:TailtermTests/BridgeTests\n")
        self.assertFalse((retry / "first/arguments-iPad").exists())

    def test_swift_failures_are_attributed(self):
        log = """​✘ Suite SlowDeviceTests failed after 1 second.
​✘ Test publishedVectors() failed after 1 second."""
        self.assertEqual(mac.failed_classes(log), {"SlowDeviceTests", "publishedVectors"})

    def test_swift_testing(self):
        expectation = {"SomeTests": ["example"], "publishedVectors": ["publishedVectors"]}
        text = """◇ Suite SomeTests started.
​✔ Test example(_:) with 2 test cases passed after 1 second.
✔ Suite SomeTests passed after 1 second.
◇ Test publishedVectors() started.
✔ Test publishedVectors() passed after 0.001 seconds."""
        self.assertEqual(mac.outcomes(text, expectation, "iPhone")[0], set(expectation))
        self.assertEqual(mac.outcomes(text.replace("✔ Test example", "✘ Test example").replace("cases passed", "cases failed"),
                                    expectation, "iPhone")[0], {"publishedVectors"})

    def test_unknown_video_and_class(self):
        for path, data in [("ios/Packages/Access/Package.swift", b".package(path: computed)"),
                           ("ios/UITests/NewTests.swift", b"class NewTests: XCTestCase {}"),
                           (mac.source("MachineUITests"), self.files[mac.source("MachineUITests")] + b'\nmark("new-start")')]:
            output, plan = self.make_plan({"passes": {}, "failures": []}, files={**self.files, path: data})
            self.assertFalse(plan["supported"])
            self.assertEqual((output / "rest/arguments-iPhone").read_text(), "")


if __name__ == "__main__":
    unittest.main()
