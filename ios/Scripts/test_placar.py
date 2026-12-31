"""Testes do placar automático das funções portadas para iPhone e iPad."""

import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import yaml

import placar


ROOT = Path(__file__).resolve().parents[2]
REAL_PROJECT_PATH = ROOT / "ios/project.yml"
DEFAULT_COMMIT = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
OTHER_COMMIT = "1234567890abcdef1234567890abcdef12345678"


def make_project(
    *,
    with_proof_scheme: bool = True,
    proof_config_type: str | None = "release",
    scheme_test_config: str | None = "Prova",
    scheme_run_config: str | None = "Prova",
    scheme_test_targets: list | None = None,
    app_proof_settings: dict | None = None,
    app_release_settings: dict | None = None,
    app_base_settings: dict | None = None,
    root_proof_settings: dict | None = None,
    ui_sources: list | None = None,
    prova_ui_sources: list | None = None,
    unit_sources: list | None = None,
) -> dict:
    configs: dict[str, str] = {"Debug": "debug", "Release": "release"}
    if proof_config_type is not None:
        configs["Prova"] = proof_config_type

    app_configs: dict[str, dict] = {
        "Debug": {
            "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm.teste",
            "TAILTERM_DISPLAY_NAME": "Tailterm teste",
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphonesimulator*]": "$(inherited) TAILTERMTEST",
        }
    }
    if app_release_settings is not None:
        app_configs["Release"] = app_release_settings
    if app_proof_settings is None:
        app_configs["Prova"] = {
            "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm.prova",
            "TAILTERM_DISPLAY_NAME": "Tailterm Prova",
            "SUPPORTED_PLATFORMS": "iphonesimulator",
        }
    else:
        app_configs["Prova"] = app_proof_settings

    targets: dict[str, dict] = {
        "Tailterm": {
            "type": "application",
            "settings": {
                "base": app_base_settings
                if app_base_settings is not None
                else {
                    "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm",
                    "TAILTERM_DISPLAY_NAME": "Tailterm",
                },
                "configs": app_configs,
            },
        },
        "TailtermTests": {
            "type": "bundle.unit-test",
            "sources": unit_sources if unit_sources is not None else ["AppTests"],
        },
        "TailtermUITests": {
            "type": "bundle.ui-testing",
            "sources": ui_sources if ui_sources is not None else ["UITests"],
        },
        "TailtermProvaUITests": {
            "type": "bundle.ui-testing",
            "sources": prova_ui_sources if prova_ui_sources is not None else ["ProvaUITests"],
        },
    }

    project: dict = {
        "name": "Tailterm",
        "configs": configs,
        "settings": {"base": {"SWIFT_VERSION": "6.0"}},
        "targets": targets,
    }
    if root_proof_settings is not None:
        project["settings"]["configs"] = {"Prova": root_proof_settings}

    if with_proof_scheme:
        test_targets = (
            scheme_test_targets
            if scheme_test_targets is not None
            else ["TailtermUITests", "TailtermProvaUITests"]
        )
        scheme: dict = {
            "build": {
                "targets": {
                    "Tailterm": ["run", "test"],
                    **{
                        (t["name"] if isinstance(t, dict) else t): ["test"]
                        for t in test_targets
                    },
                }
            },
        }
        if scheme_test_config is not None:
            scheme["test"] = {"config": scheme_test_config, "targets": test_targets}
        if scheme_run_config is not None:
            scheme["run"] = {"config": scheme_run_config}
        project["schemes"] = {"TailtermProva": scheme}
    return project


def make_xcresult(
    family: str,
    ui_bundles: dict[str, dict[str, list[dict]]] | None = None,
    unit_suites: dict[str, list[dict]] | None = None,
    *,
    devices: object = ...,
) -> dict:
    plan_children = []
    if ui_bundles is not None:
        for bundle_name, suites in ui_bundles.items():
            suite_nodes = []
            for suite_name, cases in suites.items():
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
                "name": bundle_name,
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

    payload: dict = {
        "testNodes": [
            {
                "name": "TailtermProva",
                "nodeType": "Test Plan",
                "result": "Passed",
                "children": plan_children,
            }
        ],
    }
    if devices is ...:
        payload["devices"] = [
            {
                "deviceId": f"sim-{family.lower()}",
                "deviceName": f"Tailterm-sim-{family}",
                "modelName": "iPhone 16 Pro" if family == "iPhone" else "iPad Pro 13-inch",
                "platform": "iOS Simulator",
            }
        ]
    elif devices is not None:
        payload["devices"] = devices
    return payload


def init_git_repo(folder: Path) -> str:
    def git(*args: str) -> str:
        return subprocess.check_output(
            [
                "git",
                "-C",
                str(folder),
                "-c",
                "user.name=CI",
                "-c",
                "user.email=owner@example.com",
                *args,
            ],
            text=True,
        ).strip()

    git("init", "-q")
    (folder / "README.md").write_text("fixture\n", encoding="utf-8")
    git("add", "README.md")
    git("commit", "-qm", "initial")
    return git("rev-parse", "HEAD")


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

    def test_real_project_yml_from_prova_release_qualifies(self):
        """Usa o ios/project.yml real (com Prova mudando identificador, nome e plataforma)."""
        project = placar.load_project(REAL_PROJECT_PATH)
        ok, reason = placar.check_proof_project(project)
        self.assertTrue(ok, reason)
        self.assertIsNone(reason)
        targets = placar.proof_scheme_test_targets(project)
        self.assertIn("TailtermProvaUITests", targets)

    def test_real_provas_file_is_valid_without_assuming_empty(self):
        """Não depende do estado do repositório: aceita 0 ou mais provas válidas."""
        catalog = placar.load_paridade(ROOT / "ios/paridade.json")
        provas = placar.load_provas(ROOT / "ios/provas-aparelho.json", catalog, repo_root=ROOT)
        self.assertIsInstance(provas, list)

    def test_model_catalog_matches_reviewed_list(self):
        models = json.loads(placar.MODEL_CATALOG.read_text(encoding="utf-8"))["modelos"]
        self.assertEqual(models, sorted(set(models)))
        # SHA-256 da lista revisada, com um código por linha e LF final.
        model_bytes = ("\n".join(models) + "\n").encode("utf-8")
        self.assertEqual(
            hashlib.sha256(model_bytes).hexdigest(),
            "b8a82700c631000c036629b667c3e9126345e423a26f99d3cbb11e9ab6b2baa9",
        )

    def test_workflow_triggers_permissions_transport_and_pinned_shas(self):
        raw_text = (ROOT / ".github/workflows/ios-placar.yml").read_text(encoding="utf-8")
        workflow = yaml.safe_load(raw_text)
        triggers = workflow[True] if True in workflow else workflow["on"]
        self.assertIn("push", triggers)
        self.assertEqual(triggers["push"]["branches"], ["main"])
        self.assertIn("ios/**", triggers["push"]["paths"])
        self.assertIn("pull_request", triggers)
        self.assertIn("ios/Scripts/placar.py", triggers["pull_request"]["paths"])
        self.assertIn("ios/Scripts/test_placar.py", triggers["pull_request"]["paths"])
        self.assertIn("ios/modelos-aparelho.json", triggers["pull_request"]["paths"])
        self.assertIn("workflow_dispatch", triggers)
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
        self.assertIn("github.event_name != 'pull_request'", sim_job["if"])
        self.assertIn("needs.plan.outputs.run_mac == 'true'", sim_job["if"])
        sim_run = "\n".join(step.get("run", "") for step in sim_job["steps"])
        self.assertIn('transport.sh" "$work" simulator', sim_run)
        self.assertNotIn("go.dev/dl/go", sim_run)
        self.assertNotIn("gomobile bind", sim_run)

        report_job = workflow["jobs"]["report"]
        self.assertEqual(report_job["needs"], ["plan", "simulator"])
        self.assertIn("github.event_name != 'pull_request'", report_job["if"])

    def test_workflow_pr_triggers_on_uitests_and_apptests_linux_only(self):
        raw_text = (ROOT / ".github/workflows/ios-placar.yml").read_text(encoding="utf-8")
        workflow = yaml.safe_load(raw_text)
        triggers = workflow[True] if True in workflow else workflow["on"]
        pr_paths = triggers["pull_request"]["paths"]
        self.assertIn("ios/UITests/**", pr_paths)
        self.assertIn("ios/AppTests/**", pr_paths)

        jobs = workflow["jobs"]
        self.assertEqual(jobs["plan"]["runs-on"], "ubuntu-latest")
        self.assertNotIn("if", jobs["plan"])
        for name, job in jobs.items():
            if name == "plan":
                continue
            self.assertIn("github.event_name != 'pull_request'", job.get("if", ""), name)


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
        alternativas: list | None = None,
        source_marked: dict[str, tuple[str, ...]] | None = None,
        repo_root: Path | None = None,
        today: datetime.date | None = None,
        commit: str | None = DEFAULT_COMMIT,
        execucao: str | None = "42",
    ) -> dict:
        proj = project if project is not None else make_project()
        allowed = set(placar.proof_scheme_test_targets(proj)) if placar.has_proof_scheme(proj) else None
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            iphone_res = (
                placar.parse_xcresult_tests(
                    self.write_json(root, "iphone.json", iphone_data),
                    self.catalog,
                    expected_family="iPhone",
                    allowed_targets=allowed,
                )
                if iphone_data is not None
                else None
            )
            ipad_res = (
                placar.parse_xcresult_tests(
                    self.write_json(root, "ipad.json", ipad_data),
                    self.catalog,
                    expected_family="iPad",
                    allowed_targets=allowed,
                )
                if ipad_data is not None
                else None
            )
            validated_provas = (
                placar.load_provas(
                    self.write_json(root, "provas.json", provas),
                    self.catalog,
                    repo_root=repo_root,
                    today=today,
                )
                if provas is not None
                else []
            )
            validated_alts = (
                placar.load_alternativas(
                    self.write_json(root, "alternativas.json", alternativas),
                    self.catalog,
                    today=today,
                )
                if alternativas is not None
                else []
            )
            return placar.compute_score(
                catalog=self.catalog,
                project=proj,
                configuration=configuration,
                iphone_results=iphone_res,
                ipad_results=ipad_res,
                provas=validated_provas,
                source_marked=source_marked,
                commit=commit,
                execucao=execucao,
                alternativas=validated_alts,
            )

    # P1.1: prova-settings.tsv allowlist, real project.yml, missing scheme -> 0, broken present scheme -> error
    def test_p1_prova_allowlist_and_present_bad_scheme_errors(self):
        real_project = placar.load_project(REAL_PROJECT_PATH)
        cases = {"ProvaUITests": [{"name": "testManual_P030()", "result": "Passed"}]}
        iphone = make_xcresult("iPhone", {"TailtermProvaUITests": cases})
        ipad = make_xcresult("iPad", {"TailtermProvaUITests": cases})

        # Real project.yml from ios-prova-release MUST count (not 0!).
        res = self.score_from_dicts(iphone, ipad, project=real_project, configuration="Prova")
        self.assertTrue(res["simulador_elegivel"])
        self.assertEqual(res["simulador"], {"total": 1, "ids": ["P-030"]})

        # Missing scheme -> 0 (not error).
        absent_project = make_project(with_proof_scheme=False)
        ok, reason = placar.check_proof_project(absent_project)
        self.assertFalse(ok)
        self.assertIn("TailtermProva", reason or "")
        res_absent = self.score_from_dicts(iphone, ipad, project=absent_project, configuration="Prova")
        self.assertEqual(res_absent["simulador"], {"total": 0, "ids": []})

        # Non-Prova configurations never count (0, not error).
        for config in ("Debug", "Release", "Staging"):
            with self.subTest(configuration=config):
                res_cfg = self.score_from_dicts(iphone, ipad, project=real_project, configuration=config)
                self.assertEqual(res_cfg["simulador"], {"total": 0, "ids": []})
                self.assertFalse(res_cfg["simulador_elegivel"])

        # Present TailtermProva scheme that fails ANY qualification rule MUST raise PlacarError.
        bad_projects = [
            ("test usa Debug", make_project(scheme_test_config="Debug")),
            ("run usa Debug", make_project(scheme_run_config="Debug")),
            ("sem alvos de teste", make_project(scheme_test_targets=[])),
            ("alvo unitário no esquema", make_project(scheme_test_targets=["TailtermTests"])),
            ("sem config Prova", make_project(proof_config_type=None)),
            ("Prova do tipo debug", make_project(proof_config_type="debug")),
            (
                "Prova ativa TAILTERMTEST",
                make_project(
                    app_proof_settings={
                        "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm.prova",
                        "TAILTERM_DISPLAY_NAME": "Tailterm Prova",
                        "SUPPORTED_PLATFORMS": "iphonesimulator",
                        "SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphonesimulator*]": "$(inherited) TAILTERMTEST",
                    }
                ),
            ),
            (
                "diferença fora de prova-settings.tsv",
                make_project(
                    app_proof_settings={
                        "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm.prova",
                        "TAILTERM_DISPLAY_NAME": "Tailterm Prova",
                        "SUPPORTED_PLATFORMS": "iphonesimulator",
                        "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
                    }
                ),
            ),
            (
                "identificador fora do esperado",
                make_project(
                    app_proof_settings={
                        "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm.outro",
                        "TAILTERM_DISPLAY_NAME": "Tailterm Prova",
                        "SUPPORTED_PLATFORMS": "iphonesimulator",
                    }
                ),
            ),
            (
                "plataforma fora de simulador",
                make_project(
                    app_proof_settings={
                        "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm.prova",
                        "TAILTERM_DISPLAY_NAME": "Tailterm Prova",
                        "SUPPORTED_PLATFORMS": "iphoneos",
                    }
                ),
            ),
            (
                "diferença no projeto fora da lista",
                make_project(root_proof_settings={"ENABLE_TESTABILITY": "YES"}),
            ),
            (
                "base ativa DEBUG",
                make_project(
                    app_base_settings={
                        "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm",
                        "TAILTERM_DISPLAY_NAME": "Tailterm",
                        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG",
                    }
                ),
            ),
        ]
        for label, bad_project in bad_projects:
            with self.subTest(case=label), self.assertRaises(placar.PlacarError):
                placar.check_proof_project(bad_project)

        with self.assertRaises(placar.PlacarError):
            self.score_from_dicts(iphone, ipad, configuration="", project=real_project)

    # P1.2: Read test targets from TailtermProva (TailtermUITests + TailtermProvaUITests); marked outside -> error
    def test_p1_reads_scheme_targets_and_errors_on_outside_marked_test(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "UITests").mkdir()
            (root / "ProvaUITests").mkdir()
            (root / "AppTests").mkdir()
            (root / "UITests/MainUITests.swift").write_text(
                "final class MainUITests: XCTestCase { func testJanela_P001() {} }\n",
                encoding="utf-8",
            )
            (root / "ProvaUITests/ProvaUITests.swift").write_text(
                "final class ProvaUITests: XCTestCase { func testManual_P030() {} }\n",
                encoding="utf-8",
            )
            (root / "AppTests/UnitTests.swift").write_text(
                "final class UnitTests: XCTestCase { func testUnmarkedUnit() {} }\n",
                encoding="utf-8",
            )

            # Both targets in TailtermProva: both marked tests discovered with their target prefix.
            proj_both = root / "project.yml"
            proj_both.write_text(
                yaml.safe_dump(make_project(scheme_test_targets=["TailtermUITests", "TailtermProvaUITests"])),
                encoding="utf-8",
            )
            marked = placar.scan_project_tests(proj_both, placar.load_project(proj_both), self.catalog)
            self.assertEqual(
                marked,
                {
                    "TailtermProvaUITests/ProvaUITests/testManual_P030": ("P-030",),
                    "TailtermUITests/MainUITests/testJanela_P001": ("P-001",),
                },
            )

            # If TailtermProva only contains TailtermProvaUITests, a marked test in TailtermUITests MUST error!
            proj_one = root / "project_one.yml"
            proj_one.write_text(
                yaml.safe_dump(make_project(scheme_test_targets=["TailtermProvaUITests"])),
                encoding="utf-8",
            )
            with self.assertRaises(placar.PlacarError):
                placar.scan_project_tests(proj_one, placar.load_project(proj_one), self.catalog)

            # A marked test in TailtermTests (not in TailtermProva) MUST error!
            (root / "AppTests/UnitTests.swift").write_text(
                "final class UnitTests: XCTestCase { func testUnidade_P013() {} }\n",
                encoding="utf-8",
            )
            with self.assertRaises(placar.PlacarError):
                placar.scan_project_tests(proj_both, placar.load_project(proj_both), self.catalog)

            # In xcresult JSON, a marked test in a target outside TailtermProva or in Unit test bundle MUST error!
            outside_ui = self.write_json(
                root,
                "outside_ui.json",
                make_xcresult("iPhone", {"TailtermUITests": {"MainUITests": [{"name": "testJanela_P001()", "result": "Passed"}]}}),
            )
            with self.assertRaises(placar.PlacarError):
                placar.parse_xcresult_tests(
                    outside_ui,
                    self.catalog,
                    expected_family="iPhone",
                    allowed_targets={"TailtermProvaUITests"},
                )

            unit_marked = self.write_json(
                root,
                "unit_marked.json",
                make_xcresult("iPhone", ui_bundles={}, unit_suites={"UnitTests": [{"name": "testUnidade_P013()", "result": "Passed"}]}),
            )
            with self.assertRaises(placar.PlacarError):
                placar.parse_xcresult_tests(
                    unit_marked,
                    self.catalog,
                    expected_family="iPhone",
                    allowed_targets={"TailtermProvaUITests"},
                )

    # P1.3: First marked test and first physical device proof work end-to-end with synthetic fixtures
    def test_p1_first_marked_test_and_first_device_proof_work(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            head_sha = init_git_repo(root)
            (root / "UITests").mkdir()
            (root / "ProvaUITests").mkdir()
            (root / "AppTests").mkdir()
            (root / "ProvaUITests/ProvaUITests.swift").write_text(
                "final class ProvaUITests: XCTestCase { func testPrimeiro_P030() {} }\n",
                encoding="utf-8",
            )
            project_path = root / "project.yml"
            project_path.write_text(
                yaml.safe_dump(make_project(scheme_test_targets=["TailtermProvaUITests"])),
                encoding="utf-8",
            )
            provas_path = self.write_json(
                root,
                "provas-aparelho.json",
                [
                    {
                        "id": "P-030",
                        "data": "2026-04-01",
                        "commit": head_sha,
                        "aparelho": "iPhone17,1",
                        "quem_viu": "responsável",
                    },
                    {
                        "id": "P-031",
                        "data": "2026-04-01",
                        "commit": head_sha,
                        "aparelho": "iPad16,3",
                        "quem_viu": "responsável",
                    },
                ],
            )
            gh_out = root / "gh.out"
            tests_out = root / "only.txt"
            plan_args = [
                "plan",
                "--paridade", str(ROOT / "ios/paridade.json"),
                "--project", str(project_path),
                "--provas", str(provas_path),
                "--repo-root", str(root),
                "--commit", head_sha,
                "--execucao", "101",
                "--tests-out", str(tests_out),
                "--github-output", str(gh_out),
            ]
            with patch("sys.stdout", new=io.StringIO()):
                rc_plan = placar.main(plan_args)
            self.assertEqual(rc_plan, 0)
            outputs = dict(line.split("=", 1) for line in gh_out.read_text(encoding="utf-8").splitlines())
            self.assertEqual(outputs["run_mac"], "true")
            self.assertEqual(outputs["marked_count"], "1")
            self.assertEqual(
                tests_out.read_text(encoding="utf-8").splitlines(),
                ["TailtermProvaUITests/ProvaUITests/testPrimeiro_P030"],
            )

            cases = {"ProvaUITests": [{"name": "testPrimeiro_P030()", "result": "Passed"}]}
            iphone_path = self.write_json(root, "iPhone.json", make_xcresult("iPhone", {"TailtermProvaUITests": cases}))
            ipad_path = self.write_json(root, "iPad.json", make_xcresult("iPad", {"TailtermProvaUITests": cases}))
            iphone_meta = self.write_json(
                root, "iPhone.meta.json", {"commit": head_sha, "execucao": "101", "aparelho": "iPhone"}
            )
            ipad_meta = self.write_json(
                root, "iPad.meta.json", {"commit": head_sha, "execucao": "101", "aparelho": "iPad"}
            )
            json_out = root / "placar.json"
            summary_out = root / "summary.md"

            score_args = [
                "score",
                "--paridade", str(ROOT / "ios/paridade.json"),
                "--project", str(project_path),
                "--configuration", "Prova",
                "--scan-project-tests",
                "--repo-root", str(root),
                "--commit", head_sha,
                "--execucao", "101",
                "--iphone", str(iphone_path),
                "--iphone-meta", str(iphone_meta),
                "--ipad", str(ipad_path),
                "--ipad-meta", str(ipad_meta),
                "--provas", str(provas_path),
                "--json-out", str(json_out),
                "--summary-out", str(summary_out),
            ]
            with patch("sys.stdout", new=io.StringIO()):
                rc_score = placar.main(score_args)
            self.assertEqual(rc_score, 0)
            report = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(report["simulador"], {"total": 1, "ids": ["P-030"]})
            self.assertEqual(
                report["aparelho_fisico"],
                {"total": 0, "ids": [], "parciais": {"P-030": "iPhone", "P-031": "iPad"}},
            )
            self.assertEqual(report["portadas"], {"total": 1, "ids": ["P-030"]})
            self.assertEqual(report["commit"], head_sha)
            self.assertEqual(report["execucao"], "101")

            valid_json = provas_path.read_text(encoding="utf-8")
            duplicate_key = valid_json.replace(
                '"aparelho": "iPhone17,1"', '"aparelho": "Mac16,1", "aparelho": "iPhone17,1"'
            )
            model_path = root / "modelos-aparelho.json"
            for args in (plan_args, score_args):
                for invalid, message in (
                    (valid_json.replace("iPhone17,1", "iPhone999,999"), "ProductName"),
                    (duplicate_key, "Chave JSON repetida"),
                ):
                    with self.subTest(command=args[0], message=message):
                        provas_path.write_text(invalid, encoding="utf-8")
                        with patch("sys.stderr", new=io.StringIO()) as stderr:
                            self.assertEqual(placar.main(args), 1)
                        self.assertIn(message, stderr.getvalue())

                # Mesmo um registro vazio exige o catálogo versionado.
                provas_path.write_text("[]", encoding="utf-8")
                with patch.object(placar, "MODEL_CATALOG", model_path):
                    for content in (None, b"\xff", b"{"):
                        with self.subTest(command=args[0], catalog=content):
                            model_path.unlink(missing_ok=True)
                            if content is not None:
                                model_path.write_bytes(content)
                            with patch("sys.stderr", new=io.StringIO()) as stderr:
                                self.assertEqual(placar.main(args), 1)
                            self.assertIn("Não foi possível ler o catálogo de modelos", stderr.getvalue())
                provas_path.write_text(valid_json, encoding="utf-8")

    # P2.4: Quotes inside string interpolation and Swift regex literals never hide the next test
    def test_p2_swift_interpolation_regex_and_crosscheck(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            swift_file = root / "TrickyUITests.swift"
            swift_file.write_text(
                r'''
import XCTest

// func testComentado_P999() {}
/* func testBloco_P13() {} */
final class TrickyUITests: XCTestCase {
    override class func setUp() {}

    func testSemMarca() {
        let b = true
        let interpolated = "a \(b ? "}" : "c")"
        let quoteRegex = /"/
        let slashInString = "/* nao abre comentario"
        let ignored = "func testString_P999() {}"
        _ = (interpolated, quoteRegex, slashInString, ignored)
    }

    @MainActor
    func testAposInterpolacaoERegex_P013() throws {}
}

extension TrickyUITests {
    func testNaExtensao_P014() {}
}
''',
                encoding="utf-8",
            )
            found = placar.scan_ui_tests([swift_file], self.catalog)
            self.assertEqual(
                found,
                {
                    "TrickyUITests/testAposInterpolacaoERegex_P013": ("P-013",),
                    "TrickyUITests/testNaExtensao_P014": ("P-014",),
                },
            )

            # If a tagged test cannot be associated with a class (or would be hidden), cross-check raises PlacarError.
            broken_file = root / "BrokenUITests.swift"
            broken_file.write_text(
                "func testSoltoForaDeClasse_P015() {}\n",
                encoding="utf-8",
            )
            with self.assertRaises(placar.PlacarError):
                placar.scan_ui_tests([broken_file], self.catalog)

            # Private marked method must also error.
            priv_file = root / "PrivUITests.swift"
            priv_file.write_text(
                "final class PrivUITests: XCTestCase { private func testPrivado_P001() {} }\n",
                encoding="utf-8",
            )
            with self.assertRaises(placar.PlacarError):
                placar.scan_ui_tests([priv_file], self.catalog)

    # P2.5: _validate_devices requires expected family (missing, empty, unknown, ambiguous, same file -> error)
    def test_p2_validate_devices_requires_expected_family(self):
        cases = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testA_P001()", "result": "Passed"}]}}
        invalid_devices = [
            ("sem devices", None),
            ("lista vazia", []),
            ("modelo desconhecido", [{"modelName": "Apple Watch", "deviceName": "Watch"}]),
            ("família trocada", [{"modelName": "iPad Pro 13-inch", "deviceName": "Tailterm-sim-iPad"}]),
            ("família ambígua", [{"modelName": "iPhone / iPad", "deviceName": "Ambos"}]),
            ("devices não lista", "iPhone"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for label, dev in invalid_devices:
                with self.subTest(case=label), self.assertRaises(placar.PlacarError):
                    path = self.write_json(root, "dev.json", make_xcresult("iPhone", cases, devices=dev))
                    placar.parse_xcresult_tests(
                        path,
                        self.catalog,
                        expected_family="iPhone",
                        allowed_targets={"TailtermProvaUITests"},
                    )

            # Passing the exact same JSON file as both --iphone and --ipad MUST fail.
            project_path = root / "project.yml"
            project_path.write_text(yaml.safe_dump(make_project()), encoding="utf-8")
            same_file = self.write_json(root, "iphone.json", make_xcresult("iPhone", cases))
            iphone_meta = self.write_json(
                root, "iPhone.meta.json", {"commit": DEFAULT_COMMIT, "execucao": "77", "aparelho": "iPhone"}
            )
            ipad_meta = self.write_json(
                root, "iPad.meta.json", {"commit": DEFAULT_COMMIT, "execucao": "77", "aparelho": "iPad"}
            )
            stderr = io.StringIO()
            with patch("sys.stderr", new=stderr):
                rc = placar.main([
                    "score",
                    "--paridade", str(ROOT / "ios/paridade.json"),
                    "--project", str(project_path),
                    "--configuration", "Prova",
                    "--iphone", str(same_file),
                    "--iphone-meta", str(iphone_meta),
                    "--ipad", str(same_file),
                    "--ipad-meta", str(ipad_meta),
                ])
            self.assertEqual(rc, 1)
            self.assertIn("mesmo arquivo", stderr.getvalue())

    def test_real_xcode_json_model_name_repetitions_and_skipped(self):
        """Valida _validate_devices apenas por modelName e o formato real de testes do Xcode 26.5."""
        real_iphone_device = {
            "architecture": "arm64",
            "deviceId": "sim-iphone-exemplo",
            "deviceName": "Tailterm-Exemplo0-iPhone",
            "modelName": "iPhone SE (3rd generation)",
            "osBuildNumber": "23F77",
            "osVersion": "26.5",
            "platform": "iOS Simulator",
        }
        real_ipad_device = {
            "architecture": "arm64",
            "deviceId": "sim-ipad-exemplo",
            "deviceName": "Tailterm-Exemplo0-iPad",
            "modelName": "iPad Pro 13-inch (M5) (16GB)",
            "osBuildNumber": "23F77",
            "osVersion": "26.5",
            "platform": "iOS Simulator",
        }

        def make_xcode26_payload(device: dict, cases: list[dict]) -> dict:
            return {
                "devices": [device],
                "testNodes": [
                    {
                        "name": "Tailterm",
                        "nodeType": "Test Plan",
                        "result": "Passed",
                        "children": [
                            {
                                "name": "TailtermUITests",
                                "nodeIdentifierURL": "test://com.apple.xcode/Tailterm/TailtermUITests",
                                "nodeType": "UI test bundle",
                                "result": "Passed",
                                "children": [
                                    {
                                        "name": "RemovalUITests",
                                        "nodeIdentifierURL": "test://com.apple.xcode/Tailterm/TailtermUITests/RemovalUITests",
                                        "nodeType": "Test Suite",
                                        "result": "Passed",
                                        "children": cases,
                                    }
                                ],
                            }
                        ],
                    }
                ],
                "testPlanConfigurations": [
                    {"configurationId": "1", "configurationName": "Test Scheme Action"}
                ],
            }

        unmarked_iphone_cases = [
            {
                "duration": "24s",
                "durationInSeconds": 24.422,
                "name": "testAnEditOutlivesTheRowTakenOutElsewhere()",
                "nodeIdentifier": "RemovalUITests/testAnEditOutlivesTheRowTakenOutElsewhere()",
                "nodeIdentifierURL": "test://com.apple.xcode/Tailterm/TailtermUITests/RemovalUITests/testAnEditOutlivesTheRowTakenOutElsewhere",
                "nodeType": "Test Case",
                "result": "Passed",
            },
            {
                "duration": "48s",
                "durationInSeconds": 48.581,
                "name": "testBothWaysOutOfTheList()",
                "nodeIdentifier": "RemovalUITests/testBothWaysOutOfTheList()",
                "nodeIdentifierURL": "test://com.apple.xcode/Tailterm/TailtermUITests/RemovalUITests/testBothWaysOutOfTheList",
                "nodeType": "Test Case",
                "result": "Passed",
            },
        ]
        unmarked_ipad_cases = [
            {
                "children": [
                    {"duration": "26s", "durationInSeconds": 26.302, "name": "Repetition 1", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Passed"},
                    {"duration": "24s", "durationInSeconds": 24.907, "name": "Repetition 2", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Passed"},
                    {"duration": "24s", "durationInSeconds": 24.780, "name": "Repetition 3", "nodeIdentifier": "3", "nodeType": "Repetition", "result": "Passed"},
                ],
                "duration": "25s",
                "durationInSeconds": 25.330,
                "name": "testAnEditOutlivesTheRowTakenOutElsewhere()",
                "nodeIdentifier": "RemovalUITests/testAnEditOutlivesTheRowTakenOutElsewhere()",
                "nodeIdentifierURL": "test://com.apple.xcode/Tailterm/TailtermUITests/RemovalUITests/testAnEditOutlivesTheRowTakenOutElsewhere",
                "nodeType": "Test Case",
                "result": "Passed",
            },
            {
                "children": [{"name": "Test skipped", "nodeType": "Failure Message"}],
                "duration": "0,067s",
                "durationInSeconds": 0.067,
                "name": "testBothWaysOutOfTheList()",
                "nodeIdentifier": "RemovalUITests/testBothWaysOutOfTheList()",
                "nodeIdentifierURL": "test://com.apple.xcode/Tailterm/TailtermUITests/RemovalUITests/testBothWaysOutOfTheList",
                "nodeType": "Test Case",
                "result": "Skipped",
            },
        ]

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            iphone_unmarked = self.write_json(
                root, "iphone_unmarked.json", make_xcode26_payload(real_iphone_device, unmarked_iphone_cases)
            )
            ipad_unmarked = self.write_json(
                root, "ipad_unmarked.json", make_xcode26_payload(real_ipad_device, unmarked_ipad_cases)
            )
            self.assertEqual(
                placar.parse_xcresult_tests(
                    iphone_unmarked, self.catalog, expected_family="iPhone", allowed_targets={"TailtermUITests"}
                ),
                {},
            )
            self.assertEqual(
                placar.parse_xcresult_tests(
                    ipad_unmarked, self.catalog, expected_family="iPad", allowed_targets={"TailtermUITests"}
                ),
                {},
            )

            # deviceName nunca decide a família: só modelName vale.
            for label, bad_device, expected in (
                (
                    "deviceName iPhone sem modelName",
                    {k: v for k, v in real_iphone_device.items() if k != "modelName"},
                    "iPhone",
                ),
                (
                    "deviceName iPhone com modelName vazio",
                    {**real_iphone_device, "modelName": ""},
                    "iPhone",
                ),
                (
                    "deviceName iPhone com modelName Apple Watch",
                    {**real_iphone_device, "modelName": "Apple Watch"},
                    "iPhone",
                ),
                (
                    "deviceName iPad com modelName iPhone",
                    {**real_iphone_device, "deviceName": "Tailterm-Exemplo0-iPad"},
                    "iPad",
                ),
                (
                    "deviceName iPhone com modelName iPad",
                    {**real_ipad_device, "deviceName": "Tailterm-Exemplo0-iPhone"},
                    "iPhone",
                ),
            ):
                with self.subTest(case=label), self.assertRaises(placar.PlacarError):
                    p = self.write_json(root, "bad_dev.json", make_xcode26_payload(bad_device, unmarked_iphone_cases))
                    placar.parse_xcresult_tests(
                        p, self.catalog, expected_family=expected, allowed_targets={"TailtermUITests"}
                    )

            # modelName correto deve passar mesmo que deviceName contenha a outra família.
            swapped_name_iphone = self.write_json(
                root,
                "swapped_iphone.json",
                make_xcode26_payload({**real_iphone_device, "deviceName": "Tailterm-Exemplo0-iPad"}, unmarked_iphone_cases),
            )
            self.assertEqual(
                placar.parse_xcresult_tests(
                    swapped_name_iphone, self.catalog, expected_family="iPhone", allowed_targets={"TailtermUITests"}
                ),
                {},
            )
            swapped_name_ipad = self.write_json(
                root,
                "swapped_ipad.json",
                make_xcode26_payload({**real_ipad_device, "deviceName": "Tailterm-Exemplo0-iPhone"}, unmarked_ipad_cases),
            )
            self.assertEqual(
                placar.parse_xcresult_tests(
                    swapped_name_ipad, self.catalog, expected_family="iPad", allowed_targets={"TailtermUITests"}
                ),
                {},
            )

            # No formato real com repetições e pulado:
            # repetição não conta como teste novo; falha em uma repetição não passa; pulado não prova a função.
            tagged_iphone = make_xcode26_payload(
                real_iphone_device,
                [
                    {
                        "duration": "24s",
                        "durationInSeconds": 24.422,
                        "name": "testRepetidoPassou_P001()",
                        "nodeIdentifier": "RemovalUITests/testRepetidoPassou_P001()",
                        "nodeType": "Test Case",
                        "result": "Passed",
                    },
                    {
                        "duration": "21s",
                        "durationInSeconds": 21.043,
                        "name": "testRepetidoFalhou_P002()",
                        "nodeIdentifier": "RemovalUITests/testRepetidoFalhou_P002()",
                        "nodeType": "Test Case",
                        "result": "Passed",
                    },
                    {
                        "duration": "48s",
                        "durationInSeconds": 48.581,
                        "name": "testPulado_P003()",
                        "nodeIdentifier": "RemovalUITests/testPulado_P003()",
                        "nodeType": "Test Case",
                        "result": "Passed",
                    },
                ],
            )
            tagged_ipad = make_xcode26_payload(
                real_ipad_device,
                [
                    {
                        "children": [
                            {"duration": "26s", "durationInSeconds": 26.3, "name": "Repetition 1", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Passed"},
                            {"duration": "24s", "durationInSeconds": 24.9, "name": "Repetition 2", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Passed"},
                            {"duration": "24s", "durationInSeconds": 24.7, "name": "Repetition 3", "nodeIdentifier": "3", "nodeType": "Repetition", "result": "Passed"},
                        ],
                        "duration": "25s",
                        "durationInSeconds": 25.3,
                        "name": "testRepetidoPassou_P001()",
                        "nodeIdentifier": "RemovalUITests/testRepetidoPassou_P001()",
                        "nodeType": "Test Case",
                        "result": "Passed",
                    },
                    {
                        "children": [
                            {"duration": "22s", "durationInSeconds": 22.4, "name": "Repetition 1", "nodeIdentifier": "1", "nodeType": "Repetition", "result": "Passed"},
                            {"duration": "22s", "durationInSeconds": 22.1, "name": "Repetition 2", "nodeIdentifier": "2", "nodeType": "Repetition", "result": "Failed"},
                            {"duration": "21s", "durationInSeconds": 21.4, "name": "Repetition 3", "nodeIdentifier": "3", "nodeType": "Repetition", "result": "Passed"},
                        ],
                        "duration": "22s",
                        "durationInSeconds": 22.0,
                        "name": "testRepetidoFalhou_P002()",
                        "nodeIdentifier": "RemovalUITests/testRepetidoFalhou_P002()",
                        "nodeType": "Test Case",
                        "result": "Passed",
                    },
                    {
                        "children": [{"name": "Test skipped", "nodeType": "Failure Message"}],
                        "duration": "0,067s",
                        "durationInSeconds": 0.067,
                        "name": "testPulado_P003()",
                        "nodeIdentifier": "RemovalUITests/testPulado_P003()",
                        "nodeType": "Test Case",
                        "result": "Skipped",
                    },
                ],
            )
            ipad_path = self.write_json(root, "tagged_ipad.json", tagged_ipad)
            ipad_outcomes = placar.parse_xcresult_tests(
                ipad_path, self.catalog, expected_family="iPad", allowed_targets={"TailtermUITests"}
            )
            self.assertEqual(len(ipad_outcomes), 3)
            self.assertTrue(ipad_outcomes["TailtermUITests/RemovalUITests/testRepetidoPassou_P001"].passed)
            self.assertFalse(ipad_outcomes["TailtermUITests/RemovalUITests/testRepetidoFalhou_P002"].passed)
            self.assertFalse(ipad_outcomes["TailtermUITests/RemovalUITests/testPulado_P003"].passed)

            score = self.score_from_dicts(tagged_iphone, tagged_ipad)
            self.assertEqual(score["simulador"], {"total": 1, "ids": ["P-001"]})
            self.assertEqual(len(score["testes_marcados"]), 3)

    def test_score_requires_iphone_meta_and_ipad_meta(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            project_path = root / "project.yml"
            project_path.write_text(yaml.safe_dump(make_project()), encoding="utf-8")
            cases = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testA_P001()", "result": "Passed"}]}}
            iphone_path = self.write_json(root, "iPhone.json", make_xcresult("iPhone", cases))
            ipad_path = self.write_json(root, "iPad.json", make_xcresult("iPad", cases))
            iphone_meta = self.write_json(
                root, "iPhone.meta.json", {"commit": DEFAULT_COMMIT, "execucao": "88", "aparelho": "iPhone"}
            )
            ipad_meta = self.write_json(
                root, "iPad.meta.json", {"commit": DEFAULT_COMMIT, "execucao": "88", "aparelho": "iPad"}
            )

            base_cmd = [
                "score",
                "--paridade", str(ROOT / "ios/paridade.json"),
                "--project", str(project_path),
                "--configuration", "Prova",
                "--commit", DEFAULT_COMMIT,
                "--iphone", str(iphone_path),
                "--ipad", str(ipad_path),
            ]
            for label, extra in (
                ("sem ambos os metadados", []),
                ("sem --ipad-meta", ["--iphone-meta", str(iphone_meta)]),
                ("sem --iphone-meta", ["--ipad-meta", str(ipad_meta)]),
            ):
                with self.subTest(case=label):
                    stderr = io.StringIO()
                    with patch("sys.stderr", new=stderr):
                        rc = placar.main(base_cmd + extra)
                    self.assertEqual(rc, 1)
                    self.assertIn("--iphone-meta", stderr.getvalue())
                    self.assertIn("--ipad-meta", stderr.getvalue())

            with patch("sys.stdout", new=io.StringIO()):
                rc_ok = placar.main(
                    base_cmd + ["--iphone-meta", str(iphone_meta), "--ipad-meta", str(ipad_meta)]
                )
            self.assertEqual(rc_ok, 0)

    def test_simple_crosscheck_tracks_class_and_method(self):
        swift_source = """
import XCTest

final class FirstUITests: XCTestCase {
    private final class Helper {
        var count = 0
    }

    func testComum_P001() {}
    func testAposHelper_P002() {}
}

final class SecondUITests: XCTestCase {
    func testComum_P001() {}
}

extension SecondUITests {
    func testNaExtensao_P003() {}
}
"""
        simple = placar._simple_tagged_methods(swift_source, self.catalog)
        self.assertEqual(
            simple,
            {
                "FirstUITests/testComum_P001",
                "FirstUITests/testAposHelper_P002",
                "SecondUITests/testComum_P001",
                "SecondUITests/testNaExtensao_P003",
            },
        )

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            swift_file = root / "MultiClassUITests.swift"
            swift_file.write_text(swift_source, encoding="utf-8")

            found = placar.scan_ui_tests([swift_file], self.catalog)
            self.assertEqual(
                found,
                {
                    "FirstUITests/testComum_P001": ("P-001",),
                    "FirstUITests/testAposHelper_P002": ("P-002",),
                    "SecondUITests/testComum_P001": ("P-001",),
                    "SecondUITests/testNaExtensao_P003": ("P-003",),
                },
            )

            # Se o analisador principal perder SecondUITests/testComum_P001 mantendo
            # FirstUITests/testComum_P001, a conferência por classe+método deve acusar erro.
            dropped_second = """
final class FirstUITests: XCTestCase {
    func testComum_P001() {}
    func testAposHelper_P002() {}
}
extension SecondUITests {
    func testNaExtensao_P003() {}
}
"""
            with patch.object(placar, "_strip_swift_comments_and_strings", return_value=dropped_second):
                with self.assertRaises(placar.PlacarError) as ctx:
                    placar.scan_ui_tests([swift_file], self.catalog)
                self.assertIn("SecondUITests/testComum_P001", str(ctx.exception))

            # Se o analisador principal atribuir um método à classe errada, também deve acusar erro.
            wrong_class = """
final class FirstUITests: XCTestCase {
    func testComum_P001() {}
    func testAposHelper_P002() {}
    func testNaExtensao_P003() {}
}
final class SecondUITests: XCTestCase {
    func testComum_P001() {}
}
"""
            with patch.object(placar, "_strip_swift_comments_and_strings", return_value=wrong_class):
                with self.assertRaises(placar.PlacarError) as ctx:
                    placar.scan_ui_tests([swift_file], self.catalog)
                self.assertIn("SecondUITests/testNaExtensao_P003", str(ctx.exception))

    # P2.6: JSON and Markdown include commit and run ID; mismatched commits between iPhone and iPad fail
    def test_p2_commit_and_run_id_reported_and_mismatch_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            project_path = root / "project.yml"
            project_path.write_text(yaml.safe_dump(make_project()), encoding="utf-8")
            cases = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testA_P001()", "result": "Passed"}]}}
            iphone_path = self.write_json(root, "iPhone.json", make_xcresult("iPhone", cases))
            ipad_path = self.write_json(root, "iPad.json", make_xcresult("iPad", cases))
            iphone_meta = self.write_json(
                root, "iPhone.meta.json", {"commit": DEFAULT_COMMIT, "execucao": "777", "aparelho": "iPhone"}
            )
            ipad_meta_ok = self.write_json(
                root, "iPad.meta.json", {"commit": DEFAULT_COMMIT, "execucao": "777", "aparelho": "iPad"}
            )
            ipad_meta_other = self.write_json(
                root, "iPad_other.meta.json", {"commit": OTHER_COMMIT, "execucao": "777", "aparelho": "iPad"}
            )
            json_out = root / "placar.json"
            summary_out = root / "summary.md"

            with patch("sys.stdout", new=io.StringIO()):
                rc_ok = placar.main([
                    "score",
                    "--paridade", str(ROOT / "ios/paridade.json"),
                    "--project", str(project_path),
                    "--configuration", "Prova",
                    "--commit", DEFAULT_COMMIT,
                    "--execucao", "777",
                    "--iphone", str(iphone_path),
                    "--iphone-meta", str(iphone_meta),
                    "--ipad", str(ipad_path),
                    "--ipad-meta", str(ipad_meta_ok),
                    "--json-out", str(json_out),
                    "--summary-out", str(summary_out),
                ])
            self.assertEqual(rc_ok, 0)
            report = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(report["commit"], DEFAULT_COMMIT)
            self.assertEqual(report["execucao"], "777")
            summary = summary_out.read_text(encoding="utf-8")
            self.assertIn(DEFAULT_COMMIT, summary)
            self.assertIn("777", summary)

            # iPhone and iPad from different commits MUST fail!
            with patch("sys.stderr", new=io.StringIO()):
                rc_mismatch = placar.main([
                    "score",
                    "--paridade", str(ROOT / "ios/paridade.json"),
                    "--project", str(project_path),
                    "--configuration", "Prova",
                    "--commit", DEFAULT_COMMIT,
                    "--execucao", "777",
                    "--iphone", str(iphone_path),
                    "--iphone-meta", str(iphone_meta),
                    "--ipad", str(ipad_path),
                    "--ipad-meta", str(ipad_meta_other),
                ])
            self.assertEqual(rc_mismatch, 1)

            # Both devices matching each other but differing from expected --commit MUST fail!
            with self.assertRaises(placar.PlacarError):
                placar.verify_result_commits(OTHER_COMMIT, DEFAULT_COMMIT, DEFAULT_COMMIT)

    # P2.7: provas-aparelho.json rejects future date, unknown commit, simulator, and person names
    def test_p2_provas_aparelho_strict_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            valid_commit = init_git_repo(root)
            fixed_today = datetime.date(2026, 6, 15)

            valid_records = [
                {
                    "id": "P-001",
                    "data": "2026-06-15",
                    "commit": valid_commit,
                    "aparelho": "iPhone17,1",
                    "quem_viu": "responsável",
                },
                {
                    "id": "P-001",
                    "data": "2026-06-14",
                    "commit": valid_commit,
                    "aparelho": "iPad16,3",
                    "quem_viu": "proprietário",
                },
            ]
            loaded = placar.load_provas(
                self.write_json(root, "ok.json", valid_records),
                self.catalog,
                repo_root=root,
                today=fixed_today,
            )
            self.assertEqual(
                [(record["aparelho"], record["familia"]) for record in loaded],
                [("iPhone17,1", "iPhone"), ("iPad16,3", "iPad")],
            )

            base = valid_records[0]
            invalid_entries = [
                ("data futura", [{**base, "data": "2026-06-16"}]),
                ("data inexistente", [{**base, "data": "2026-02-30"}]),
                ("data fora do formato", [{**base, "data": "15/06/2026"}]),
                ("commit fora do histórico", [{**base, "commit": "deadbeef1234"}]),
                ("commit curto", [{**base, "commit": "abc"}]),
                ("commit não hex", [{**base, "commit": "zzzzzzz"}]),
                ("nome de pessoa em quem_viu", [{**base, "quem_viu": "Maria Silva"}]),
                ("usuário em quem_viu", [{**base, "quem_viu": "alex"}]),
                ("id inexistente", [{**base, "id": "P-999"}]),
                ("campo faltando", [{k: v for k, v in base.items() if k != "quem_viu"}]),
                ("campo extra", [{**base, "extra": "nao"}]),
                ("família externa", [{**base, "familia": "iPad"}]),
                ("raiz objeto", {"provas": []}),
            ]
            for label, payload in invalid_entries:
                with self.subTest(case=label), self.assertRaises(placar.PlacarError):
                    path = self.write_json(root, "bad.json", payload)
                    placar.load_provas(path, self.catalog, repo_root=root, today=fixed_today)

            for model in (
                "iPhone999,999", "Mac16,1", "RealityDevice14,1", "iPhone17,1 Simulator",
                "iphonesimulator", "iPhone 16", "iPad Air", "iPhone17,1 / iPad16,3",
                "iPhone17,1 iPhone17,2", " iPhone17,1", "iPad16,3\n", "iphone17,1", None,
            ):
                with self.subTest(aparelho=model), self.assertRaisesRegex(placar.PlacarError, "ProductName"):
                    path = self.write_json(root, "bad.json", [{**base, "aparelho": model}])
                    placar.load_provas(path, self.catalog, repo_root=root, today=fixed_today)

            for record, other_model in zip(valid_records, ("iPhone17,2", "iPad16,4")):
                with self.subTest(aparelho=other_model), self.assertRaisesRegex(placar.PlacarError, "Registro duplicado"):
                    path = self.write_json(root, "duplicate.json", [record, {**record, "aparelho": other_model}])
                    placar.load_provas(path, self.catalog, repo_root=root, today=fixed_today)

    # Core simulator & tag error rules preserved
    def test_simulator_requires_both_devices_and_all_tests_of_function(self):
        one = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testA_P013()", "result": "Passed"}]}}
        two_pass = {
            "TailtermProvaUITests": {
                "ProvaUITests": [
                    {"name": "testA_P013()", "result": "Passed"},
                    {"name": "testB_P013()", "result": "Passed"},
                ]
            }
        }
        self.assertEqual(
            self.score_from_dicts(make_xcresult("iPhone", two_pass), make_xcresult("iPad", two_pass))["simulador"],
            {"total": 1, "ids": ["P-013"]},
        )
        self.assertEqual(
            self.score_from_dicts(make_xcresult("iPhone", one), make_xcresult("iPad", {"TailtermProvaUITests": {}}))["simulador"],
            {"total": 0, "ids": []},
        )
        self.assertEqual(
            self.score_from_dicts(make_xcresult("iPhone", one), None)["simulador"],
            {"total": 0, "ids": []},
        )
        for status in ("Failed", "Skipped", "Expected Failure", "Unknown"):
            with self.subTest(status=status):
                partial = {
                    "TailtermProvaUITests": {
                        "ProvaUITests": [
                            {"name": "testA_P013()", "result": "Passed"},
                            {"name": "testB_P013()", "result": status},
                        ]
                    }
                }
                self.assertEqual(
                    self.score_from_dicts(make_xcresult("iPhone", two_pass), make_xcresult("iPad", partial))["simulador"],
                    {"total": 0, "ids": []},
                )
        # Missing test that is declared in source -> does not count.
        self.assertEqual(
            self.score_from_dicts(
                make_xcresult("iPhone", one),
                make_xcresult("iPad", one),
                source_marked={
                    "TailtermProvaUITests/ProvaUITests/testA_P013": ("P-013",),
                    "TailtermProvaUITests/ProvaUITests/testB_P013": ("P-013",),
                },
            )["simulador"],
            {"total": 0, "ids": []},
        )

    def test_multiple_numbers_and_retry_failure(self):
        multi = {"TailtermUITests": {"OptionsUITests": [{"name": "testOpcoes_P033_P034()", "result": "Passed"}]}}
        self.assertEqual(
            self.score_from_dicts(make_xcresult("iPhone", multi), make_xcresult("iPad", multi))["simulador"],
            {"total": 2, "ids": ["P-033", "P-034"]},
        )
        retry = {
            "TailtermUITests": {
                "OptionsUITests": [
                    {
                        "name": "testFlaky_P001()",
                        "result": "Passed",
                        "children": [
                            {"name": "Run 1", "nodeType": "Repetition", "result": "Failed"},
                            {"name": "Run 2", "nodeType": "Repetition", "result": "Passed"},
                        ],
                    }
                ]
            }
        }
        ok = {"TailtermUITests": {"OptionsUITests": [{"name": "testFlaky_P001()", "result": "Passed"}]}}
        self.assertEqual(
            self.score_from_dicts(make_xcresult("iPhone", retry), make_xcresult("iPad", ok))["simulador"],
            {"total": 0, "ids": []},
        )

    def test_invalid_tags_unknown_ids_and_unreadable_results_error(self):
        for unmarked in ("testNavigationAndAppearance", "testHTTP2Fallback", "testSFTP2Login", "testUTF8Strict"):
            self.assertEqual(placar.parse_tags(unmarked, self.catalog), ())

        for bad in (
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
        ):
            with self.subTest(method=bad), self.assertRaises(placar.PlacarError):
                placar.parse_tags(bad, self.catalog)

        # Even in Debug, invalid ID in results errors rather than silent 0.
        bad_res = make_xcresult("iPhone", {"TailtermProvaUITests": {"S": [{"name": "testRuim_P999()", "result": "Passed"}]}})
        with self.assertRaises(placar.PlacarError):
            self.score_from_dicts(bad_res, make_xcresult("iPad", {"TailtermProvaUITests": {}}), configuration="Debug")

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with self.assertRaises(placar.PlacarError):
                placar.parse_xcresult_tests(root / "ausente.json", self.catalog, "iPhone")
            bad_json = root / "bad.json"
            bad_json.write_text("{corrupt", encoding="utf-8")
            with self.assertRaises(placar.PlacarError):
                placar.parse_xcresult_tests(bad_json, self.catalog, "iPhone")
            for label, payload in (
                ("sem testNodes", {"devices": [{"modelName": "iPhone 16"}]}),
                ("status desconhecido", make_xcresult("iPhone", {"TailtermProvaUITests": {"S": [{"name": "testA_P001()", "result": "OK"}]}})),
            ):
                with self.subTest(case=label), self.assertRaises(placar.PlacarError):
                    p = self.write_json(root, "p.json", payload)
                    placar.parse_xcresult_tests(p, self.catalog, "iPhone")

    def test_portadas_rule_per_family_and_failed_not_covered_by_device(self):
        fixed_today = datetime.date(2026, 12, 30)

        def prova(func_id: str, aparelho: str) -> dict:
            return {
                "id": func_id,
                "data": "2026-12-30",
                "commit": DEFAULT_COMMIT,
                "aparelho": aparelho,
                "quem_viu": "responsável",
            }

        # 1) Simulador nos dois: conta como portada mesmo sem registro físico.
        both_sim = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testA_P001()", "result": "Passed"}]}}
        res_both_sim = self.score_from_dicts(
            make_xcresult("iPhone", both_sim),
            make_xcresult("iPad", both_sim),
            today=fixed_today,
        )
        self.assertEqual(res_both_sim["simulador"], {"total": 1, "ids": ["P-001"]})
        self.assertEqual(res_both_sim["aparelho_fisico"], {"total": 0, "ids": [], "parciais": {}})
        self.assertEqual(res_both_sim["portadas"], {"total": 1, "ids": ["P-001"]})

        # 2) Simulador no iPad e registro em iPhone físico (teste ausente no iPhone): conta.
        pad_only_sim = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testB_P002()", "result": "Passed"}]}}
        res_mixed = self.score_from_dicts(
            make_xcresult("iPhone", {"TailtermProvaUITests": {}}),
            make_xcresult("iPad", pad_only_sim),
            provas=[prova("P-002", "iPhone17,1")],
            source_marked={"TailtermProvaUITests/ProvaUITests/testB_P002": ("P-002",)},
            today=fixed_today,
        )
        self.assertEqual(res_mixed["simulador"], {"total": 0, "ids": []})
        self.assertEqual(res_mixed["aparelho_fisico"], {"total": 0, "ids": [], "parciais": {"P-002": "iPhone"}})
        self.assertEqual(res_mixed["portadas"], {"total": 1, "ids": ["P-002"]})

        # 3) Só registro em iPhone físico: não conta.
        res_only_iphone = self.score_from_dicts(
            None,
            None,
            provas=[prova("P-003", "iPhone17,1")],
            today=fixed_today,
        )
        self.assertEqual(res_only_iphone["aparelho_fisico"], {"total": 0, "ids": [], "parciais": {"P-003": "iPhone"}})
        self.assertEqual(res_only_iphone["portadas"], {"total": 0, "ids": []})

        # 4) Registros em iPhone e iPad físicos: conta (mesmo sem resultados de simulador).
        res_both_phys = self.score_from_dicts(
            None,
            None,
            provas=[prova("P-004", "iPhone17,1"), prova("P-004", "iPad16,3")],
            today=fixed_today,
        )
        self.assertEqual(res_both_phys["aparelho_fisico"], {"total": 1, "ids": ["P-004"], "parciais": {}})
        self.assertEqual(res_both_phys["portadas"], {"total": 1, "ids": ["P-004"]})

        # 5a) Teste marcado que FALHOU numa família não é coberto por registro físico: não conta.
        fail_iphone = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testFail_P005()", "result": "Failed"}]}}
        pass_ipad = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testFail_P005()", "result": "Passed"}]}}
        res_fail = self.score_from_dicts(
            make_xcresult("iPhone", fail_iphone),
            make_xcresult("iPad", pass_ipad),
            provas=[prova("P-005", "iPhone17,1"), prova("P-005", "iPad16,3")],
            today=fixed_today,
        )
        self.assertEqual(res_fail["portadas"], {"total": 0, "ids": []})

        # 5b) Falha em uma repetição também é falha e não é coberta por registro físico.
        retry_fail_iphone = {
            "TailtermProvaUITests": {
                "ProvaUITests": [
                    {
                        "name": "testRetry_P005()",
                        "result": "Passed",
                        "children": [
                            {"name": "Repetition 1", "nodeType": "Repetition", "result": "Failed"},
                            {"name": "Repetition 2", "nodeType": "Repetition", "result": "Passed"},
                        ],
                    }
                ]
            }
        }
        pass_retry_ipad = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testRetry_P005()", "result": "Passed"}]}}
        res_retry_fail = self.score_from_dicts(
            make_xcresult("iPhone", retry_fail_iphone),
            make_xcresult("iPad", pass_retry_ipad),
            provas=[prova("P-005", "iPhone17,1")],
            today=fixed_today,
        )
        self.assertEqual(res_retry_fail["portadas"], {"total": 0, "ids": []})

        # 5c) Teste PULADO numa família (com Failure Message "Test skipped" do Xcode 26.5) É coberto por registro físico.
        skipped_iphone = {
            "TailtermProvaUITests": {
                "ProvaUITests": [
                    {
                        "name": "testSkip_P006()",
                        "result": "Skipped",
                        "children": [{"name": "Test skipped", "nodeType": "Failure Message"}],
                    }
                ]
            }
        }
        pass_skip_ipad = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testSkip_P006()", "result": "Passed"}]}}
        res_skipped = self.score_from_dicts(
            make_xcresult("iPhone", skipped_iphone),
            make_xcresult("iPad", pass_skip_ipad),
            provas=[prova("P-006", "iPhone17,1")],
            today=fixed_today,
        )
        self.assertEqual(res_skipped["simulador"], {"total": 0, "ids": []})
        self.assertEqual(res_skipped["portadas"], {"total": 1, "ids": ["P-006"]})

        # 6) Espelho no iPad: falha no iPad não é coberta por registro físico (nem em repetição).
        pass_iphone = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testFailPad_P007()", "result": "Passed"}]}}
        fail_ipad = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testFailPad_P007()", "result": "Failed"}]}}
        res_fail_ipad = self.score_from_dicts(
            make_xcresult("iPhone", pass_iphone),
            make_xcresult("iPad", fail_ipad),
            provas=[prova("P-007", "iPhone17,1"), prova("P-007", "iPad16,3")],
            today=fixed_today,
        )
        self.assertEqual(res_fail_ipad["portadas"], {"total": 0, "ids": []})

        retry_fail_ipad = {
            "TailtermProvaUITests": {
                "ProvaUITests": [
                    {
                        "name": "testRetryPad_P007()",
                        "result": "Passed",
                        "children": [
                            {"name": "Repetition 1", "nodeType": "Repetition", "result": "Passed"},
                            {"name": "Repetition 2", "nodeType": "Repetition", "result": "Failed"},
                        ],
                    }
                ]
            }
        }
        pass_retry_iphone = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testRetryPad_P007()", "result": "Passed"}]}}
        res_retry_fail_ipad = self.score_from_dicts(
            make_xcresult("iPhone", pass_retry_iphone),
            make_xcresult("iPad", retry_fail_ipad),
            provas=[prova("P-007", "iPad16,3")],
            today=fixed_today,
        )
        self.assertEqual(res_retry_fail_ipad["portadas"], {"total": 0, "ids": []})

        # 7) Espelho no iPad: simulador no iPhone + iPad pulado/ausente com registro físico no iPad conta.
        skipped_ipad = {
            "TailtermProvaUITests": {
                "ProvaUITests": [
                    {
                        "name": "testSkipPad_P008()",
                        "result": "Skipped",
                        "children": [{"name": "Test skipped", "nodeType": "Failure Message"}],
                    }
                ]
            }
        }
        pass_skip_iphone = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testSkipPad_P008()", "result": "Passed"}]}}
        res_skipped_ipad = self.score_from_dicts(
            make_xcresult("iPhone", pass_skip_iphone),
            make_xcresult("iPad", skipped_ipad),
            provas=[prova("P-008", "iPad16,3")],
            today=fixed_today,
        )
        self.assertEqual(res_skipped_ipad["simulador"], {"total": 0, "ids": []})
        self.assertEqual(res_skipped_ipad["portadas"], {"total": 1, "ids": ["P-008"]})

        # Apenas iPad nos resultados do simulador (iphone_results=None) + registro físico no iPhone conta;
        # e o espelho: apenas iPhone (ipad_results=None) + registro físico no iPad também conta.
        res_pad_only_none_phone = self.score_from_dicts(
            None,
            make_xcresult("iPad", pad_only_sim),
            provas=[prova("P-002", "iPhone17,1")],
            today=fixed_today,
        )
        self.assertEqual(res_pad_only_none_phone["simulador"], {"total": 0, "ids": []})
        self.assertEqual(res_pad_only_none_phone["portadas"], {"total": 1, "ids": ["P-002"]})

        res_phone_only_none_pad = self.score_from_dicts(
            make_xcresult("iPhone", pass_skip_iphone),
            None,
            provas=[prova("P-008", "iPad16,3")],
            today=fixed_today,
        )
        self.assertEqual(res_phone_only_none_pad["simulador"], {"total": 0, "ids": []})
        self.assertEqual(res_phone_only_none_pad["portadas"], {"total": 1, "ids": ["P-008"]})

        res_only_ipad_phys = self.score_from_dicts(
            None,
            None,
            provas=[prova("P-003", "iPad16,3")],
            today=fixed_today,
        )
        self.assertEqual(res_only_ipad_phys["portadas"], {"total": 0, "ids": []})

    def test_two_marked_tests_missing_or_failed_with_other_family_green(self):
        source_marked = {
            "TailtermProvaUITests/ProvaUITests/testA_P013": ("P-013",),
            "TailtermProvaUITests/ProvaUITests/testB_P013": ("P-013",),
        }
        test_a = {"name": "testA_P013()", "result": "Passed"}
        test_b = {"name": "testB_P013()", "result": "Passed"}
        for family, model in (("iPhone", "iPhone17,1"), ("iPad", "iPad16,3")):
            proof = {
                "id": "P-013",
                "data": "2026-04-01",
                "commit": DEFAULT_COMMIT,
                "aparelho": model,
                "quem_viu": "responsável",
            }
            for status, has_proof, counts in (
                ("ausente", False, False),
                ("ausente", True, True),
                ("Failed", True, False),
            ):
                with self.subTest(family=family, status=status, has_proof=has_proof):
                    incomplete = [test_a] if status == "ausente" else [test_a, {**test_b, "result": status}]
                    results = [
                        make_xcresult(device_family, {
                            "TailtermProvaUITests": {
                                "ProvaUITests": incomplete if device_family == family else [test_a, test_b]
                            }
                        })
                        for device_family in ("iPhone", "iPad")
                    ]
                    report = self.score_from_dicts(
                        *results, source_marked=source_marked, provas=[proof] if has_proof else [],
                    )
                    self.assertEqual(report["portadas"], {"total": int(counts), "ids": ["P-013"] if counts else []})
                    self.assertEqual(report["simulador"], {"total": 0, "ids": []})
                    self.assertEqual(
                        report["aparelho_fisico"],
                        {"total": 0, "ids": [], "parciais": {"P-013": family} if has_proof else {}},
                    )

    def test_score_scan_project_tests_catches_missing_on_both_and_workflow_passes_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "UITests").mkdir()
            (root / "ProvaUITests").mkdir()
            (root / "AppTests").mkdir()
            (root / "ProvaUITests/ProvaUITests.swift").write_text(
                "final class ProvaUITests: XCTestCase {\n"
                "    func testUm_P013() {}\n"
                "    func testDois_P013() {}\n"
                "}\n",
                encoding="utf-8",
            )
            project_path = root / "project.yml"
            project_path.write_text(
                yaml.safe_dump(make_project(scheme_test_targets=["TailtermProvaUITests"])),
                encoding="utf-8",
            )
            # Apenas testUm_P013 rodou nos dois aparelhos; testDois_P013 está ausente em ambos.
            only_one = {"TailtermProvaUITests": {"ProvaUITests": [{"name": "testUm_P013()", "result": "Passed"}]}}
            iphone_path = self.write_json(root, "iPhone.json", make_xcresult("iPhone", only_one))
            ipad_path = self.write_json(root, "iPad.json", make_xcresult("iPad", only_one))
            iphone_meta = self.write_json(
                root, "iPhone.meta.json", {"commit": DEFAULT_COMMIT, "execucao": "50", "aparelho": "iPhone"}
            )
            ipad_meta = self.write_json(
                root, "iPad.meta.json", {"commit": DEFAULT_COMMIT, "execucao": "50", "aparelho": "iPad"}
            )
            json_with = root / "with_scan.json"
            json_without = root / "without_scan.json"
            common_args = [
                "score",
                "--paridade", str(ROOT / "ios/paridade.json"),
                "--project", str(project_path),
                "--configuration", "Prova",
                "--commit", DEFAULT_COMMIT,
                "--execucao", "50",
                "--iphone", str(iphone_path),
                "--iphone-meta", str(iphone_meta),
                "--ipad", str(ipad_path),
                "--ipad-meta", str(ipad_meta),
            ]
            with patch("sys.stdout", new=io.StringIO()):
                rc_with = placar.main(
                    common_args + ["--scan-project-tests", "--json-out", str(json_with)]
                )
            self.assertEqual(rc_with, 0)
            rep_with = json.loads(json_with.read_text(encoding="utf-8"))
            self.assertEqual(rep_with["simulador"], {"total": 0, "ids": []})
            self.assertEqual(rep_with["portadas"], {"total": 0, "ids": []})
            self.assertEqual(
                rep_with["testes_marcados"],
                [
                    "TailtermProvaUITests/ProvaUITests/testDois_P013",
                    "TailtermProvaUITests/ProvaUITests/testUm_P013",
                ],
            )

            with patch("sys.stdout", new=io.StringIO()):
                rc_without = placar.main(common_args + ["--json-out", str(json_without)])
            self.assertEqual(rc_without, 0)
            rep_without = json.loads(json_without.read_text(encoding="utf-8"))
            self.assertEqual(rep_without["simulador"], {"total": 1, "ids": ["P-013"]})

        raw_wf = (ROOT / ".github/workflows/ios-placar.yml").read_text(encoding="utf-8")
        workflow = yaml.safe_load(raw_wf)
        report_run = "\n".join(s.get("run", "") for s in workflow["jobs"]["report"]["steps"])
        self.assertIn("--scan-project-tests", report_run)

    def test_physical_proof_partial_column(self):
        fixed_today = datetime.date(2026, 12, 30)
        # Coluna "Aparelho físico": só iPhone aparece como parcial, não entra no total.
        report_partial = self.score_from_dicts(
            None,
            None,
            provas=[
                {
                    "id": "P-030",
                    "data": "2026-12-30",
                    "commit": DEFAULT_COMMIT,
                    "aparelho": "iPhone17,1",
                    "quem_viu": "responsável",
                }
            ],
            today=fixed_today,
        )
        self.assertEqual(report_partial["aparelho_fisico"], {"total": 0, "ids": [], "parciais": {"P-030": "iPhone"}})
        md_partial = placar.format_markdown(report_partial, self.catalog)
        self.assertIn("| Aparelho físico | 0 / 175 | parcial: P-030 (iPhone) |", md_partial)

        # Função com iPhone e iPad entra no total com as duas famílias; outra só com iPad fica como parcial.
        report_mixed = self.score_from_dicts(
            None,
            None,
            provas=[
                {
                    "id": "P-001",
                    "data": "2026-12-30",
                    "commit": DEFAULT_COMMIT,
                    "aparelho": "iPhone17,1",
                    "quem_viu": "responsável",
                },
                {
                    "id": "P-001",
                    "data": "2026-12-30",
                    "commit": DEFAULT_COMMIT,
                    "aparelho": "iPad16,3",
                    "quem_viu": "responsável",
                },
                {
                    "id": "P-040",
                    "data": "2026-12-30",
                    "commit": DEFAULT_COMMIT,
                    "aparelho": "iPad16,5",
                    "quem_viu": "equipe",
                },
            ],
            today=fixed_today,
        )
        self.assertEqual(
            report_mixed["aparelho_fisico"],
            {"total": 1, "ids": ["P-001"], "parciais": {"P-040": "iPad"}},
        )
        md_mixed = placar.format_markdown(report_mixed, self.catalog)
        self.assertIn("| Aparelho físico | 1 / 175 | P-001 (iPhone e iPad); parcial: P-040 (iPad) |", md_mixed)

    def test_alternativas_json_validation_reporting_and_workflow(self):
        fixed_today = datetime.date(2026, 12, 30)
        real_alts_path = ROOT / "ios/alternativas.json"
        real_alts = placar.load_alternativas(real_alts_path, self.catalog, today=fixed_today)
        self.assertEqual([item["id"] for item in real_alts], ["P-061", "P-063", "P-083"])
        self.assertTrue(all(item["data"] == "2026-12-30" for item in real_alts))

        # Alternativa aceita aparece no JSON e no resumo, mas NÃO dispensa prova.
        report_unproven = self.score_from_dicts(
            None,
            None,
            alternativas=real_alts,
            today=fixed_today,
        )
        self.assertEqual(report_unproven["portadas"], {"total": 0, "ids": []})
        self.assertEqual(report_unproven["simulador"], {"total": 0, "ids": []})
        self.assertEqual(report_unproven["aparelho_fisico"], {"total": 0, "ids": [], "parciais": {}})
        self.assertEqual(report_unproven["alternativas"]["total"], 3)
        self.assertEqual(report_unproven["alternativas"]["ids"], ["P-061", "P-063", "P-083"])
        md = placar.format_markdown(report_unproven, self.catalog)
        self.assertIn("Alternativas aceitas (3)", md)
        self.assertIn("P-061", md)
        self.assertIn("P-063", md)
        self.assertIn("P-083", md)
        self.assertIn("| Portadas (iPhone e iPad) | 0 / 175 | — |", md)

        # Erros de validação em alternativas.json.
        base = {"id": "P-061", "alternativa": "Texto válido.", "data": "2026-12-30"}
        invalid_cases = [
            ("id inexistente", [{**base, "id": "P-999"}]),
            ("id repetido", [base, {**base, "alternativa": "Outro texto."}]),
            ("texto vazio", [{**base, "alternativa": ""}]),
            ("texto só espaços", [{**base, "alternativa": "   "}]),
            ("U+200B zero-width space", [{**base, "alternativa": "Texto\u200binvisível."}]),
            ("apenas U+200B", [{**base, "alternativa": "\u200b"}]),
            ("quebra de linha LF", [{**base, "alternativa": "Linha 1\nLinha 2"}]),
            ("retorno de carro CR", [{**base, "alternativa": "Linha 1\rLinha 2"}]),
            ("tabulação", [{**base, "alternativa": "Coluna\tvalor"}]),
            ("controle NUL", [{**base, "alternativa": "Texto\x00nulo"}]),
            ("BOM U+FEFF", [{**base, "alternativa": "\ufeffTexto com BOM"}]),
            ("controle bidi U+202E", [{**base, "alternativa": "Texto\u202ebidi"}]),
            ("separador de linha U+2028", [{**base, "alternativa": "Linha\u2028quebrada"}]),
            ("espaço inseparável U+00A0", [{**base, "alternativa": "Texto\u00a0inseparável"}]),
            ("data futura", [{**base, "data": "2026-12-31"}]),
            ("data inexistente", [{**base, "data": "2026-02-30"}]),
            ("chave faltando", [{"id": "P-061", "alternativa": "Texto"}]),
            ("chave extra", [{**base, "extra": "nao"}]),
            ("raiz não lista", {"alternativas": []}),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for label, payload in invalid_cases:
                with self.subTest(case=label), self.assertRaises(placar.PlacarError):
                    p = self.write_json(root, "bad_alt.json", payload)
                    placar.load_alternativas(p, self.catalog, today=fixed_today)

        # Workflow inclui ios/alternativas.json nos gatilhos de PR e passa --alternativas.
        raw_wf = (ROOT / ".github/workflows/ios-placar.yml").read_text(encoding="utf-8")
        workflow = yaml.safe_load(raw_wf)
        triggers = workflow[True] if True in workflow else workflow["on"]
        self.assertIn("ios/alternativas.json", triggers["pull_request"]["paths"])
        plan_run = "\n".join(s.get("run", "") for s in workflow["jobs"]["plan"]["steps"])
        report_run = "\n".join(s.get("run", "") for s in workflow["jobs"]["report"]["steps"])
        self.assertIn("--alternativas ios/alternativas.json", plan_run)
        self.assertIn("--alternativas ios/alternativas.json", report_run)

    def test_plan_errors_when_marked_test_is_in_skipped_tests(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "UITests").mkdir()
            (root / "ProvaUITests").mkdir()
            (root / "AppTests").mkdir()
            (root / "UITests/RemovalUITests.swift").write_text(
                "final class RemovalUITests: XCTestCase {\n"
                "    func testPuladoMarcado_P035() {}\n"
                "    func testOutroSemMarca() {}\n"
                "}\n",
                encoding="utf-8",
            )

            for label, skipped in (
                ("classe/método em skippedTests", ["RemovalUITests/testPuladoMarcado_P035"]),
                ("classe/método com parênteses em skippedTests", ["RemovalUITests/testPuladoMarcado_P035()"]),
                ("classe inteira em skippedTests", ["RemovalUITests"]),
            ):
                with self.subTest(case=label):
                    project_path = root / "project.yml"
                    project_path.write_text(
                        yaml.safe_dump(
                            make_project(
                                scheme_test_targets=[
                                    "TailtermProvaUITests",
                                    {"name": "TailtermUITests", "skippedTests": skipped},
                                ]
                            )
                        ),
                        encoding="utf-8",
                    )
                    with self.assertRaises(placar.PlacarError):
                        placar.scan_project_tests(
                            project_path, placar.load_project(project_path), self.catalog
                        )
                    stderr = io.StringIO()
                    with patch("sys.stderr", new=stderr):
                        rc = placar.main([
                            "plan",
                            "--paridade", str(ROOT / "ios/paridade.json"),
                            "--project", str(project_path),
                        ])
                    self.assertEqual(rc, 1)
                    self.assertIn("skippedTests", stderr.getvalue())

            # Apenas teste não marcado em skippedTests passa no plan normalmente.
            ok_project_path = root / "project_ok.yml"
            ok_project_path.write_text(
                yaml.safe_dump(
                    make_project(
                        scheme_test_targets=[
                            "TailtermProvaUITests",
                            {"name": "TailtermUITests", "skippedTests": ["RemovalUITests/testOutroSemMarca"]},
                        ]
                    )
                ),
                encoding="utf-8",
            )
            with patch("sys.stdout", new=io.StringIO()):
                rc_ok = placar.main([
                    "plan",
                    "--paridade", str(ROOT / "ios/paridade.json"),
                    "--project", str(ok_project_path),
                ])
            self.assertEqual(rc_ok, 0)

    def test_plan_rejects_unsupported_scheme_test_forms(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "UITests").mkdir()
            (root / "ProvaUITests").mkdir()
            (root / "AppTests").mkdir()

            proj_skipped_true = make_project(
                scheme_test_targets=[
                    "TailtermProvaUITests",
                    {"name": "TailtermUITests", "skipped": True},
                ]
            )
            proj_selected_target = make_project(
                scheme_test_targets=[
                    "TailtermProvaUITests",
                    {"name": "TailtermUITests", "selectedTests": ["RemovalUITests/testA"]},
                ]
            )
            proj_selected_action = make_project()
            proj_selected_action["schemes"]["TailtermProva"]["test"]["selectedTests"] = ["TailtermProvaUITests"]

            proj_test_plans = make_project()
            proj_test_plans["schemes"]["TailtermProva"]["test"]["testPlans"] = [
                {"path": "TailtermProva.xctestplan"}
            ]

            for label, proj_dict, expected_token in (
                ("skipped: true no alvo", proj_skipped_true, "skipped: true"),
                ("selectedTests no alvo", proj_selected_target, "selectedTests"),
                ("selectedTests na ação test", proj_selected_action, "selectedTests"),
                ("testPlans na ação test", proj_test_plans, "testPlans"),
            ):
                with self.subTest(case=label):
                    p = root / "project.yml"
                    p.write_text(yaml.safe_dump(proj_dict), encoding="utf-8")
                    stderr = io.StringIO()
                    with patch("sys.stderr", new=stderr):
                        rc = placar.main([
                            "plan",
                            "--paridade", str(ROOT / "ios/paridade.json"),
                            "--project", str(p),
                        ])
                    self.assertEqual(rc, 1)
                    err = stderr.getvalue()
                    self.assertIn("não é suportada", err)
                    self.assertIn(expected_token, err)

    def test_simple_crosscheck_comments_and_quotes_in_multiline_strings(self):
        cases = [
            (
                '""" dentro de comentário de bloco inline',
                '''
import XCTest

final class InlineBlockCommentUITests: XCTestCase {
    func testInline() {
        let a = 1 /* """ */
        _ = a
    }

    func testAposInline_P001() {}
}
''',
                {"InlineBlockCommentUITests/testAposInline_P001": ("P-001",)},
            ),
            (
                '""" dentro de comentário de linha',
                '''
import XCTest

final class LineCommentUITests: XCTestCase {
    func testLinha() {
        let b = 2 // """
        _ = b
    }

    func testAposLinha_P002() {}
}
''',
                {"LineCommentUITests/testAposLinha_P002": ("P-002",)},
            ),
            (
                '""" dentro de comentário de bloco de várias linhas',
                '''
import XCTest

final class MultiBlockCommentUITests: XCTestCase {
    func testBloco() {
        let c = 3 /* bloco
        """
        func testFalsoNoBloco_P999() {}
        */
        _ = c
    }

    func testAposBloco_P003() {}
}
''',
                {"MultiBlockCommentUITests/testAposBloco_P003": ("P-003",)},
            ),
            (
                "aspas simples e duplas dentro de string de várias linhas",
                '''
import XCTest

final class QuotesInMultilineUITests: XCTestCase {
    func testAspas() {
        let texto = """
'aspas simples'
"aspas duplas"
\\"""
}
"""
        _ = texto
    }

    func testAposAspas_P004() {}
}
''',
                {"QuotesInMultilineUITests/testAposAspas_P004": ("P-004",)},
            ),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for idx, (label, swift_source, expected) in enumerate(cases):
                with self.subTest(case=label):
                    self.assertEqual(
                        placar._simple_tagged_methods(swift_source, self.catalog),
                        set(expected.keys()),
                    )
                    swift_file = root / f"QuoteCase{idx}UITests.swift"
                    swift_file.write_text(swift_source, encoding="utf-8")
                    self.assertEqual(placar.scan_ui_tests([swift_file], self.catalog), expected)

    def test_simple_crosscheck_indented_if_nonisolated_and_multiline_brace(self):
        cases = [
            (
                "classe indentada dentro de #if",
                """
import XCTest

#if targetEnvironment(simulator)
    final class IndentedIfUITests: XCTestCase {
        private final class Helper {
            var value = 0
        }

        func testDentroDoIf_P001() {}
    }
#endif
""",
                {"IndentedIfUITests/testDentroDoIf_P001": ("P-001",)},
            ),
            (
                "nonisolated class",
                """
import XCTest

nonisolated class NonisolatedUITests: XCTestCase {
    func testNonisolated_P002() {}
}
""",
                {"NonisolatedUITests/testNonisolated_P002": ("P-002",)},
            ),
            (
                "} na coluna 0 dentro de string de várias linhas",
                '''
import XCTest

final class MultilineBraceUITests: XCTestCase {
    func testTextoComChave() {
        let payload = """
{
"a": 1
}
"""
        let rawPayload = #"""
}
"""#
        _ = (payload, rawPayload)
    }

    func testDepoisDaString_P003() {}
}
''',
                {"MultilineBraceUITests/testDepoisDaString_P003": ("P-003",)},
            ),
        ]

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for index, (label, swift_source, expected) in enumerate(cases):
                with self.subTest(case=label):
                    self.assertEqual(
                        placar._simple_tagged_methods(swift_source, self.catalog),
                        set(expected.keys()),
                    )
                    swift_file = root / f"Case{index}UITests.swift"
                    swift_file.write_text(swift_source, encoding="utf-8")
                    self.assertEqual(placar.scan_ui_tests([swift_file], self.catalog), expected)


if __name__ == "__main__":
    unittest.main()
