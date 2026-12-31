"""Exercise the actual Mac inputs, plus damaged receipts and interrupted Xcode output."""
import json
import os
import re
import subprocess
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
        self.assertNotIn("ConnectionTests", changed)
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

    def hidden_skips(self, text):
        """What leaves a test out without XCTest saying so: a return by device and a disabled @Test or @Suite."""
        code = re.sub(r'"(?:\\.|[^"\\\n])*"', '""', text)
        found = []
        functions = list(re.finditer(r"\bfunc (\w+)\(", code))
        device = r"(?:userInterfaceIdiom|\b(?:pad|phone|tablet)\b)"
        for leave in re.finditer(rf"\b(?:guard|if)\b[^\n{{}}]*{device}[^{{}}]*\{{\s*return\b", code):
            before = [f for f in functions if f.start() < leave.start()]
            if not before:
                continue
            function = before[-1]
            attributes = code[before[-2].end() if len(before) > 1 else 0:function.start()]
            if not (function[1].startswith("test") or "@Test" in attributes):
                continue
            found.append(function[1])
        for attribute in re.finditer(r"@(?:Test|Suite)\(", code):
            depth, end = 1, attribute.end()
            while depth and end < len(code):
                depth += {"(": 1, ")": -1}.get(code[end], 0)
                end += 1
            if re.search(r"\.(?:disabled|enabled)\b", code[attribute.end():end]):
                found.append("disabled")
        return found

    def test_hidden_skips_are_noticed(self):
        for text, found in (
            ("func testA() {\n guard pad else { return }\n XCTAssert(x)\n}", ["testA"]),
            ("func testA() {\n guard UIDevice.current.userInterfaceIdiom == .pad else {\n return\n }\n}", ["testA"]),
            ("func testA() {\n launch()\n if !pad { return }\n}", ["testA"]),
            ("@Test func wide() {\n if phone { return }\n}", ["wide"]),
            ("func testA() {\n XCTAssert(x)\n guard pad else { return }\n}", ["testA"]),
            ("func open() {\n guard pad else { return }\n}", []),
            ("func testA() {\n if pad { tap() }\n}", []),
            ('@Test(\n "a (b",\n arguments: list(1),\n .disabled("later"))\nfunc a() {}', ["disabled"]),
            ("@Suite(\n .enabled(if: flag)\n)\nstruct A {}", ["disabled"]),
            ('@Test("a.disabled") func a() { button.disabled(true) }', []),
        ):
            self.assertEqual(self.hidden_skips(text), found, text)

    def skips_in_the_code(self):
        """(family, class, method) of every test that skips itself on a device. Another kind of skip fails here."""
        found = set()
        # The condition as written, and the device that does not meet it.
        devices = {"XCTSkipUnless(pad)": "iPhone", "XCTSkipIf(pad)": "iPad",
                   "XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)": "iPhone",
                   "XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)": "iPad"}
        for path, data in self.files.items():
            if not path.startswith(("ios/UITests/", "ios/AppTests/")):
                continue
            text = data.decode()
            self.assertEqual(self.hidden_skips(text), [], path)
            method = None
            for line in text.splitlines():
                if declared := re.search(r"\bfunc (\w+)\(", line):
                    method = declared[1]
                if "XCTSkip" not in line:
                    continue
                condition = line.strip().removeprefix("try ")
                self.assertIn(condition, devices, path)
                self.assertTrue(method and method.startswith("test"), f"{path}: a skip outside a test")
                found.add((devices[condition], Path(path).stem, method))
        return found

    def test_the_declared_skips_are_those_of_the_code(self):
        self.assertEqual(mac.NOT_APPLICABLE, self.skips_in_the_code())

    def test_a_green_run_of_each_device_proves_every_class(self):
        expected = mac.methods(self.files)
        skips = self.skips_in_the_code()
        for family in mac.RECORDINGS:
            log = []
            for name, methods in expected.items():
                text = self.files[mac.source(name)].decode()
                if re.search(rf"\bclass {name}\s*:\s*XCTestCase", text):
                    log.append(f"Test Suite '{name}' started at 12.")
                    for method in methods:
                        state = "skipped" if (family, name, method) in skips else "passed"
                        log.append(f"Test Case '-[{mac.target_for(name)}.{name} {method}]' {state} (0.1 seconds).")
                    log.append(f"Test Suite '{name}' passed at 12.")
                else:
                    suite = re.search(rf"\bstruct {name}\b", text)
                    log += [f"◇ Suite {name} started."] if suite else []
                    for method in methods:
                        log += [] if suite else [f"◇ Test {method}() started."]
                        log.append(f"✔ Test {method}() passed after 0.1 seconds.")
                    log += [f"✔ Suite {name} passed after 0.1 seconds."] if suite else []
            passed, partial = mac.outcomes("\n".join(log), expected, family)
            self.assertEqual(set(expected) - passed - partial, set(), family)
            self.assertEqual(partial, {name for device, name, _ in skips if device == family}, family)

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
        previous = {"passes": {n: [key, "123"] for n, key in initial["keys"].items() if n != name}, "failures": [],
                    "skips": self.skips_of(initial["keys"])}
        output, plan = self.make_plan(previous)
        (output / "prova-ok").touch()
        folder = output / "rest"
        self.assertEqual((folder / "minimum-iPad").read_text(), "5")
        log = """Test Suite 'ManualNoticeUITests' started at 12.
Test Case '-[TailtermUITests.ManualNoticeUITests testAddingIsOfferedOnlyWhenItWorks]' passed (0.2 seconds).
Test Suite 'ManualNoticeUITests' passed at 12."""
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

    def skips_of(self, keys):
        return {name: mac.declared_skips(name) for name in keys if mac.declared_skips(name)}

    def finish_session(self, log, methods):
        """The receipt and the summary of one sealed iPhone batch of SessionUITests with this log."""
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        out = Path(temp.name)
        batch = out / "rest"
        batch.mkdir()
        (batch / "classes-iPhone").write_text("SessionUITests")
        (batch / "ok-iPhone").touch()
        (batch / "sheets-ok-iPhone").touch()
        (batch / "iPhone.log").write_text(log)
        (out / "plan.json").write_text(json.dumps(dict(keys={"iPhone/SessionUITests": "key"}, reused={},
                                                       supported=True, expected={"SessionUITests": methods})))
        with patch.dict(os.environ, GITHUB_RUN_ID="456", GITHUB_STEP_SUMMARY=str(out / "summary"),
                        GITHUB_SERVER_URL="https://github.com", GITHUB_REPOSITORY="sample/repo"):
            try:
                mac.finish(out, out / "receipt", "ref")
            except SystemExit:
                pass
        return mac.read(out / "receipt", "ref"), (out / "summary").read_text()

    def test_a_pass_with_declared_skips_is_reused_while_the_list_is_the_same(self):
        name, skipped = "iPhone/SessionUITests", "testTheKeyboardOfTheIPadLeavesTheExtraKeysWhole"
        def case(method, state):
            return f"Test Case '-[TailtermUITests.SessionUITests {method}]' {state} (0.1 seconds)."
        def log(*cases):
            return "\n".join(["Test Suite 'SessionUITests' started at 12.", *cases,
                              "Test Suite 'SessionUITests' passed at 12."])
        methods = sorted([skipped, "testOpen"])
        receipt, summary = self.finish_session(log(case(skipped, "skipped"), case("testOpen", "passed")), methods)
        self.assertEqual(receipt["passes"], {name: ["key", "456"]})
        self.assertEqual(receipt["skips"], {name: [skipped]})
        self.assertIn(f"Pulos declarados neste aparelho — {name}.{skipped}", summary)

        def reused(record, declared=mac.NOT_APPLICABLE):
            with patch.object(mac, "NOT_APPLICABLE", declared):
                return set(mac.reusable_passes({name: "key"}, [record], set()))

        self.assertEqual(reused(receipt), {name})
        with self.subTest("a name enters the list"):
            self.assertEqual(reused(receipt, mac.NOT_APPLICABLE | {("iPhone", "SessionUITests", "testOpen")}), set())
        with self.subTest("a name leaves the list"):
            self.assertEqual(reused(receipt, mac.NOT_APPLICABLE - {("iPhone", "SessionUITests", skipped)}), set())
        for label, names in [("one skip more", [skipped, "testOpen"]), ("one skip less", [])]:
            with self.subTest(label):
                self.assertEqual(reused(dict(receipt, skips={name: names})), set())
        with self.subTest("a receipt that does not name them"):
            self.assertEqual(reused({"passes": receipt["passes"], "failures": []}), set())

        for label, cases in [("skip not declared", [case(skipped, "skipped"), case("testOpen", "skipped")]),
                             ("test absent", [case(skipped, "skipped")]),
                             ("failure", [case(skipped, "skipped"), case("testOpen", "failed")])]:
            with self.subTest(label):
                receipt, _ = self.finish_session(log(*cases), methods)
                self.assertEqual((receipt["passes"], receipt["failures"]), ({}, [name]))

    def test_failure_does_not_discard_a_passing_sibling(self):
        _, initial = self.make_plan({"passes": {}, "failures": []})
        if not initial["supported"]:
            self.skipTest("Unfiltered scheme")
        pending = {"iPhone/MachineUITests", "iPhone/ManualNoticeUITests", "iPad/ManualNoticeUITests"}
        previous = {"passes": {n: [v, "123"] for n, v in initial["keys"].items() if n not in pending}, "failures": [],
                    "skips": self.skips_of(initial["keys"])}
        out, plan = self.make_plan(previous)
        (out / "prova-ok").touch()
        folder = out / "rest"
        good = """Test Suite 'ManualNoticeUITests' started at 12.
Test Case '-[TailtermUITests.ManualNoticeUITests testAddingIsOfferedOnlyWhenItWorks]' passed (0.2 seconds).
Test Suite 'ManualNoticeUITests' passed at 12."""
        bad = """Test Suite 'MachineUITests' started at 12.
Test Case '-[TailtermUITests.MachineUITests testMachinePreferencesSurviveRelaunch]' failed (1 seconds).
Test Suite 'MachineUITests' failed at 12."""
        for family in mac.RECORDINGS:
            (folder / (family + ".log")).write_text(good + ("\n" + bad if family == "iPhone" else ""))
            (folder / ("ok-" + family)).touch()
            (folder / ("sheets-ok-" + family)).touch()
        result, _ = mac.collect(out, plan, "456")
        self.assertEqual(result["failures"], ["iPhone/MachineUITests"])
        (folder / "sheets-ok-iPhone").unlink()
        result, _ = mac.collect(out, plan, "456")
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

    def family_keys(self, family):
        return {*mac.once(family), *mac.MODULES}

    def limit(self, family):
        """What no division can better: TARGET, or the fixed steps of the first job when they pass it."""
        fixed = mac.estimate(family, mac.once(family))
        return mac.TARGET if fixed <= mac.TARGET else fixed + mac.GAIN

    def test_the_first_job_is_expected_to_take_what_it_took(self):
        self.assertEqual({f: mac.estimate(f, mac.once(f)) / 60 for f in mac.RECORDINGS}, {"iPhone": 51, "iPad": 28})

    def entries(self, planned, family):
        return [set(e["classes"].split(",")) for e in planned["include"] if e["family"] == family]

    def test_full_run_divides_every_class_among_as_few_jobs_as_fit(self):
        _, plan = self.make_plan({"passes": {}, "failures": []})
        if not plan["supported"]:
            self.skipTest("Unfiltered scheme")
        planned = mac.matrix(self.files, {}, False)
        for family in mac.RECORDINGS:
            parts = self.entries(planned, family)
            self.assertTrue(1 < len(parts) <= mac.CAP[family])
            self.assertEqual(set().union(*parts), self.family_keys(family))
            self.assertEqual(sum(map(len, parts)), len(self.family_keys(family)))
            self.assertLessEqual(mac.once(family), parts[0])
            for part in parts:
                self.assertLessEqual(mac.estimate(family, part), self.limit(family), (family, sorted(part)))
            if mac.estimate(family, mac.once(family)) > mac.TARGET:
                self.assertEqual(parts[0], mac.once(family))
            fewer = mac.share(family, self.family_keys(family), set(mac.MODULES), len(parts) - 1)
            self.assertGreater(max(mac.estimate(family, part) for part in fewer), self.limit(family))

    def test_prova_leaves_less_debug_work_in_the_first_part(self):
        for family in mac.RECORDINGS:
            parts = mac.split(family, self.family_keys(family))
            before = mac.share(family, self.family_keys(family) - {"Prova"}, set(mac.MODULES), len(parts))

            def debug_seconds(part):
                return sum(mac.seconds(family, name) for name in part - mac.ONCE)

            self.assertLess(debug_seconds(parts[0]), debug_seconds(before[0]))
            for part in parts[1:]:
                self.assertLess(debug_seconds(parts[0]), debug_seconds(part))

    def test_every_class_of_today_has_a_time_on_both_devices(self):
        for family in mac.RECORDINGS:
            self.assertEqual(mac.unmeasured(family, {*mac.ONCE, *mac.MODULES}), [])

    def test_a_class_without_a_time_is_counted_high_and_named_in_the_summary(self):
        with patch.dict(mac.MODULES, {"NewUITests": mac.APP, "NewTests": mac.APP}):
            for family in mac.RECORDINGS:
                self.assertEqual(mac.unmeasured(family, {*mac.ONCE, *mac.MODULES}), ["NewTests", "NewUITests"])
                measured = sorted(mac.TIMES[family][n] for n in mac.UI if n in mac.TIMES[family])
                self.assertGreaterEqual(mac.seconds(family, "NewUITests"), measured[len(measured) // 2])
                self.assertGreaterEqual(mac.seconds(family, "NewTests"), 60)
            with patch.object(mac, "recognized", return_value=True), patch("builtins.print"):
                text = mac.summary(self.files, mac.matrix(self.files, {}, True))
        # Each family names both, in the part that holds each one.
        named = [n for line in text.splitlines() if "não medida: " in line
                 for n in line.split(": ", 1)[1].split(", ")]
        self.assertEqual(sorted(named), sorted(["NewTests", "NewUITests"] * len(mac.RECORDINGS)))

    def divide(self, modules):
        """The matrix, the verdict of a green run of it and the warnings, for a suite of these classes."""
        with patch.dict(mac.MODULES, dict.fromkeys(modules, mac.APP), clear=True), \
                patch.object(mac, "recognized", return_value=True), patch("builtins.print") as printed:
            planned = mac.matrix(self.files, {}, True)
            problems = mac.verify(self.files, planned, self.proofs(planned), "head")
            parts = {family: self.entries(planned, family) for family in mac.RECORDINGS}
            estimates = {family: [mac.estimate(family, p) for p in parts[family]] for family in mac.RECORDINGS}
            fewer = {family: max(mac.estimate(family, p) for p in mac.share(
                family, {*mac.once(family), *modules}, set(modules), len(parts[family]) - 1))
                for family in mac.RECORDINGS if len(parts[family]) > 1}
        self.assertEqual(problems, [])
        for family in mac.RECORDINGS:
            self.assertEqual(set().union(*parts[family]), {*mac.once(family), *modules})
            self.assertEqual(sum(map(len, parts[family])), len(mac.once(family)) + len(modules))
        warnings = "\n".join(str(c.args[0]) for c in printed.call_args_list)
        return planned, parts, estimates, fewer, warnings

    def proofs(self, planned):
        return {f"{e['family']}_{e['part']}": json.dumps(
            {"sha": "head", "plan": e["plan"], "assigned": e["classes"].split(","),
             "proven": e["classes"].split(","), "unfiltered": False}) for e in planned["include"]}

    def test_the_number_of_macs_grows_with_the_suite(self):
        counts = []
        for size in (1, 47, 80):
            _, parts, estimates, fewer, warnings = self.divide([f"New{n}Tests" for n in range(size)])
            counts.append(len(parts["iPhone"]))
            for family in mac.RECORDINGS:
                self.assertLessEqual(max(estimates[family]), self.limit(family), (size, family))
                if family in fewer:
                    self.assertGreater(fewer[family], self.limit(family), (size, family))
            # The fixed steps of the first iPhone job pass the target by themselves, and the summary says so.
            self.assertEqual([w for w in warnings.splitlines() if "iPhone:" not in w], [], size)
        self.assertEqual(counts[0], 1)
        self.assertTrue(1 < counts[1] < counts[2] <= mac.CAP["iPhone"], counts)

    def test_the_cap_holds_and_warns_when_no_division_fits(self):
        _, parts, _, _, warnings = self.divide([f"New{n}UITests" for n in range(80)])
        for family in mac.RECORDINGS:
            self.assertEqual(len(parts[family]), mac.CAP[family])
            self.assertIn(f"{family}: {mac.CAP[family]} Macs do not keep every part within 45 minutes", warnings)

    def test_a_class_above_the_target_takes_a_part_of_its_own(self):
        with patch.dict(mac.TIMES["iPhone"], {"HugeTests": 3000, "SmallTests": 900}):
            planned, parts, _, _, warnings = self.divide(["HugeTests", "SmallTests"])
        self.assertIn("iPhone: HugeTests alone is expected to pass 45 minutes", warnings)
        self.assertEqual([p - mac.ONCE for p in parts["iPhone"] if "HugeTests" in p], [{"HugeTests"}])

    def test_the_terminal_script_needs_tests_that_ran(self):
        """The real script, with an xcodebuild that succeeds and a result bundle that says what ran."""
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "xcodebuild").write_text('#!/bin/bash\n[[ " $* " == *" -resultBundlePath $WORK/terminal.xcresult "* ]]\n')
            (root / "xcrun").write_text('#!/bin/bash\n[[ "$1 $2 $3 $4" == "xcresulttool get test-results summary" ]] && '
                                        'printf %s "$SUMMARY"\n')
            for tool in ("xcodebuild", "xcrun"):
                (root / tool).chmod(0o755)
            script = Path(mac.__file__).with_name("terminal.sh")
            for label, summary, green in [
                ("tests passed", '{"totalTestCount": 94, "passedTests": 94, "failedTests": 0}', True),
                ("only the total", '{"totalTestCount": 94}', True),
                ("nothing ran", '{"totalTestCount": 0, "passedTests": 0, "failedTests": 0}', False),
                ("every test skipped", '{"totalTestCount": 3, "passedTests": 0, "skippedTests": 3}', False),
                ("no counts", '{"title": "Test"}', False),
                ("no summary", "", False),
            ]:
                with self.subTest(label):
                    env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", WORK=str(root), SUMMARY=summary)
                    run = subprocess.run(["bash", str(script), "id", str(root)], env=env, capture_output=True,
                                         timeout=60)
                    self.assertEqual(run.returncode == 0, green, run.stderr)

    def test_no_test_is_skipped_on_both_devices(self):
        skipped = {family: {(owner, method) for device, owner, method in mac.NOT_APPLICABLE if device == family}
                   for family in mac.RECORDINGS}
        self.assertEqual(skipped["iPhone"] & skipped["iPad"], set())

    def test_the_terminal_tests_are_asked_of_one_iphone_job(self):
        self.assertEqual(mac.once("iPhone") - mac.once("iPad"), {"Terminal"})
        with patch.object(mac, "recognized", return_value=True), patch("builtins.print"):
            planned = mac.matrix(self.files, {}, True)
            holders = [(e["family"], e["part"]) for e in planned["include"] if "Terminal" in e["classes"].split(",")]
            self.assertEqual(holders, [("iPhone", 1)])
            good = self.proofs(planned)
            self.assertEqual(mac.verify(self.files, planned, good, "head"), [])
            # The job that had them did not run them.
            first = json.loads(good["iPhone_1"])
            first["proven"].remove("Terminal")
            self.assertIn("iPhone_1: without proof Terminal",
                          mac.verify(self.files, planned, dict(good, iPhone_1=json.dumps(first)), "head"))
            # No job was asked for them.
            without = [dict(e, classes=",".join(n for n in e["classes"].split(",") if n != "Terminal"))
                       for e in planned["include"]]
            without = {"include": [dict(e, plan=mac.plan_id(without)) for e in without]}
            problems = mac.verify(self.files, without, self.proofs(without), "head")
            self.assertIn("iPhone: in no job Terminal", problems)

    def test_a_part_without_the_terminal_tests_is_expected_sooner(self):
        with_them = {*mac.once("iPhone"), "BridgeTests"}
        self.assertEqual(mac.estimate("iPhone", with_them) - mac.estimate("iPhone", with_them - {"Terminal"}),
                         mac.TERMINAL_SECONDS)
        self.assertLess(mac.estimate("iPhone", {"BridgeTests"}), 15 * 60)

    def test_a_missing_or_foreign_part_fails_macos(self):
        modules = [f"New{n}Tests" for n in range(80)]
        planned, parts, _, _, _ = self.divide(modules)
        last = f"iPhone_{len(parts['iPhone'])}"
        with patch.dict(mac.MODULES, dict.fromkeys(modules, mac.APP), clear=True), \
                patch.object(mac, "recognized", return_value=True):
            good = self.proofs(planned)
            self.assertEqual(mac.verify(self.files, planned, good, "head"), [])
            missing = {k: v for k, v in good.items() if k != last}
            for absent in (missing, dict(good, **{last: ""})):
                self.assertIn(f"{last}: no proof from this job", mac.verify(self.files, planned, absent, "head"))
            other = dict(json.loads(good[last]), plan="0" * 16)
            self.assertIn(f"{last}: proof of another division",
                          mac.verify(self.files, planned, dict(good, **{last: json.dumps(other)}), "head"))
            self.assertIn("proof of a part that was not planned: iPhone_9",
                          mac.verify(self.files, planned, dict(good, iPhone_9=good[last]), "head"))
            short = {"include": [e for e in planned["include"] if f"{e['family']}_{e['part']}" != last]}
            self.assertTrue(mac.verify(self.files, short, missing, "head"))

    def test_new_class_joins_the_lighter_job(self):
        modules = [*mac.MODULES, "NewUITests"]
        for family in mac.RECORDINGS:
            everything = {*mac.once(family), *modules}
            parts = mac.split(family, everything, modules)
            self.assertEqual(sum("NewUITests" in part for part in parts), 1)
            before = [mac.estimate(family, part - {"NewUITests"}) for part in parts]
            self.assertIn("NewUITests", parts[before.index(min(before))])

    def test_the_times_decide_the_number_of_jobs(self):
        def jobs(*names):
            return len(mac.split("iPhone", set(names)))
        self.assertEqual(jobs(), 1)
        self.assertEqual(jobs("Release", "Debug"), 1)
        self.assertEqual(jobs("HomonymUITests", "PreferenceFailureUITests", "ListStateUITests"), 1)
        self.assertEqual(jobs("RemovalUITests", "HomonymUITests", "PreferenceFailureUITests", "ConnectionUITests"), 2)
        for part in mac.split("iPhone", {"RemovalUITests"}):
            self.assertEqual(part, self.family_keys("iPhone"))
        # Classes that the plan has no time for still ask for more Macs, never more than CAP.
        new = [f"New{n}UITests" for n in range(40)]
        self.assertEqual(len(mac.split("iPhone", set(new), new)), mac.CAP["iPhone"])
        # One class above the target is a warning. More Macs would not shorten it.
        with patch.dict(mac.TIMES["iPhone"], {"RemovalUITests": 3000}):
            self.assertEqual(jobs("RemovalUITests", "WorkspaceUITests"), 1)
            self.assertEqual(mac.too_long("iPhone", {"RemovalUITests", "WorkspaceUITests"}), ["RemovalUITests"])

    def run_job(self, folder, entry, failing=()):
        """Plan and finish one Mac job as the workflow does, with a log that Xcode could have written."""
        family, part = entry["family"], entry["part"]
        cache = folder / ".mac-results.json"
        output = Path(tempfile.mkdtemp(prefix=f"{family}-{part}-", dir=folder))
        runtime = {"identifier": "x.SimRuntime.iOS-26-0", "version": "26.0", "isAvailable": True,
                   "supportedDeviceTypes": [{"identifier": "x.SimDeviceType." + f} for f in mac.RECORDINGS]}
        records = [mac.read(path, "ref") for path in sorted(folder.glob(f".mac-results-{family}-*.json"))]
        with patch("builtins.print"):
            mac.plan(output, self.files, "Xcode", {"runtimes": [runtime]}, records, False, family,
                     set(entry["classes"].split(",")))
        ran = set()
        for batch in (output / "first", output / "rest"):
            if not batch.exists():
                continue
            names = (batch / ("classes-" + family)).read_text().split(",")
            ran.update(names)
            lines = []
            for name in names:
                state = "failed" if name in failing else "passed"
                lines.append(f"Test Suite '{name}' started at 12.")
                for method in mac.methods(self.files)[name]:
                    result = "skipped" if (family, name, method) in mac.NOT_APPLICABLE else state
                    lines.append(f"Test Case '-[{mac.target_for(name)}.{name} {method}]' {result} (1 seconds).")
                lines.append(f"Test Suite '{name}' {state} at 12.")
            (batch / (family + ".log")).write_text("\n".join(lines))
            (batch / ("ok-" + family)).touch()
            (batch / ("sheets-ok-" + family)).touch()
        for name in ("release", "debug", "prova", "terminal"):
            if (output / name).exists():
                (output / (name + "-ok")).touch()
        github = folder / f"output-{family}-{part}"
        github.unlink(missing_ok=True)
        with patch.dict(os.environ, GITHUB_RUN_ID="456", GITHUB_STEP_SUMMARY=str(folder / "summary"),
                        GITHUB_SERVER_URL="https://github.com", GITHUB_REPOSITORY="sample/repo",
                        GITHUB_OUTPUT=str(github), GITHUB_SHA="head", FAMILY=family, MAC_PART=str(part),
                        MAC_PLAN=entry.get("plan", "")):
            try:
                mac.finish(output, cache, "ref")
                green = True
            except SystemExit:
                green = False
        cache.replace(folder / f"saved-{family}-{part}")
        label, _, proof = github.read_text().strip().partition("=")
        return green, ran, {label: proof}

    def test_each_half_keeps_its_results_and_a_repeat_runs_only_the_rest(self):
        if not mac.recognized(self.files):
            self.skipTest("Unfiltered scheme")
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            planned = mac.matrix(self.files, {}, False)
            proofs, broken = {}, None
            for entry in planned["include"]:
                failing = ()
                if entry["family"] == "iPhone" and entry["part"] == 2:
                    broken = sorted(mac.UI & set(entry["classes"].split(",")))[0]
                    failing = (broken,)
                green, ran, proof = self.run_job(folder, entry, failing)
                self.assertEqual(green, not failing)
                self.assertEqual(ran, set(entry["classes"].split(",")) - mac.ONCE)
                proofs.update(proof)
            self.assertTrue(mac.verify(self.files, planned, proofs, "head"))
            # The next run restores what each job saved, on Linux and then on the Macs.
            for saved in folder.glob("saved-*"):
                saved.replace(folder / (".mac-results-" + saved.name.removeprefix("saved-") + ".json"))
            records = {family: [mac.read(path, "ref") for path in folder.glob(f".mac-results-{family}-*.json")]
                       for family in mac.RECORDINGS}
            self.assertEqual(mac.pending_on_linux(self.files, "iPhone", records["iPhone"], False), {broken, "Prova"})
            self.assertEqual(mac.pending_on_linux(self.files, "iPad", records["iPad"], False), {"Prova"})
            repeat = mac.matrix(self.files, records, False)
            self.assertEqual([(e["family"], e["part"]) for e in repeat["include"]], [("iPhone", 1), ("iPad", 1)])
            proofs = {}
            for entry in repeat["include"]:
                green, ran, proof = self.run_job(folder, entry)
                self.assertTrue(green)
                self.assertEqual(ran, {broken} if entry["family"] == "iPhone" else set())
                proofs.update(proof)
            self.assertEqual(mac.verify(self.files, repeat, proofs, "head"), [])

    def test_failed_bridge_overrules_receipts_with_an_older_pass_in_any_order(self):
        _, old_plan = self.make_plan({"passes": {}, "failures": []})
        if not old_plan["supported"]:
            self.skipTest("Unfiltered scheme")
        bridge = "iPhone/BridgeTests"
        older = {"passes": {bridge: [old_plan["keys"][bridge], "123"]}, "failures": [],
                 "environment": old_plan["environment"]}
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            cache = folder / ".mac-results-iPhone-2.json"
            mac.save(cache, "ref", older)
            first = {"family": "iPhone", "part": 1, "classes": ",".join(sorted(mac.ONCE))}
            green, _, _ = self.run_job(folder, first)
            self.assertTrue(green)
            cache.unlink()
            second = {"family": "iPhone", "part": 2, "classes": "BridgeTests"}
            green, ran, _ = self.run_job(folder, second, {"BridgeTests"})
            self.assertFalse(green)
            self.assertEqual(ran, {"BridgeTests"})
            failed = mac.read(folder / "saved-iPhone-2", "ref")
            self.assertIn(bridge, failed["failures"])
            first_receipt = mac.read(folder / "saved-iPhone-1", "ref")
            # Exercise both newly written receipts and a previous-format
            # receipt that still carries another job's older approval.
            for receipts in ([first_receipt, failed], [older, failed]):
                for previous in (receipts, receipts[::-1]):
                    with self.subTest(previous=previous):
                        self.assertIn("BridgeTests", mac.pending_on_linux(self.files, "iPhone", previous, False))
                        output, retry = self.make_plan(previous)
                        self.assertNotIn(bridge, retry["reused"])
                        self.assertIn("-only-testing:TailtermTests/BridgeTests",
                                      (output / "first/arguments-iPhone").read_text().splitlines())
            self.assertNotIn(bridge, first_receipt["passes"])

    def test_unsupported_package_syntax_plans_and_accepts_unfiltered_jobs(self):
        path = "ios/Packages/Machines/Package.swift"
        manifest = self.files[path]
        self.assertIn(b".package(path:", manifest)
        files = {**self.files, path: manifest.replace(b".package(path:", b".package( path:", 1)}
        output, plan = self.make_plan({"passes": {}, "failures": []}, files=files)
        self.assertFalse(plan["supported"])
        planned = mac.matrix(files, {}, True)
        self.assertEqual([(entry["family"], entry["part"]) for entry in planned["include"]],
                         [("iPhone", 1), ("iPad", 1)])
        proofs = {}
        for entry in planned["include"]:
            family = entry["family"]
            self.assertEqual((output / "rest" / ("arguments-" + family)).read_text(), "")
            proofs[family + "_1"] = json.dumps({
                "sha": "head", "plan": entry["plan"], "assigned": entry["classes"].split(","),
                "proven": sorted(mac.once(entry["family"])), "unfiltered": True,
            })
        self.assertEqual(mac.verify(files, planned, proofs, "head"), [])

    def test_macos_requires_every_class_once(self):
        if not mac.recognized(self.files):
            self.skipTest("Unfiltered scheme")
        planned = mac.matrix(self.files, {}, False)

        def proofs(value):
            result = {}
            for e in value["include"]:
                names = e["classes"].split(",")
                result[f"{e['family']}_{e['part']}"] = json.dumps(
                    {"sha": "head", "plan": e["plan"], "assigned": names, "proven": names, "unfiltered": False})
            return result

        good = proofs(planned)
        self.assertEqual(mac.verify(self.files, planned, good, "head"), [])
        one = json.loads(good["iPad_2"])
        self.assertTrue(mac.verify(self.files, planned, good, "another"))
        for name, value in [
            ("cancelled or absent job", None),
            ("empty job", {"sha": "head", "assigned": [], "proven": [], "unfiltered": False}),
            ("another commit", dict(one, sha="old")),
            ("missing class or media", dict(one, proven=one["proven"][1:])),
            ("another share", dict(one, assigned=one["assigned"][1:])),
            ("unfiltered", dict(one, unfiltered=True)),
        ]:
            with self.subTest(name):
                damaged = dict(good)
                if value is None:
                    del damaged["iPad_2"]
                else:
                    damaged["iPad_2"] = json.dumps(value)
                self.assertTrue(mac.verify(self.files, planned, damaged, "head"))
        first, second, *others = planned["include"]
        # Two jobs that trade classes still cover everything once. Neither ran what was planned.
        ran = [first["classes"].split(","), second["classes"].split(",")]
        ran[0][-1], ran[1][-1] = ran[1][-1], ran[0][-1]
        traded = {"include": [dict(first, classes=",".join(ran[0])), dict(second, classes=",".join(ran[1])), *others]}
        self.assertTrue(mac.verify(self.files, planned, proofs(traded), "head"))
        for label, classes in [("left out", second["classes"].partition(",")[2]),
                               ("twice", second["classes"] + "," + first["classes"].split(",")[-1])]:
            with self.subTest(label):
                wrong = {"include": [first, dict(second, classes=classes), *others]}
                self.assertTrue(mac.verify(self.files, wrong, proofs(wrong), "head"))
        only_phone = [e for e in planned["include"] if e["family"] == "iPhone"]
        for label, entries in [("no iPad job", only_phone), ("no plan", [])]:
            with self.subTest(label):
                self.assertTrue(mac.verify(self.files, {"include": entries}, good, "head"))

    def test_a_step_of_the_first_job_is_required_of_both_devices(self):
        planned = mac.matrix(self.files, {}, False)
        proofs = {}
        for entry in planned["include"]:
            names = entry["classes"].split(",")
            self.assertEqual("Prova" in names, entry["part"] == 1)
            proofs[f"{entry['family']}_{entry['part']}"] = json.dumps(
                {"sha": "head", "plan": entry["plan"], "assigned": names, "proven": names, "unfiltered": False})
        self.assertEqual(mac.verify(self.files, planned, proofs, "head"), [])
        for family in mac.RECORDINGS:
            label = f"{family}_1"
            proof = json.loads(proofs[label])
            proof["proven"].remove("Prova")
            missing_prova = dict(proofs, **{label: json.dumps(proof)})
            self.assertIn(f"{label}: without proof Prova", mac.verify(self.files, planned, missing_prova, "head"))
            no_first = {"include": [entry for entry in planned["include"]
                                    if (entry["family"], entry["part"]) != (family, 1)]}
            problems = mac.verify(self.files, no_first, proofs, "head")
            self.assertTrue(any(family in problem and ("planned" in problem or "part 1" in problem)
                                for problem in problems))

    def test_full_matrix_cannot_be_proven_by_parts_numbered_two(self):
        shifted = {"include": [{"family": family, "part": 2, "classes": ",".join(sorted(self.family_keys(family)))}
                               for family in mac.RECORDINGS]}
        proofs = {f"{family}_2": json.dumps({"sha": "head", "assigned": sorted(self.family_keys(family)),
                                            "proven": sorted(self.family_keys(family)), "unfiltered": False})
                  for family in mac.RECORDINGS}
        problems = mac.verify(self.files, shifted, proofs, "head")
        for family in mac.RECORDINGS:
            self.assertIn(f"{family}: expected exactly one part 1", problems)
            self.assertIn(f"{family}_2: unexpected checks for this part", problems)

    def test_unfiltered_jobs_still_need_a_prova_result_for_each_device(self):
        files = {**self.files, "ios/UITests/Unknown.swift": b"class Unknown: XCTestCase {}"}
        planned = mac.matrix(files, {}, False)
        proofs = {}
        for entry in planned["include"]:
            self.assertEqual(entry["part"], 1)
            proofs[entry["family"] + "_1"] = json.dumps({
                "sha": "head", "plan": entry["plan"], "assigned": entry["classes"].split(","),
                "proven": sorted(mac.once(entry["family"])), "unfiltered": True,
            })
        self.assertEqual(mac.verify(files, planned, proofs, "head"), [])
        for family in mac.RECORDINGS:
            label = f"{family}_1"
            failed = json.loads(proofs[label])
            failed["proven"].remove("Prova")
            problems = mac.verify(files, planned, dict(proofs, **{label: json.dumps(failed)}), "head")
            self.assertIn(f"{label}: without proof Prova", problems)

    def test_part_one_remains_when_all_debug_and_release_results_are_reused(self):
        _, plan = self.make_plan({"passes": {}, "failures": []})
        if not plan["supported"]:
            self.skipTest("Unfiltered scheme")
        receipt = {"passes": {name: [key, "123"] for name, key in plan["keys"].items()},
                   "skips": self.skips_of(plan["keys"]), "failures": [], "environment": plan["environment"]}
        records = {family: [receipt] for family in mac.RECORDINGS}
        planned = mac.matrix(self.files, records, False)
        self.assertEqual([(entry["family"], entry["part"]) for entry in planned["include"]],
                         [("iPhone", 1), ("iPad", 1)])
        for family in mac.RECORDINGS:
            self.assertEqual(mac.pending_on_linux(self.files, family, [receipt], False), {"Prova"})
            self.assertIn("Prova", self.entries(planned, family)[0])

    def test_logs_of_every_job_are_read_together(self):
        sheets = mac.runpy.run_path(str(Path(mac.__file__).with_name("extract-sheets.py")))
        log = ["TAILTERM-UI iPhone:ManualNoticeUITests", "TAILTERM-UI iPad:ManualNoticeUITests"]
        with self.assertRaisesRegex(ValueError, "iPad-notice-names.png.*iPhone-notice-names.png"):
            sheets["extract"](log)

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
        checkpoint, _ = mac.collect(output, plan, "123")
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
        self.assertEqual(len(plan["keys"]), 2 * len(mac.MODULES) + len(mac.ONCE))
        self.assertNotEqual(plan["keys"]["iPad/BridgeTests"], plan["keys"]["iPhone/BridgeTests"])
        self.assertEqual((output / "rest/arguments-iPad").read_text(), "")
        previous = {"passes": {n: [key, "123"] for n, key in plan["keys"].items()}, "failures": [],
                    "skips": self.skips_of(plan["keys"])}
        warm, cached = self.make_plan(previous)
        self.assertFalse(any((warm / folder).exists() for folder in ["release", "debug", "first", "rest"]))
        self.assertTrue((warm / "prova").exists())
        self.assertNotIn("Prova", cached["reused"])
        self.assertEqual(mac.collect(warm, cached, "456")[0]["failures"], ["Prova"])
        (warm / "prova-ok").touch()
        expected = dict(previous["passes"], Prova=[plan["keys"]["Prova"], "456"])
        self.assertEqual(mac.collect(warm, cached, "456")[0], {"passes": expected, "skips": previous["skips"], "failures": []})
        (warm / "debug-started").touch()
        self.assertNotIn("Debug", mac.collect(warm, cached, "456")[0]["passes"])
        path = mac.source("ManualNoticeUITests")
        changed, partial = self.make_plan(previous, files={**self.files, path: self.files[path] + b"\n// edit"})
        self.assertEqual(len(partial["reused"]), len(plan["keys"]) - 3)
        for family in mac.RECORDINGS:
            self.assertEqual((changed / "rest" / ("arguments-" + family)).read_text(),
                             "-only-testing:TailtermUITests/ManualNoticeUITests\n")
        forced, all_tests = self.make_plan(previous, True)
        self.assertFalse(all_tests["reused"])
        cancelled, _ = mac.collect(forced, all_tests, "456")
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

    def test_interleaved_haptics_diagnostics(self):
        # Reduced from iPad 2 logs that lost valid test results.
        # PIDs and diagnostic details are elided. Keep the interrupted line boundaries.
        log = """Test Suite 'SessionTests' started at 2026-12-31 10:23:20.000.
2026-12-31 12:41:36.207633+0000 Tailterm[1:2]        CHHaTest Case '-[TailtermTests.SessionTests testEachQuestionIsShown]' passed (3.886 seconds).
2026-12-31 10:23:31.819743+0000 Tailterm[1:2]        CHHapticPattern.mm:487   +[CHHapticPattern patternForKey:error:]: Error Domain=NSCocoaErrorDomain Code=2Test Case '-[TailtermTests.SessionTests testEachReturnHasItsOwnCheck]' passed (0.258 seconds).
2026-12-31 09Test Case '-[TailtermTests.SessionTests testNothingOfAnotherWindowGoesIn]' passed (0.758 seconds).
Test Suite 'SessionTests' passed at 2026-12-31 10:23:59.000.
Test Suite 'SessionWindowsTests' started at 2026-12-31 10:23:56.225.
Test Case '-[TailtermTests.SessionWindowsTests testLeavingAWaitingWindowLeavesTheSessionToTheOther]' sta2026-12-31 10:23:56.567295+0000 Tailterm[1:2]        CHHapticPattern.mm:487   +[CHHapticPattern patternForKey:error:]: Error Domain=NSCocoaErrorDomain Code=260
rted.
Test Case '-[TailtermTests.SessionWindowsTests testLeavingAWaitingWindowLeavesTheSessionToTheOther]' passed (0.050 seconds).
Test Suite 'SessionWindowsTests' passed at 2026-12-31 10:23:56.853.
◇ Suite FilesCompositionTests started.
20✔ Test anUnreadableListDoesNotRemoveTheMachine() passed after 0.228 seconds.
✔ Suite FilesCompositionTests passed after 0.3 seconds.
"""
        expected = {"SessionTests": ["testEachQuestionIsShown", "testEachReturnHasItsOwnCheck", "testNothingOfAnotherWindowGoesIn"],
                    "FilesCompositionTests": ["anUnreadableListDoesNotRemoveTheMachine"],
                    "SessionWindowsTests": ["testLeavingAWaitingWindowLeavesTheSessionToTheOther"]}
        self.assertEqual(mac.outcomes(log, expected, "iPad"), (set(expected), set()))

        renamed = log.replace("testNothingOfAnotherWindowGoesIn", "differentTest")
        incomplete = log.replace("Test Suite 'SessionTests' passed at", "Unrecognized terminator at")
        other_output = log.replace("2026-12-31 09Test Case", "other output Test Case")
        for bad in [renamed, incomplete, other_output]:
            self.assertEqual(mac.outcomes(bad, expected, "iPad"), (set(expected) - {"SessionTests"}, set()))

        xctest_failure = log.replace("passed (0.258", "failed (0.258")
        self.assertEqual(mac.failed_classes(xctest_failure), {"SessionTests"})
        self.assertEqual(mac.outcomes(xctest_failure + log, expected, "iPad"), (set(), set()))
        swift_failure = log.replace("✔ Suite FilesCompositionTests passed", "✘ Suite FilesCompositionTests failed")
        swift_failure = swift_failure.replace("✘ Suite", "20✘ Suite")
        self.assertEqual(mac.failed_classes(swift_failure), {"FilesCompositionTests"})
        self.assertEqual(mac.outcomes(swift_failure, expected, "iPad"), (set(expected) - {"FilesCompositionTests"}, set()))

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
