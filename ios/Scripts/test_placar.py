"""Testes do placar automático das funções portadas para iPhone e iPad."""

import io
import json
import os
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch
import yaml

import placar


ROOT = Path(__file__).resolve().parents[2]


def make_project(
    *,
    with_proof_scheme: bool = True,
    proof_config_type: str | None = "release",
    scheme_test_config: str | None = "Prova",
    scheme_run_config: str | None = "Prova",
    app_proof_settings: dict | None = None,
    app_release_settings: dict | None = None,
    app_base_settings: dict | None = None,
    root_proof_settings: dict | None = None,
    ui_sources: list | None = None,
) -> dict:
    configs: dict[str, str] = {"Debug": "debug", "Release": "release"}
    if proof_config_type is not None:
        configs["Prova"] = proof_config_type

    app_configs: dict[str, dict] = {
        "Debug": {
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphonesimulator*]": "$(inherited) TAILTERMTEST",
        }
    }
    if app_release_settings is not None:
        app_configs["Release"] = app_release_settings
    if app_proof_settings is not None:
        app_configs["Prova"] = app_proof_settings

    project: dict = {
        "name": "Tailterm",
        "configs": configs,
        "settings": {
            "base": {"SWIFT_VERSION": "6.0"},
        },
        "targets": {
            "Tailterm": {
                "type": "application",
                "settings": {
                    "base": app_base_settings or {"PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm"},
                    "configs": app_configs,
                },
            },
            "TailtermUITests": {
                "type": "bundle.ui-testing",
                "sources": ui_sources if ui_sources is not None else ["UITests"],
            },
        },
    }
    if root_proof_settings is not None:
        project["settings"]["configs"] = {"Prova": root_proof_settings}

    if with_proof_scheme:
        scheme: dict = {"build": {"targets": {"Tailterm": "all", "TailtermUITests": ["test"]}}}
        if scheme_test_config is not None:
            scheme["test"] = {"config": scheme_test_config, "targets": ["TailtermUITests"]}
        if scheme_run_config is not None:
            scheme["run"] = {"config": scheme_run_config}
        project["schemes"] = {"TailtermProva": scheme}
    return project


def make_xcresult(
    family: str,
    ui_suites: dict[str, list[dict]] | None = None,
    unit_suites: dict[str, list[dict]] | None = None,
) -> dict:
    plan_children = []
    if ui_suites is not None:
        suite_nodes = []
        for suite_name, cases in ui_suites.items():
            case_nodes = []
            for case in cases:
                node = {
                    "name": case["name"],
                    "nodeIdentifier": f"{suite_name}/{case['name']}",
                    "nodeType": "Test Case",
                    "result": case["result"],
                }
                if "children" in case:
                    node["children"] = case["children"]
                case_nodes.append(node)
            suite_nodes.append({
                "name": suite_name,
                "nodeType": "Test Suite",
                "result": "Passed",
                "children": case_nodes,
            })
        plan_children.append({
            "name": "TailtermUITests",
            "nodeType": "UI test bundle",
            "result": "Passed",
            "children": suite_nodes,
        })
    if unit_suites is not None:
        suite_nodes = []
        for suite_name, cases in unit_suites.items():
            case_nodes = [
                {
                    "name": case["name"],
                    "nodeIdentifier": f"{suite_name}/{case['name']}",
                    "nodeType": "Test Case",
                    "result": case["result"],
                }
                for case in cases
            ]
            suite_nodes.append({
                "name": suite_name,
                "nodeType": "Test Suite",
                "result": "Passed",
                "children": case_nodes,
            })
        plan_children.append({
            "name": "TailtermTests",
            "nodeType": "Unit test bundle",
            "result": "Passed",
            "children": suite_nodes,
        })
    return {
        "devices": [
            {
                "deviceId": f"sim-{family.lower()}",
                "deviceName": f"Tailterm-sim-{family}",
                "modelName": "iPhone 16 Pro" if family == "iPhone" else "iPad Pro 13-inch",
                "platform": "iOS Simulator",
            }
        ],
        "testNodes": [
            {
                "name": "TailtermProva",
                "nodeType": "Test Plan",
                "result": "Passed",
                "children": plan_children,
            }
        ],
    }


class PlacarRepositoryTests(unittest.TestCase):
    def test_catalog_has_175_functions_with_only_id_and_nome(self):
        paridade_path = ROOT / "ios/paridade.json"
        raw = json.loads(paridade_path.read_text(encoding="utf-8"))
        self.assertEqual(len(raw), 175)
        for item in raw:
            self.assertEqual(set(item.keys()), {"id", "nome"})
        catalog = placar.load_paridade(paridade_path)
        self.assertEqual(list(catalog.keys()), [f"P-{i:03d}" for i in range(1, 176)])
        self.assertEqual(catalog["P-001"], "Janela única, sem links externos")
        self.assertEqual(catalog["P-175"], "Respostas do emulador")

    def test_provas_aparelho_starts_empty(self):
        catalog = placar.load_paridade(ROOT / "ios/paridade.json")
        provas = placar.load_provas(ROOT / "ios/provas-aparelho.json", catalog)
        self.assertEqual(provas, [])

    def test_current_repository_plan_reports_zero_and_skips_mac(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            json_out = root / "placar.json"
            summary_out = root / "summary.md"
            gh_out = root / "github_output.txt"
            tests_out = root / "only-testing.txt"
            with patch("sys.stdout", new=io.StringIO()):
                rc = placar.main([
                    "plan",
                    "--paridade", str(ROOT / "ios/paridade.json"),
                    "--project", str(ROOT / "ios/project.yml"),
                    "--provas", str(ROOT / "ios/provas-aparelho.json"),
                    "--json-out", str(json_out),
                    "--summary-out", str(summary_out),
                    "--tests-out", str(tests_out),
                    "--github-output", str(gh_out),
                ])
            self.assertEqual(rc, 0)
            outputs = dict(
                line.split("=", 1) for line in gh_out.read_text(encoding="utf-8").splitlines()
            )
            self.assertEqual(outputs["run_mac"], "false")
            self.assertEqual(outputs["marked_count"], "0")
            self.assertEqual(outputs["scheme"], "TailtermProva")
            self.assertEqual(outputs["configuration"], "Prova")

            report = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(report["total_funcoes"], 175)
            self.assertEqual(report["simulador"], {"total": 0, "ids": []})
            self.assertEqual(report["aparelho_fisico"], {"total": 0, "ids": []})
            self.assertEqual(report["portadas"], {"total": 0, "ids": []})
            self.assertFalse(report["simulador_elegivel"])

            summary = summary_out.read_text(encoding="utf-8")
            self.assertIn("TailtermProva", summary)
            self.assertIn("0 / 175", summary)

    def test_workflow_triggers_permissions_and_pinned_shas(self):
        workflow = yaml.safe_load((ROOT / ".github/workflows/ios-placar.yml").read_text(encoding="utf-8"))
        triggers = workflow[True] if True in workflow else workflow["on"]
        self.assertIn("push", triggers)
        self.assertEqual(triggers["push"]["branches"], ["main"])
        self.assertIn("ios/**", triggers["push"]["paths"])
        self.assertIn("workflow_dispatch", triggers)
        self.assertNotIn("pull_request", triggers)
        self.assertNotIn("merge_group", triggers)

        self.assertEqual(workflow["permissions"], {"contents": "read"})
        for job_name, job in workflow["jobs"].items():
            self.assertNotIn("permissions", job, job_name)
            for step in job["steps"]:
                uses = step.get("uses")
                if uses:
                    self.assertRegex(
                        uses,
                        r"^[^@]+@[0-9a-f]{40}$",
                        f"Ação sem SHA fixo em {job_name}: {uses}",
                    )

        sim_job = workflow["jobs"]["simulator"]
        self.assertEqual(sim_job["runs-on"], "macos-26")
        self.assertEqual(sim_job["strategy"]["matrix"]["family"], ["iPhone", "iPad"])
        self.assertEqual(sim_job["if"], "needs.plan.outputs.run_mac == 'true'")
        self.assertIn("report", workflow["jobs"])
        self.assertEqual(workflow["jobs"]["report"]["needs"], ["plan", "simulator"])


class PlacarRulesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.catalog = placar.load_paridade(ROOT / "ios/paridade.json")

    def write_json(self, folder: Path, name: str, data: object) -> Path:
        path = folder / name
        path.write_text(json.dumps(data), encoding="utf-8")
        return path

    def score_from_dicts(
        self,
        iphone_data: dict | None,
        ipad_data: dict | None,
        *,
        project: dict | None = None,
        configuration: str | None = "Prova",
        provas: list | None = None,
        source_marked: dict[str, tuple[str, ...]] | None = None,
    ) -> dict:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            iphone_res = (
                placar.parse_xcresult_tests(
                    self.write_json(root, "iphone.json", iphone_data),
                    self.catalog,
                    expected_family="iPhone",
                )
                if iphone_data is not None
                else None
            )
            ipad_res = (
                placar.parse_xcresult_tests(
                    self.write_json(root, "ipad.json", ipad_data),
                    self.catalog,
                    expected_family="iPad",
                )
                if ipad_data is not None
                else None
            )
            validated_provas = (
                placar.load_provas(self.write_json(root, "provas.json", provas), self.catalog)
                if provas is not None
                else []
            )
            return placar.compute_score(
                catalog=self.catalog,
                project=project if project is not None else make_project(),
                configuration=configuration,
                iphone_results=iphone_res,
                ipad_results=ipad_res,
                provas=validated_provas,
                source_marked=source_marked,
            )

    def test_simulator_requires_both_iphone_and_ipad(self):
        cases = [{"name": "testOpcoes_P033()", "result": "Passed"}]
        both = self.score_from_dicts(
            make_xcresult("iPhone", {"MachineUITests": cases}),
            make_xcresult("iPad", {"MachineUITests": cases}),
        )
        self.assertEqual(both["simulador"], {"total": 1, "ids": ["P-033"]})

        only_iphone = self.score_from_dicts(
            make_xcresult("iPhone", {"MachineUITests": cases}),
            make_xcresult("iPad", {"MachineUITests": []}),
        )
        self.assertEqual(only_iphone["simulador"], {"total": 0, "ids": []})

        only_ipad = self.score_from_dicts(
            make_xcresult("iPhone", {"MachineUITests": []}),
            make_xcresult("iPad", {"MachineUITests": cases}),
        )
        self.assertEqual(only_ipad["simulador"], {"total": 0, "ids": []})

        missing_ipad_file = self.score_from_dicts(
            make_xcresult("iPhone", {"MachineUITests": cases}),
            None,
        )
        self.assertEqual(missing_ipad_file["simulador"], {"total": 0, "ids": []})

    def test_simulator_requires_all_marked_tests_of_a_function(self):
        all_pass = [
            {"name": "testParteUm_P013()", "result": "Passed"},
            {"name": "testParteDois_P013()", "result": "Passed"},
        ]
        ok = self.score_from_dicts(
            make_xcresult("iPhone", {"ListUITests": all_pass}),
            make_xcresult("iPad", {"ListUITests": all_pass}),
        )
        self.assertEqual(ok["simulador"], {"total": 1, "ids": ["P-013"]})

        for status in ("Failed", "Skipped", "Expected Failure", "Unknown"):
            with self.subTest(second_status=status):
                partial = [
                    {"name": "testParteUm_P013()", "result": "Passed"},
                    {"name": "testParteDois_P013()", "result": status},
                ]
                res = self.score_from_dicts(
                    make_xcresult("iPhone", {"ListUITests": all_pass}),
                    make_xcresult("iPad", {"ListUITests": partial}),
                )
                self.assertEqual(res["simulador"], {"total": 0, "ids": []})

        one_missing_on_ipad = self.score_from_dicts(
            make_xcresult("iPhone", {"ListUITests": all_pass}),
            make_xcresult("iPad", {"ListUITests": [all_pass[0]]}),
        )
        self.assertEqual(one_missing_on_ipad["simulador"], {"total": 0, "ids": []})

        missing_from_both_but_declared_in_source = self.score_from_dicts(
            make_xcresult("iPhone", {"ListUITests": [all_pass[0]]}),
            make_xcresult("iPad", {"ListUITests": [all_pass[0]]}),
            source_marked={
                "ListUITests/testParteUm_P013": ("P-013",),
                "ListUITests/testParteDois_P013": ("P-013",),
            },
        )
        self.assertEqual(missing_from_both_but_declared_in_source["simulador"], {"total": 0, "ids": []})

    def test_multiple_numbers_in_one_method(self):
        passing = [{"name": "testOpcoes_P033_P034()", "result": "Passed"}]
        res = self.score_from_dicts(
            make_xcresult("iPhone", {"OptionsUITests": passing}),
            make_xcresult("iPad", {"OptionsUITests": passing}),
        )
        self.assertEqual(res["simulador"], {"total": 2, "ids": ["P-033", "P-034"]})

        failing = [{"name": "testOpcoes_P033_P034()", "result": "Failed"}]
        res_fail = self.score_from_dicts(
            make_xcresult("iPhone", {"OptionsUITests": passing}),
            make_xcresult("iPad", {"OptionsUITests": failing}),
        )
        self.assertEqual(res_fail["simulador"], {"total": 0, "ids": []})

    def test_retry_failure_and_unit_tests_do_not_count(self):
        retry_case = [
            {
                "name": "testFlaky_P001()",
                "result": "Passed",
                "children": [
                    {"name": "Run 1", "nodeType": "Repetition", "result": "Failed"},
                    {"name": "Run 2", "nodeType": "Repetition", "result": "Passed"},
                ],
            }
        ]
        res_retry = self.score_from_dicts(
            make_xcresult("iPhone", {"AppUITests": retry_case}),
            make_xcresult("iPad", {"AppUITests": [{"name": "testFlaky_P001()", "result": "Passed"}]}),
        )
        self.assertEqual(res_retry["simulador"], {"total": 0, "ids": []})

        unit_only = self.score_from_dicts(
            make_xcresult("iPhone", ui_suites={}, unit_suites={"UnitTests": [{"name": "testAlgo_P013()", "result": "Passed"}]}),
            make_xcresult("iPad", ui_suites={}, unit_suites={"UnitTests": [{"name": "testAlgo_P013()", "result": "Passed"}]}),
        )
        self.assertEqual(unit_only["simulador"], {"total": 0, "ids": []})

    def test_only_prova_configuration_matching_release_counts(self):
        passing = [{"name": "testJanela_P001()", "result": "Passed"}]
        iphone = make_xcresult("iPhone", {"AppUITests": passing})
        ipad = make_xcresult("iPad", {"AppUITests": passing})

        valid = self.score_from_dicts(iphone, ipad, configuration="Prova", project=make_project())
        self.assertEqual(valid["simulador"], {"total": 1, "ids": ["P-001"]})
        self.assertTrue(valid["simulador_elegivel"])

        for config in ("Debug", "Release", "Staging"):
            with self.subTest(configuration=config):
                res = self.score_from_dicts(iphone, ipad, configuration=config, project=make_project())
                self.assertEqual(res["simulador"], {"total": 0, "ids": []})
                self.assertFalse(res["simulador_elegivel"])

        bad_projects = [
            ("sem esquema TailtermProva", make_project(with_proof_scheme=False)),
            ("esquema usa Debug", make_project(scheme_test_config="Debug")),
            ("run usa Debug", make_project(scheme_run_config="Debug")),
            ("sem config Prova", make_project(proof_config_type=None)),
            ("Prova do tipo debug", make_project(proof_config_type="debug")),
            (
                "Prova ativa TAILTERMTEST",
                make_project(
                    app_proof_settings={
                        "SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphonesimulator*]": "$(inherited) TAILTERMTEST"
                    }
                ),
            ),
            (
                "Prova difere de Release no alvo",
                make_project(app_proof_settings={"SWIFT_OPTIMIZATION_LEVEL": "-Onone"}),
            ),
            (
                "Prova difere de Release no projeto",
                make_project(root_proof_settings={"ENABLE_TESTABILITY": "YES"}),
            ),
            (
                "base ativa DEBUG",
                make_project(app_base_settings={"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG"}),
            ),
        ]
        for label, bad_project in bad_projects:
            with self.subTest(case=label):
                res = self.score_from_dicts(iphone, ipad, configuration="Prova", project=bad_project)
                self.assertEqual(res["simulador"], {"total": 0, "ids": []})
                self.assertFalse(res["simulador_elegivel"])

        with self.assertRaises(placar.PlacarError):
            self.score_from_dicts(iphone, ipad, configuration="", project=make_project())

    def test_physical_device_column_and_validation(self):
        passing = [{"name": "testJanela_P001()", "result": "Passed"}]
        iphone = make_xcresult("iPhone", {"AppUITests": passing})
        ipad = make_xcresult("iPad", {"AppUITests": passing})

        provas = [
            {
                "id": "P-001",
                "data": "2026-04-10",
                "commit": "a1b2c3d",
                "aparelho": "iPhone 16",
                "quem_viu": "alex",
            },
            {
                "id": "P-001",
                "data": "2026-04-10",
                "commit": "a1b2c3d",
                "aparelho": "iPad Air",
                "quem_viu": "alex",
            },
            {
                "id": "P-010",
                "data": "2026-04-11",
                "commit": "1234567890abcdef",
                "aparelho": "iPhone 16",
                "quem_viu": "alex",
            },
        ]
        res = self.score_from_dicts(iphone, ipad, provas=provas)
        self.assertEqual(res["simulador"], {"total": 1, "ids": ["P-001"]})
        self.assertEqual(res["aparelho_fisico"], {"total": 2, "ids": ["P-001", "P-010"]})
        self.assertEqual(res["portadas"], {"total": 1, "ids": ["P-001"]})

        base = {
            "id": "P-001",
            "data": "2026-04-10",
            "commit": "a1b2c3d",
            "aparelho": "iPhone 16",
            "quem_viu": "alex",
        }
        invalid_entries = [
            ("id inexistente", [{**base, "id": "P-999"}]),
            ("id sem hífen", [{**base, "id": "P001"}]),
            ("data fora do formato", [{**base, "data": "10/04/2026"}]),
            ("data inexistente", [{**base, "data": "2026-02-30"}]),
            ("commit curto", [{**base, "commit": "abc"}]),
            ("commit não hex", [{**base, "commit": "zzzzzzz"}]),
            ("aparelho vazio", [{**base, "aparelho": "   "}]),
            ("quem_viu vazio", [{**base, "quem_viu": ""}]),
            ("campo faltando", [{k: v for k, v in base.items() if k != "quem_viu"}]),
            ("campo extra", [{**base, "extra": "nao"}]),
            ("raiz objeto", {"provas": []}),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            for label, payload in invalid_entries:
                with self.subTest(case=label), self.assertRaises(placar.PlacarError):
                    path = self.write_json(Path(tmp), "provas.json", payload)
                    placar.load_provas(path, self.catalog)

    def test_invalid_tags_unknown_ids_and_unreadable_results_always_fail(self):
        # Unmarked names never raise.
        for unmarked in (
            "testNavigationAndAppearance",
            "testHTTP2Fallback",
            "testSFTP2Login",
            "testUTF8Strict",
            "testPort22",
        ):
            self.assertEqual(placar.parse_tags(unmarked, self.catalog), ())

        bad_names = [
            "testAlgo_P000",
            "testAlgo_P176",
            "testAlgo_P999",
            "testAlgo_P013_P013",
            "testAlgo_P13",
            "testAlgo_P0013",
            "testAlgo_p013",
            "testAlgo_P013P014",
            "testAlgo_P013_014",
            "testAlgo_P013_extra",
            "testAlgo__P013",
            "testAlgo_P013_",
            "test_P013",
            "testAlgoP013",
            "testAlgo_P-013",
            "testAlgo_013",
        ]
        for name in bad_names:
            with self.subTest(method=name), self.assertRaises(placar.PlacarError):
                placar.parse_tags(name, self.catalog)

        # Even in Debug, an unknown ID in results must raise an error, never silent 0.
        with self.assertRaises(placar.PlacarError):
            self.score_from_dicts(
                make_xcresult("iPhone", {"AppUITests": [{"name": "testRuim_P999()", "result": "Passed"}]}),
                make_xcresult("iPad", {"AppUITests": []}),
                configuration="Debug",
            )

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Missing file
            with self.assertRaises(placar.PlacarError):
                placar.parse_xcresult_tests(root / "nao-existe.json", self.catalog, "iPhone")

            # Corrupt JSON
            bad_json = root / "bad.json"
            bad_json.write_text("{corrupt", encoding="utf-8")
            with self.assertRaises(placar.PlacarError):
                placar.parse_xcresult_tests(bad_json, self.catalog, "iPhone")

            # Missing testNodes / invalid status / swapped device
            malformed_payloads = [
                ("sem testNodes", {"devices": []}),
                ("testNodes não lista", {"testNodes": {}}),
                ("nó sem nodeType", {"testNodes": [{"name": "x"}]}),
                (
                    "status desconhecido",
                    make_xcresult("iPhone", {"AppUITests": [{"name": "testA_P001()", "result": "OK"}]}),
                ),
                (
                    "aparelho trocado",
                    make_xcresult("iPad", {"AppUITests": [{"name": "testA_P001()", "result": "Passed"}]}),
                ),
            ]
            for label, payload in malformed_payloads:
                with self.subTest(case=label), self.assertRaises(placar.PlacarError):
                    path = self.write_json(root, "payload.json", payload)
                    placar.parse_xcresult_tests(path, self.catalog, expected_family="iPhone")

    def test_swift_scanner_and_plan_decisions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "UITests").mkdir()
            (root / "UITests/SampleUITests.swift").write_text(
                """
import XCTest

// func testComentado_P999() {}
/* func testBloco_P13() {} */
final class SampleUITests: XCTestCase {
    override class func setUp() {}

    func testSemMarca() {
        let ignored = "func testString_P999() {}"
        _ = ignored
    }

    @MainActor
    func testJanela_P001_P002() throws {}
}

extension SampleUITests {
    func testExtra_P033() {}
}
""",
                encoding="utf-8",
            )
            project_path = root / "project.yml"
            project_path.write_text(yaml.safe_dump(make_project()), encoding="utf-8")
            gh_out = root / "gh.out"
            tests_out = root / "only.txt"

            with patch("sys.stdout", new=io.StringIO()):
                rc = placar.main([
                    "plan",
                    "--paridade", str(ROOT / "ios/paridade.json"),
                    "--project", str(project_path),
                    "--tests-out", str(tests_out),
                    "--github-output", str(gh_out),
                ])
            self.assertEqual(rc, 0)
            outputs = dict(line.split("=", 1) for line in gh_out.read_text(encoding="utf-8").splitlines())
            self.assertEqual(outputs["run_mac"], "true")
            self.assertEqual(outputs["marked_count"], "2")
            self.assertEqual(
                tests_out.read_text(encoding="utf-8").splitlines(),
                [
                    "TailtermUITests/SampleUITests/testExtra_P033",
                    "TailtermUITests/SampleUITests/testJanela_P001_P002",
                ],
            )

            # Without TailtermProva scheme, plan must publish 0 and skip Mac even with marked tests.
            project_path.write_text(yaml.safe_dump(make_project(with_proof_scheme=False)), encoding="utf-8")
            gh_out_no_scheme = root / "gh_no_scheme.out"
            json_out = root / "placar.json"
            summary_out = root / "summary.md"
            with patch("sys.stdout", new=io.StringIO()):
                rc = placar.main([
                    "plan",
                    "--paridade", str(ROOT / "ios/paridade.json"),
                    "--project", str(project_path),
                    "--json-out", str(json_out),
                    "--summary-out", str(summary_out),
                    "--github-output", str(gh_out_no_scheme),
                ])
            self.assertEqual(rc, 0)
            outputs = dict(
                line.split("=", 1) for line in gh_out_no_scheme.read_text(encoding="utf-8").splitlines()
            )
            self.assertEqual(outputs["run_mac"], "false")
            self.assertIn("TailtermProva", summary_out.read_text(encoding="utf-8"))
            self.assertEqual(json.loads(json_out.read_text(encoding="utf-8"))["simulador"]["total"], 0)

            # Private marked method or malformed tag in Swift source must fail with exit code 1.
            for bad_swift in (
                "final class BadUITests: XCTestCase { private func testPrivado_P001() {} }",
                "final class BadUITests: XCTestCase { func testRuim_P999() {} }",
                "final class BadUITests: XCTestCase { func testRuim_P13() {} }",
            ):
                (root / "UITests/SampleUITests.swift").write_text(bad_swift, encoding="utf-8")
                with patch("sys.stderr", new=io.StringIO()):
                    rc = placar.main([
                        "plan",
                        "--paridade", str(ROOT / "ios/paridade.json"),
                        "--project", str(project_path),
                    ])
                self.assertEqual(rc, 1)

    def test_score_cli_writes_json_and_github_step_summary(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            project_path = root / "project.yml"
            project_path.write_text(yaml.safe_dump(make_project()), encoding="utf-8")
            iphone_path = self.write_json(
                root,
                "iPhone.json",
                make_xcresult("iPhone", {"AppUITests": [{"name": "testJanela_P001()", "result": "Passed"}]}),
            )
            ipad_path = self.write_json(
                root,
                "iPad.json",
                make_xcresult("iPad", {"AppUITests": [{"name": "testJanela_P001()", "result": "Passed"}]}),
            )
            provas_path = self.write_json(
                root,
                "provas.json",
                [
                    {
                        "id": "P-001",
                        "data": "2026-04-12",
                        "commit": "abcdef1",
                        "aparelho": "iPhone 16",
                        "quem_viu": "alex",
                    }
                ],
            )
            json_out = root / "placar.json"
            summary_path = root / "step-summary.md"

            with patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary_path)}), patch(
                "sys.stdout", new=io.StringIO()
            ):
                rc = placar.main([
                    "score",
                    "--paridade", str(ROOT / "ios/paridade.json"),
                    "--project", str(project_path),
                    "--configuration", "Prova",
                    "--iphone", str(iphone_path),
                    "--ipad", str(ipad_path),
                    "--provas", str(provas_path),
                    "--json-out", str(json_out),
                ])
            self.assertEqual(rc, 0)
            report = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(report["simulador"], {"total": 1, "ids": ["P-001"]})
            self.assertEqual(report["aparelho_fisico"], {"total": 1, "ids": ["P-001"]})
            self.assertEqual(report["portadas"], {"total": 1, "ids": ["P-001"]})
            self.assertEqual(report["testes_marcados"], ["TailtermUITests/AppUITests/testJanela_P001"])

            summary = summary_path.read_text(encoding="utf-8")
            self.assertIn("1 / 175", summary)
            self.assertIn("P-001", summary)
            self.assertIn("Janela única, sem links externos", summary)


if __name__ == "__main__":
    unittest.main()
