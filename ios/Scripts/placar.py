"""Placar automático das funções portadas para iPhone e iPad.

Lê o catálogo de funções (`ios/paridade.json`), a definição do projeto
(`ios/project.yml`), os resultados do `xcresulttool get test-results tests`
por aparelho e o registro opcional de provas em aparelho físico
(`ios/provas-aparelho.json`).
"""

import argparse
from dataclasses import dataclass
import datetime
import json
import os
from pathlib import Path
import re
import sys
import yaml


PROOF_SCHEME = "TailtermProva"
PROOF_CONFIGURATION = "Prova"
UI_TEST_TARGET = "TailtermUITests"

ID_PATTERN = re.compile(r"^P-\d{3}$")
DATE_PATTERN = re.compile(r"^\d{4}-\d{2}-\d{2}$")
COMMIT_PATTERN = re.compile(r"^[0-9a-f]{7,40}$")

VALID_TAGGED_METHOD = re.compile(r"^test[A-Za-z0-9]+(?:_P\d{3})+$")
TAG_EXTRACTOR = re.compile(r"_P(\d{3})")

MALFORMED_TAG_PATTERNS = (
    re.compile(r"_[pP](?:\d+|[-_]\d+|$|[A-Za-z0-9]*\d)"),
    re.compile(r"(?:^|[^A-Z])P\d{3}(?:[^0-9]|$)"),
    re.compile(r"[pP]-\d+"),
    re.compile(r"_\d{2,}(?:_|$)"),
)

VALID_TEST_RESULTS = frozenset({"Passed", "Failed", "Skipped", "Expected Failure", "Unknown"})
NON_PASSING_CHILD_TYPES = frozenset({"Failure Message", "Expected Failure"})
RUN_CHILD_TYPES = frozenset({"Repetition", "Test Case Run", "Arguments"})
FORBIDDEN_CONDITION_KEYS = ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "GCC_PREPROCESSOR_DEFINITIONS")
FORBIDDEN_CONDITION_TOKENS = re.compile(r"\b(?:TAILTERMTEST|DEBUG)\b")


class PlacarError(ValueError):
    """Erro de formato, entrada ilegível ou referência inválida no placar."""


@dataclass(frozen=True)
class TestOutcome:
    tags: tuple[str, ...]
    passed: bool


def load_paridade(path: Path) -> dict[str, str]:
    """Carrega e valida `ios/paridade.json` (somente `id` e `nome`)."""
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PlacarError(f"Não foi possível ler o catálogo {path}: {exc}") from exc
    if not isinstance(raw, list) or not raw:
        raise PlacarError(f"Catálogo {path} deve ser uma lista JSON não vazia")
    catalog: dict[str, str] = {}
    for index, item in enumerate(raw):
        if not isinstance(item, dict) or set(item.keys()) != {"id", "nome"}:
            raise PlacarError(f"Item {index} de {path} deve conter apenas as chaves 'id' e 'nome'")
        func_id = item["id"]
        nome = item["nome"]
        if not isinstance(func_id, str) or not ID_PATTERN.fullmatch(func_id):
            raise PlacarError(f"Identificador inválido em {path}: {func_id!r}")
        if not isinstance(nome, str) or not nome.strip():
            raise PlacarError(f"Nome inválido para {func_id} em {path}")
        if func_id in catalog:
            raise PlacarError(f"Identificador duplicado em {path}: {func_id}")
        catalog[func_id] = nome.strip()
    return catalog


def load_provas(path: Path | None, valid_ids: set[str] | dict[str, str]) -> list[dict[str, str]]:
    """Carrega e valida o registro opcional de provas em aparelho físico."""
    if path is None:
        return []
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PlacarError(f"Não foi possível ler as provas em aparelho {path}: {exc}") from exc
    if not isinstance(raw, list):
        raise PlacarError(f"Arquivo de provas {path} deve ser uma lista JSON")
    required_keys = {"id", "data", "commit", "aparelho", "quem_viu"}
    records: list[dict[str, str]] = []
    for index, item in enumerate(raw):
        if not isinstance(item, dict) or set(item.keys()) != required_keys:
            raise PlacarError(
                f"Registro {index} em {path} deve conter exatamente: "
                + ", ".join(sorted(required_keys))
            )
        func_id = item["id"]
        if not isinstance(func_id, str) or func_id not in valid_ids:
            raise PlacarError(f"Função inexistente em {path} (registro {index}): {func_id!r}")
        date_str = item["data"]
        if not isinstance(date_str, str) or not DATE_PATTERN.fullmatch(date_str):
            raise PlacarError(f"Data inválida em {path} (registro {index}): {date_str!r}")
        try:
            datetime.date.fromisoformat(date_str)
        except ValueError as exc:
            raise PlacarError(f"Data inexistente em {path} (registro {index}): {date_str!r}") from exc
        commit = item["commit"]
        if not isinstance(commit, str) or not COMMIT_PATTERN.fullmatch(commit):
            raise PlacarError(f"Commit inválido em {path} (registro {index}): {commit!r}")
        for field in ("aparelho", "quem_viu"):
            value = item[field]
            if not isinstance(value, str) or not value.strip():
                raise PlacarError(f"Campo '{field}' vazio em {path} (registro {index})")
        records.append({
            "id": func_id,
            "data": date_str,
            "commit": commit,
            "aparelho": item["aparelho"].strip(),
            "quem_viu": item["quem_viu"].strip(),
        })
    return records


def load_project(path: Path) -> dict:
    """Carrega e valida `ios/project.yml`."""
    try:
        data = yaml.safe_load(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, yaml.YAMLError) as exc:
        raise PlacarError(f"Não foi possível ler o projeto {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise PlacarError(f"Arquivo de projeto inválido: {path}")
    targets = data.get("targets")
    if not isinstance(targets, dict) or not isinstance(targets.get("Tailterm"), dict):
        raise PlacarError(f"Alvo Tailterm ausente em {path}")
    return data


def _contains_forbidden_conditions(settings: object) -> bool:
    if not isinstance(settings, dict):
        return False
    for key, value in settings.items():
        if not isinstance(key, str):
            continue
        if any(key == prefix or key.startswith(prefix + "[") for prefix in FORBIDDEN_CONDITION_KEYS):
            text = " ".join(str(v) for v in value) if isinstance(value, list) else str(value)
            if FORBIDDEN_CONDITION_TOKENS.search(text):
                return True
    return False


def _config_section(settings: object, name: str) -> dict:
    if not isinstance(settings, dict):
        return {}
    configs = settings.get("configs")
    if configs is None:
        return {}
    if not isinstance(configs, dict):
        raise PlacarError("Seção settings.configs inválida no projeto")
    section = configs.get(name)
    if section is None:
        return {}
    if not isinstance(section, dict):
        raise PlacarError(f"Definições da configuração {name} inválidas no projeto")
    return section


def _base_section(settings: object) -> dict:
    if not isinstance(settings, dict):
        return {}
    base = settings.get("base")
    if base is None:
        return {}
    if not isinstance(base, dict):
        raise PlacarError("Seção settings.base inválida no projeto")
    return base


def check_proof_project(project: dict) -> tuple[bool, str | None]:
    """Verifica se o projeto declara o esquema `TailtermProva` com configuração `Prova` igual à Release."""
    schemes = project.get("schemes")
    if not isinstance(schemes, dict) or not isinstance(schemes.get(PROOF_SCHEME), dict):
        return False, f"Esquema {PROOF_SCHEME} ausente no projeto"

    scheme = schemes[PROOF_SCHEME]
    for action_name in ("test", "run"):
        action = scheme.get(action_name)
        if isinstance(action, dict) and "config" in action:
            if action["config"] != PROOF_CONFIGURATION:
                return (
                    False,
                    f"Esquema {PROOF_SCHEME} ({action_name}) usa configuração "
                    f"{action['config']!r} em vez de {PROOF_CONFIGURATION}",
                )

    configs = project.get("configs")
    if not isinstance(configs, dict) or PROOF_CONFIGURATION not in configs:
        return False, f"Configuração {PROOF_CONFIGURATION} ausente no projeto"

    proof_type = configs.get(PROOF_CONFIGURATION)
    if not isinstance(proof_type, str) or proof_type.lower() != "release":
        return False, f"Configuração {PROOF_CONFIGURATION} não é do tipo release no projeto"

    release_type = configs.get("Release", "release")
    if not isinstance(release_type, str) or release_type.lower() != "release":
        return False, "Configuração Release não é do tipo release no projeto"

    root_settings = project.get("settings")
    app_settings = project["targets"]["Tailterm"].get("settings")

    if _config_section(root_settings, PROOF_CONFIGURATION) != _config_section(root_settings, "Release"):
        return False, f"Configuração {PROOF_CONFIGURATION} difere de Release nas definições do projeto"
    if _config_section(app_settings, PROOF_CONFIGURATION) != _config_section(app_settings, "Release"):
        return False, f"Configuração {PROOF_CONFIGURATION} difere de Release no alvo Tailterm"

    for section in (
        _base_section(root_settings),
        _config_section(root_settings, PROOF_CONFIGURATION),
        _base_section(app_settings),
        _config_section(app_settings, PROOF_CONFIGURATION),
    ):
        if _contains_forbidden_conditions(section):
            return False, f"Configuração {PROOF_CONFIGURATION} ativa condições de depuração ou teste"

    return True, None


def configuration_qualifies(project: dict, configuration: str | None) -> tuple[bool, str | None]:
    """Só a configuração `Prova`, declarada igual à Release no projeto com esquema `TailtermProva`, conta."""
    if not isinstance(configuration, str) or not configuration.strip():
        raise PlacarError("Configuração de build obrigatória para apurar resultados do simulador")
    if configuration != PROOF_CONFIGURATION:
        return False, f"Configuração {configuration} não conta no placar (apenas {PROOF_CONFIGURATION} conta)"
    return check_proof_project(project)


def parse_tags(method_name: str, valid_ids: set[str] | dict[str, str]) -> tuple[str, ...]:
    """Extrai e valida marcas `_PNNN` no nome de um método de teste de tela."""
    name = method_name[:-2] if method_name.endswith("()") else method_name
    if VALID_TAGGED_METHOD.fullmatch(name):
        tags = tuple(f"P-{digits}" for digits in TAG_EXTRACTOR.findall(name))
        if len(tags) != len(set(tags)):
            raise PlacarError(f"Marca repetida no método {name}")
        for func_id in tags:
            if func_id not in valid_ids:
                raise PlacarError(f"Função {func_id} no método {name} não existe em paridade.json")
        return tags
    for pattern in MALFORMED_TAG_PATTERNS:
        if pattern.search(name):
            raise PlacarError(f"Marca em formato inválido no método {name}")
    return ()


def _strip_swift_comments_and_strings(text: str) -> str:
    """Remove comentários e literais Swift mantendo quebras de linha para localizar classes e métodos."""
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        # Line comment
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue
        # Block comment (supports Swift nesting)
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                    depth += 1
                    i += 2
                elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                    depth -= 1
                    i += 2
                else:
                    if text[i] == "\n":
                        out.append("\n")
                    i += 1
            out.append(" ")
            continue
        # Raw or regular string literal (#*"..."#* or #*"""..."""#*)
        if ch == "#" or ch == '"':
            hashes = 0
            j = i
            while j < n and text[j] == "#":
                hashes += 1
                j += 1
            if j < n and text[j] == '"':
                triple = text[j:j + 3] == '"""'
                delim = '"""' if triple else '"'
                j += len(delim)
                end_seq = delim + ("#" * hashes)
                while j < n:
                    if text[j] == "\\" and hashes == 0 and not triple:
                        j += 2
                        continue
                    if text.startswith(end_seq, j):
                        j += len(end_seq)
                        break
                    if text[j] == "\n":
                        out.append("\n")
                    j += 1
                out.append(" ")
                i = j
                continue
        out.append(ch)
        i += 1
    return "".join(out)


def ui_test_source_files(project_path: Path, project: dict) -> list[Path]:
    """Resolve os arquivos `.swift` do alvo `TailtermUITests` definidos no projeto."""
    target = project["targets"].get(UI_TEST_TARGET)
    if not isinstance(target, dict):
        raise PlacarError(f"Alvo {UI_TEST_TARGET} ausente em {project_path}")
    sources = target.get("sources")
    if not isinstance(sources, list):
        raise PlacarError(f"Fontes de {UI_TEST_TARGET} ausentes em {project_path}")
    base_dir = project_path.parent
    files: list[Path] = []
    seen: set[Path] = set()
    for entry in sources:
        if isinstance(entry, str):
            rel_path, excludes = entry, ()
        elif isinstance(entry, dict) and isinstance(entry.get("path"), str):
            rel_path = entry["path"]
            raw_excludes = entry.get("excludes") or []
            if not isinstance(raw_excludes, list):
                raise PlacarError(f"Exclusões inválidas em {UI_TEST_TARGET}")
            excludes = tuple(str(e) for e in raw_excludes)
        else:
            raise PlacarError(f"Entrada de fonte inválida em {UI_TEST_TARGET}: {entry!r}")
        resolved = base_dir / rel_path
        if resolved.is_file():
            candidates = [resolved] if resolved.suffix == ".swift" else []
        elif resolved.is_dir():
            candidates = sorted(p for p in resolved.rglob("*.swift") if p.is_file())
        else:
            raise PlacarError(f"Caminho de teste de tela não encontrado: {resolved}")
        for candidate in candidates:
            rel_to_entry = candidate.relative_to(resolved).as_posix() if resolved.is_dir() else candidate.name
            if any(rel_to_entry == ex or rel_to_entry.startswith(ex.rstrip("/") + "/") for ex in excludes):
                continue
            if candidate not in seen:
                seen.add(candidate)
                files.append(candidate)
    return sorted(files)


def scan_ui_tests(source_files: list[Path], valid_ids: set[str] | dict[str, str]) -> dict[str, tuple[str, ...]]:
    """Encontra todos os testes de tela marcados nos arquivos Swift e valida cada marca."""
    token_re = re.compile(
        r"\b(?:class\s+(?!(?:func|var|let)\b)|extension\s+)(\w+)\b"
        r"|\b((?:(?:private|fileprivate|internal|public|open)\s+)*)func\s+(test\w*)\s*\("
        r"|([{}])"
    )
    marked: dict[str, tuple[str, ...]] = {}

    for path in source_files:
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as exc:
            raise PlacarError(f"Não foi possível ler {path}: {exc}") from exc
        cleaned = _strip_swift_comments_and_strings(text)
        depth = 0
        type_stack: list[tuple[str, int]] = []
        pending_type: str | None = None

        for match in token_re.finditer(cleaned):
            type_name, modifiers, method_name, brace = match.groups()
            if type_name is not None:
                pending_type = type_name
            elif brace == "{":
                depth += 1
                if pending_type is not None:
                    type_stack.append((pending_type, depth))
                    pending_type = None
            elif brace == "}":
                while type_stack and type_stack[-1][1] == depth:
                    type_stack.pop()
                depth = max(0, depth - 1)
            elif method_name is not None and type_stack:
                current_class = type_stack[-1][0]
                tags = parse_tags(method_name, valid_ids)
                if tags:
                    if re.search(r"\b(?:private|fileprivate)\b", modifiers or ""):
                        raise PlacarError(
                            f"Método marcado {current_class}/{method_name} não pode ser privado"
                        )
                    key = f"{current_class}/{method_name}"
                    if key in marked:
                        raise PlacarError(f"Método de teste duplicado nos fontes: {key}")
                    marked[key] = tags

    return dict(sorted(marked.items()))


def _has_non_passing_child(node: dict) -> bool:
    children = node.get("children")
    if children is None:
        return False
    if not isinstance(children, list):
        raise PlacarError("Campo 'children' inválido no resultado de testes")
    for child in children:
        if not isinstance(child, dict):
            raise PlacarError("Nó filho inválido no resultado de testes")
        node_type = child.get("nodeType")
        if not isinstance(node_type, str) or not node_type:
            raise PlacarError("Campo 'nodeType' ausente ou inválido em nó filho")
        if node_type in NON_PASSING_CHILD_TYPES:
            return True
        if node_type in RUN_CHILD_TYPES and child.get("result") != "Passed":
            return True
        if _has_non_passing_child(child):
            return True
    return False


def _validate_devices(devices: object, expected_family: str | None, source_label: str) -> None:
    if devices is None:
        return
    if not isinstance(devices, list):
        raise PlacarError(f"Campo 'devices' inválido em {source_label}")
    if expected_family not in ("iPhone", "iPad") or not devices:
        return
    opposite = "iPad" if expected_family == "iPhone" else "iPhone"
    for entry in devices:
        if not isinstance(entry, dict):
            raise PlacarError(f"Entrada de aparelho inválida em {source_label}")
        fields = " ".join(
            str(entry.get(k, "")) for k in ("modelName", "deviceName", "deviceType")
        )
        if opposite.lower() in fields.lower() and expected_family.lower() not in fields.lower():
            raise PlacarError(
                f"Resultado de {source_label} pertence a {opposite}, mas era esperado {expected_family}"
            )


def parse_xcresult_tests(
    path: Path,
    valid_ids: set[str] | dict[str, str],
    expected_family: str | None = None,
) -> dict[str, TestOutcome]:
    """Lê e valida o JSON de `xcresulttool get test-results tests` para um aparelho."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PlacarError(f"Resultado ilegível em {path}: {exc}") from exc
    if not isinstance(data, dict) or not isinstance(data.get("testNodes"), list):
        raise PlacarError(f"JSON de resultado sem 'testNodes' válido em {path}")

    _validate_devices(data.get("devices"), expected_family, str(path))

    outcomes: dict[str, TestOutcome] = {}

    def walk(nodes: list, in_ui_bundle: bool, suite_name: str | None) -> None:
        for node in nodes:
            if not isinstance(node, dict):
                raise PlacarError(f"Nó de teste inválido em {path}")
            node_type = node.get("nodeType")
            name = node.get("name")
            if not isinstance(node_type, str) or not node_type or not isinstance(name, str):
                raise PlacarError(f"Nó sem 'nodeType' ou 'name' válido em {path}")

            children = node.get("children")
            if children is not None and not isinstance(children, list):
                raise PlacarError(f"Campo 'children' inválido em {path}")

            next_ui = in_ui_bundle
            next_suite = suite_name
            if node_type == "UI test bundle":
                next_ui = True
                next_suite = None
            elif node_type == "Unit test bundle":
                next_ui = False
                next_suite = None
            elif node_type == "Test Suite":
                next_suite = name

            if node_type == "Test Case":
                result = node.get("result")
                if not isinstance(result, str) or result not in VALID_TEST_RESULTS:
                    raise PlacarError(
                        f"Status de teste ilegível para {name!r} em {path}: {result!r}"
                    )
                non_passing_child = _has_non_passing_child(node)
                if next_ui:
                    method_name = name[:-2] if name.endswith("()") else name
                    derived_suite = next_suite
                    node_id = node.get("nodeIdentifier")
                    if node_id is not None and not isinstance(node_id, str):
                        raise PlacarError(f"Campo 'nodeIdentifier' inválido em {path}")
                    if not derived_suite and isinstance(node_id, str) and "/" in node_id:
                        derived_suite = node_id.split("/", 1)[0]
                    if not derived_suite:
                        raise PlacarError(f"Teste de tela sem suíte em {path}: {name!r}")
                    tags = parse_tags(method_name, valid_ids)
                    if tags:
                        key = f"{derived_suite}/{method_name}"
                        passed = (result == "Passed") and not non_passing_child
                        if key in outcomes:
                            outcomes[key] = TestOutcome(
                                tags=tags,
                                passed=outcomes[key].passed and passed,
                            )
                        else:
                            outcomes[key] = TestOutcome(tags=tags, passed=passed)
                continue

            if children:
                walk(children, next_ui, next_suite)

    walk(data["testNodes"], in_ui_bundle=False, suite_name=None)
    return outcomes


def compute_score(
    catalog: dict[str, str],
    project: dict,
    configuration: str | None,
    iphone_results: dict[str, TestOutcome] | None,
    ipad_results: dict[str, TestOutcome] | None,
    provas: list[dict[str, str]],
    source_marked: dict[str, tuple[str, ...]] | None = None,
    skip_reason: str | None = None,
) -> dict:
    """Apura o placar por coluna a partir dos resultados validados."""
    device_ids = sorted({entry["id"] for entry in provas})

    if iphone_results is None and ipad_results is None:
        config_counts = False
        motivo = skip_reason
        sim_ids: list[str] = []
        marked_keys = sorted(source_marked.keys()) if source_marked else []
    else:
        config_counts, motivo = configuration_qualifies(project, configuration)
        iphone_map = iphone_results or {}
        ipad_map = ipad_results or {}

        tests_by_id: dict[str, set[str]] = {}
        all_marked_keys: set[str] = set()

        if source_marked:
            for key, tags in source_marked.items():
                all_marked_keys.add(key)
                for func_id in tags:
                    tests_by_id.setdefault(func_id, set()).add(key)
        for device_map in (iphone_map, ipad_map):
            for key, outcome in device_map.items():
                all_marked_keys.add(key)
                for func_id in outcome.tags:
                    tests_by_id.setdefault(func_id, set()).add(key)

        sim_ids = []
        if config_counts:
            for func_id in sorted(catalog):
                required = tests_by_id.get(func_id)
                if not required:
                    continue
                if all(
                    (key in iphone_map and iphone_map[key].passed)
                    and (key in ipad_map and ipad_map[key].passed)
                    for key in required
                ):
                    sim_ids.append(func_id)
        marked_keys = sorted(all_marked_keys)

    portadas_ids = sorted(set(sim_ids) & set(device_ids))
    return {
        "total_funcoes": len(catalog),
        "esquema": PROOF_SCHEME,
        "configuracao": configuration,
        "simulador_elegivel": config_counts,
        "motivo_simulador": motivo,
        "simulador": {
            "total": len(sim_ids),
            "ids": sim_ids,
        },
        "aparelho_fisico": {
            "total": len(device_ids),
            "ids": device_ids,
        },
        "portadas": {
            "total": len(portadas_ids),
            "ids": portadas_ids,
        },
        "testes_marcados": [f"{UI_TEST_TARGET}/{key}" for key in marked_keys],
    }


def format_markdown(report: dict, catalog: dict[str, str]) -> str:
    """Formata o resumo em Markdown para `GITHUB_STEP_SUMMARY`."""
    total = report["total_funcoes"]

    def fmt_ids(ids: list[str]) -> str:
        return ", ".join(ids) if ids else "—"

    lines = [
        "### Placar iOS (iPhone e iPad)",
        "",
        "| Coluna | Total | Funções |",
        "|---|---:|---|",
        f"| Simulador (iPhone e iPad) | {report['simulador']['total']} / {total} | {fmt_ids(report['simulador']['ids'])} |",
        f"| Aparelho físico | {report['aparelho_fisico']['total']} / {total} | {fmt_ids(report['aparelho_fisico']['ids'])} |",
        f"| Portadas (simulador e aparelho) | {report['portadas']['total']} / {total} | {fmt_ids(report['portadas']['ids'])} |",
    ]

    if report["motivo_simulador"]:
        lines.extend(["", report["motivo_simulador"] + "."])
    elif report["configuracao"]:
        lines.extend([
            "",
            f"Build do simulador: esquema `{report['esquema']}`, configuração `{report['configuracao']}` "
            f"({len(report['testes_marcados'])} teste(s) marcado(s)).",
        ])

    proven_ids = sorted(set(report["simulador"]["ids"]) | set(report["aparelho_fisico"]["ids"]))
    if proven_ids:
        lines.extend(["", "#### Funções com prova", ""])
        for func_id in proven_ids:
            cols = []
            if func_id in report["simulador"]["ids"]:
                cols.append("simulador")
            if func_id in report["aparelho_fisico"]["ids"]:
                cols.append("aparelho físico")
            lines.append(f"- `{func_id}` — {catalog[func_id]} ({', '.join(cols)})")

    return "\n".join(lines) + "\n"


def _write_outputs(
    report: dict,
    markdown: str,
    json_out: Path | None,
    summary_out: Path | None,
) -> None:
    if json_out is not None:
        json_out.parent.mkdir(parents=True, exist_ok=True)
        json_out.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    target_summary = summary_out
    if target_summary is None:
        env_summary = os.environ.get("GITHUB_STEP_SUMMARY")
        if env_summary:
            target_summary = Path(env_summary)
    if target_summary is not None:
        target_summary.parent.mkdir(parents=True, exist_ok=True)
        with target_summary.open("a", encoding="utf-8") as handle:
            handle.write(markdown)

    print(markdown, end="")


def run_plan(args: argparse.Namespace) -> int:
    catalog = load_paridade(Path(args.paridade))
    provas = load_provas(Path(args.provas) if args.provas else None, catalog)
    project_path = Path(args.project)
    project = load_project(project_path)
    source_files = ui_test_source_files(project_path, project)
    marked = scan_ui_tests(source_files, catalog)

    proof_ok, proof_reason = check_proof_project(project)
    if not proof_ok:
        run_mac = False
        reason = f"{proof_reason}; nenhum Mac foi solicitado"
    elif not marked:
        run_mac = False
        reason = "Nenhum teste de tela marcado com P-NNN; nenhum Mac foi solicitado"
    else:
        run_mac = True
        reason = None

    only_testing = [f"{UI_TEST_TARGET}/{key}" for key in marked]
    if args.tests_out:
        tests_path = Path(args.tests_out)
        tests_path.parent.mkdir(parents=True, exist_ok=True)
        tests_path.write_text("".join(item + "\n" for item in only_testing), encoding="utf-8")

    if args.github_output:
        with Path(args.github_output).open("a", encoding="utf-8") as handle:
            handle.write(f"run_mac={'true' if run_mac else 'false'}\n")
            handle.write(f"marked_count={len(only_testing)}\n")
            handle.write(f"scheme={PROOF_SCHEME}\n")
            handle.write(f"configuration={PROOF_CONFIGURATION}\n")

    if not run_mac:
        report = compute_score(
            catalog=catalog,
            project=project,
            configuration=None,
            iphone_results=None,
            ipad_results=None,
            provas=provas,
            source_marked=marked,
            skip_reason=reason,
        )
        markdown = format_markdown(report, catalog)
        _write_outputs(
            report,
            markdown,
            Path(args.json_out) if args.json_out else None,
            Path(args.summary_out) if args.summary_out else None,
        )
    else:
        print(
            f"Placar: {len(only_testing)} teste(s) de tela marcado(s) para "
            f"{PROOF_SCHEME} ({PROOF_CONFIGURATION})."
        )
    return 0


def run_score(args: argparse.Namespace) -> int:
    if not args.iphone and not args.ipad:
        raise PlacarError("Informe ao menos um resultado de aparelho (--iphone ou --ipad)")
    catalog = load_paridade(Path(args.paridade))
    provas = load_provas(Path(args.provas) if args.provas else None, catalog)
    project_path = Path(args.project)
    project = load_project(project_path)

    source_marked: dict[str, tuple[str, ...]] | None = None
    if args.scan_project_tests:
        source_files = ui_test_source_files(project_path, project)
        source_marked = scan_ui_tests(source_files, catalog)

    iphone_results = (
        parse_xcresult_tests(Path(args.iphone), catalog, expected_family="iPhone")
        if args.iphone
        else None
    )
    ipad_results = (
        parse_xcresult_tests(Path(args.ipad), catalog, expected_family="iPad")
        if args.ipad
        else None
    )

    report = compute_score(
        catalog=catalog,
        project=project,
        configuration=args.configuration,
        iphone_results=iphone_results,
        ipad_results=ipad_results,
        provas=provas,
        source_marked=source_marked,
    )
    markdown = format_markdown(report, catalog)
    _write_outputs(
        report,
        markdown,
        Path(args.json_out) if args.json_out else None,
        Path(args.summary_out) if args.summary_out else None,
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Placar automático de paridade iOS (iPhone e iPad).")
    sub = parser.add_subparsers(dest="command", required=True)

    p_plan = sub.add_parser("plan", help="Conta testes marcados e decide se aciona o Mac.")
    p_plan.add_argument("--paridade", required=True, help="Caminho para ios/paridade.json")
    p_plan.add_argument("--project", required=True, help="Caminho para ios/project.yml")
    p_plan.add_argument("--provas", help="Caminho opcional para ios/provas-aparelho.json")
    p_plan.add_argument("--json-out", help="Arquivo de saída JSON quando não aciona o Mac")
    p_plan.add_argument("--summary-out", help="Arquivo de saída Markdown (padrão: GITHUB_STEP_SUMMARY)")
    p_plan.add_argument("--tests-out", help="Arquivo de saída com a lista de testes para -only-testing")
    p_plan.add_argument("--github-output", help="Arquivo GITHUB_OUTPUT para exportar variáveis")

    p_score = sub.add_parser("score", help="Apura o placar a partir dos resultados por aparelho.")
    p_score.add_argument("--paridade", required=True, help="Caminho para ios/paridade.json")
    p_score.add_argument("--project", required=True, help="Caminho para ios/project.yml")
    p_score.add_argument("--configuration", required=True, help="Configuração do build executada")
    p_score.add_argument("--iphone", help="JSON do xcresulttool para iPhone")
    p_score.add_argument("--ipad", help="JSON do xcresulttool para iPad")
    p_score.add_argument("--provas", help="Caminho opcional para ios/provas-aparelho.json")
    p_score.add_argument(
        "--scan-project-tests",
        action="store_true",
        help="Inclui todos os métodos marcados nos fontes de TailtermUITests como obrigatórios",
    )
    p_score.add_argument("--json-out", help="Arquivo de saída JSON")
    p_score.add_argument("--summary-out", help="Arquivo de saída Markdown (padrão: GITHUB_STEP_SUMMARY)")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if args.command == "plan":
            return run_plan(args)
        if args.command == "score":
            return run_score(args)
        raise PlacarError(f"Subcomando desconhecido: {args.command}")
    except PlacarError as exc:
        print(f"Erro no placar: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
