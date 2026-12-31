"""Placar automático das funções portadas para iPhone e iPad.

Lê o catálogo de funções (`ios/paridade.json`), a definição do projeto
(`ios/project.yml`), a lista de diferenças permitidas (`ios/Scripts/prova-settings.tsv`),
os resultados do `xcresulttool get test-results tests` por aparelho, o registro
opcional de provas em aparelho físico (`ios/provas-aparelho.json`) e o registro
opcional de alternativas aceitas (`ios/alternativas.json`).
"""

import argparse
from dataclasses import dataclass
import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import unicodedata
import yaml


PROOF_SCHEME = "TailtermProva"
PROOF_CONFIGURATION = "Prova"
DEFAULT_ALLOWLIST = Path(__file__).with_name("prova-settings.tsv")
MODEL_CATALOG = Path(__file__).resolve().parents[1] / "modelos-aparelho.json"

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

PROVA_RULE_VALUES = {
    "identity": ("tech.intrador.tailterm", "tech.intrador.tailterm.prova"),
    "name": ("Tailterm", "Tailterm Prova"),
    "simulator": (None, "iphonesimulator"),
}

PRODUCT_NAME_PATTERN = re.compile(r"(iPhone|iPad)[0-9]+,[0-9]+")
ALLOWED_VERIFIER_ROLES = frozenset({"responsável", "proprietário", "mantenedor", "equipe"})

REGEX_PRECEDING_CHARS = frozenset("=([{,:;?!&|+-*<>~^\n")
REGEX_PRECEDING_KEYWORDS = frozenset({"return", "case", "in", "where", "try", "await", "throw"})
RAW_TYPE_DECL_RE = re.compile(
    r"^([ \t]*)(?:@\w+(?:\([^)]*\))?[ \t]+)*"
    r"(?:(?:private|fileprivate|internal|public|open|final|nonisolated)[ \t]+)*"
    r"(?:class[ \t]+(?!(?:func|var|let)\b)|extension[ \t]+)(\w+)\b"
)
RAW_FUNC_DECL_RE = re.compile(
    r"(?:^|\{)[ \t]*(?:@\w+(?:\([^)]*\))?[ \t]+)*"
    r"(?:(?:private|fileprivate|internal|public|open|override|final|nonisolated)[ \t]+)*"
    r"func[ \t]+(test\w*)[ \t]*\("
)


class PlacarError(ValueError):
    """Erro de formato, entrada ilegível ou referência inválida no placar."""


@dataclass(frozen=True)
class TestOutcome:
    tags: tuple[str, ...]
    passed: bool
    failed: bool = False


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


def _commit_in_history(repo_root: Path, commit: str) -> bool:
    try:
        obj_type = subprocess.run(
            ["git", "-C", str(repo_root), "cat-file", "-t", commit],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        if obj_type.returncode != 0 or obj_type.stdout.strip() != "commit":
            return False
        ancestor = subprocess.run(
            ["git", "-C", str(repo_root), "merge-base", "--is-ancestor", commit, "HEAD"],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        return ancestor.returncode == 0
    except (OSError, subprocess.SubprocessError) as exc:
        raise PlacarError(f"Não foi possível consultar o histórico Git em {repo_root}: {exc}") from exc


def _resolve_repo_root(hint: Path | None) -> Path | None:
    if hint is None:
        return None
    start = hint if hint.is_dir() else hint.parent
    try:
        result = subprocess.run(
            ["git", "-C", str(start), "rev-parse", "--show-toplevel"],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0 or not result.stdout.strip():
        return None
    return Path(result.stdout.strip())


def _resolve_head_commit(repo_root: Path | None) -> str | None:
    if repo_root is None:
        return None
    try:
        result = subprocess.run(
            ["git", "-C", str(repo_root), "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    sha = result.stdout.strip()
    return sha if result.returncode == 0 and COMMIT_PATTERN.fullmatch(sha) else None


def _has_forbidden_text_chars(text: str) -> bool:
    for ch in text:
        category = unicodedata.category(ch)
        if category.startswith("C") or category in ("Zl", "Zp") or (category == "Zs" and ch != " "):
            return True
    return False


def _unique_json_object(pairs: list[tuple[str, object]]) -> dict[str, object]:
    result: dict[str, object] = {}
    for key, value in pairs:
        if key in result:
            raise PlacarError("Chave JSON repetida")
        result[key] = value
    return result


def _load_model_families(path: Path) -> dict[str, str]:
    try:
        raw = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=_unique_json_object)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, PlacarError) as exc:
        raise PlacarError(f"Não foi possível ler o catálogo de modelos {path}: {exc}") from exc

    models = raw.get("modelos") if isinstance(raw, dict) else None
    if not isinstance(models, list):
        raise PlacarError(f"Lista 'modelos' ausente ou inválida no catálogo {path}")
    families: dict[str, str] = {}
    for model in models:
        match = PRODUCT_NAME_PATTERN.fullmatch(model) if isinstance(model, str) else None
        if match is None or model in families:
            raise PlacarError(f"Código de modelo inválido ou duplicado no catálogo {path}")
        families[model] = match[1]
    if set(families.values()) != {"iPhone", "iPad"}:
        raise PlacarError(f"Catálogo {path} deve conter modelos de iPhone e iPad")
    return families


def load_provas(
    path: Path | None,
    valid_ids: set[str] | dict[str, str],
    *,
    repo_root: Path | None = None,
    today: datetime.date | None = None,
) -> list[dict[str, str]]:
    """Carrega as provas e deriva a família pelo ProductName do catálogo."""
    model_families = _load_model_families(MODEL_CATALOG)
    if path is None:
        return []
    try:
        raw = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=_unique_json_object)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError, PlacarError) as exc:
        raise PlacarError(f"Não foi possível ler as provas em aparelho {path}: {exc}") from exc
    if not isinstance(raw, list):
        raise PlacarError(f"Arquivo de provas {path} deve ser uma lista JSON")
    required_keys = {"id", "data", "commit", "aparelho", "quem_viu"}
    reference_today = today if today is not None else datetime.date.today()
    records: list[dict[str, str]] = []
    seen_per_family: set[tuple[str, str]] = set()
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
            proof_date = datetime.date.fromisoformat(date_str)
        except ValueError as exc:
            raise PlacarError(f"Data inexistente em {path} (registro {index}): {date_str!r}") from exc
        if proof_date > reference_today:
            raise PlacarError(f"Data futura em {path} (registro {index}): {date_str!r}")
        commit = item["commit"]
        if not isinstance(commit, str) or not COMMIT_PATTERN.fullmatch(commit):
            raise PlacarError(f"Commit inválido em {path} (registro {index}): {commit!r}")
        if repo_root is not None and not _commit_in_history(repo_root, commit):
            raise PlacarError(
                f"Commit fora do histórico em {path} (registro {index}): {commit}"
            )

        aparelho = item["aparelho"]
        if not isinstance(aparelho, str) or aparelho not in model_families:
            raise PlacarError(
                f"Campo 'aparelho' em {path} (registro {index}) deve coincidir com um código "
                f"ProductName de {MODEL_CATALOG.name}, como iPhone17,1 ou iPad16,3"
            )
        familia = model_families[aparelho]
        if (func_id, familia) in seen_per_family:
            raise PlacarError(
                f"Registro duplicado para {func_id} na família {familia} em {path} (registro {index})"
            )
        seen_per_family.add((func_id, familia))

        quem_viu = item["quem_viu"]
        if not isinstance(quem_viu, str) or not quem_viu.strip():
            raise PlacarError(f"Campo 'quem_viu' vazio em {path} (registro {index})")
        quem_viu = quem_viu.strip()
        if quem_viu.lower() not in ALLOWED_VERIFIER_ROLES:
            raise PlacarError(
                f"Campo 'quem_viu' deve indicar um papel ({', '.join(sorted(ALLOWED_VERIFIER_ROLES))}), "
                f"nunca nome de pessoa em {path} (registro {index}): {quem_viu!r}"
            )

        records.append({
            "id": func_id,
            "data": date_str,
            "commit": commit,
            "aparelho": aparelho,
            "familia": familia,
            "quem_viu": quem_viu,
        })
    return records


def load_alternativas(
    path: Path | None,
    valid_ids: set[str] | dict[str, str],
    *,
    today: datetime.date | None = None,
) -> list[dict[str, str]]:
    """Carrega e valida o registro opcional de alternativas aceitas ao Android."""
    if path is None:
        return []
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PlacarError(f"Não foi possível ler as alternativas {path}: {exc}") from exc
    if not isinstance(raw, list):
        raise PlacarError(f"Arquivo de alternativas {path} deve ser uma lista JSON")
    required_keys = {"id", "alternativa", "data"}
    reference_today = today if today is not None else datetime.date.today()
    records: list[dict[str, str]] = []
    seen_ids: set[str] = set()
    for index, item in enumerate(raw):
        if not isinstance(item, dict) or set(item.keys()) != required_keys:
            raise PlacarError(
                f"Registro {index} em {path} deve conter exatamente: "
                + ", ".join(sorted(required_keys))
            )
        func_id = item["id"]
        if not isinstance(func_id, str) or func_id not in valid_ids:
            raise PlacarError(f"Função inexistente em {path} (registro {index}): {func_id!r}")
        if func_id in seen_ids:
            raise PlacarError(f"Alternativa repetida para {func_id} em {path} (registro {index})")
        seen_ids.add(func_id)

        alternativa = item["alternativa"]
        if not isinstance(alternativa, str) or not alternativa.strip():
            raise PlacarError(f"Texto da alternativa vazio em {path} (registro {index})")
        if _has_forbidden_text_chars(alternativa):
            raise PlacarError(
                f"Texto da alternativa contém caractere invisível ou de controle em {path} (registro {index})"
            )

        date_str = item["data"]
        if not isinstance(date_str, str) or not DATE_PATTERN.fullmatch(date_str):
            raise PlacarError(f"Data inválida em {path} (registro {index}): {date_str!r}")
        try:
            alt_date = datetime.date.fromisoformat(date_str)
        except ValueError as exc:
            raise PlacarError(f"Data inexistente em {path} (registro {index}): {date_str!r}") from exc
        if alt_date > reference_today:
            raise PlacarError(f"Data futura em {path} (registro {index}): {date_str!r}")

        records.append({
            "id": func_id,
            "alternativa": alternativa.strip(),
            "data": date_str,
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


def load_prova_allowlist(path: Path | None = None) -> dict[str, str]:
    """Lê `ios/Scripts/prova-settings.tsv` e devolve o mapa ajuste -> regra."""
    manifest = path if path is not None else DEFAULT_ALLOWLIST
    try:
        lines = manifest.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeDecodeError) as exc:
        raise PlacarError(f"Não foi possível ler a lista de diferenças {manifest}: {exc}") from exc
    allowed: dict[str, str] = {}
    valid_rules = {"config", *PROVA_RULE_VALUES}
    for lineno, line in enumerate(lines, start=1):
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) != 3:
            raise PlacarError(f"Linha {lineno} inválida em {manifest}")
        key, rule, reason = parts
        if not key.strip() or not reason.strip() or key in allowed or rule not in valid_rules:
            raise PlacarError(f"Entrada inválida em {manifest} (linha {lineno}): {key!r}")
        allowed[key] = rule
    if not allowed:
        raise PlacarError(f"Lista de diferenças vazia em {manifest}")
    return allowed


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


def has_proof_scheme(project: dict) -> bool:
    schemes = project.get("schemes")
    return isinstance(schemes, dict) and PROOF_SCHEME in schemes


def proof_scheme_test_targets(project: dict) -> list[str]:
    """Lê e valida os alvos de teste declarados no esquema `TailtermProva`."""
    schemes = project.get("schemes")
    if not isinstance(schemes, dict) or PROOF_SCHEME not in schemes:
        return []
    scheme = schemes[PROOF_SCHEME]
    if not isinstance(scheme, dict):
        raise PlacarError(f"Esquema {PROOF_SCHEME} inválido no projeto")
    test_action = scheme.get("test")
    if not isinstance(test_action, dict):
        raise PlacarError(f"Ação test ausente no esquema {PROOF_SCHEME}")
    if test_action.get("testPlans") is not None:
        raise PlacarError(
            f"Forma 'testPlans' no esquema {PROOF_SCHEME} não é suportada pelo placar"
        )
    if test_action.get("selectedTests") is not None:
        raise PlacarError(
            f"Forma 'selectedTests' no esquema {PROOF_SCHEME} não é suportada pelo placar"
        )
    raw_targets = test_action.get("targets")
    if not isinstance(raw_targets, list) or not raw_targets:
        raise PlacarError(f"Esquema {PROOF_SCHEME} não declara alvos de teste")

    all_targets = project.get("targets") or {}
    resolved: list[str] = []
    for entry in raw_targets:
        if isinstance(entry, str):
            target_name = entry
        elif isinstance(entry, dict) and isinstance(entry.get("name"), str):
            target_name = entry["name"]
            if entry.get("skipped") is True:
                raise PlacarError(
                    f"Forma 'skipped: true' no alvo {target_name} do esquema {PROOF_SCHEME} não é suportada pelo placar"
                )
            if entry.get("selectedTests") is not None:
                raise PlacarError(
                    f"Forma 'selectedTests' no alvo {target_name} do esquema {PROOF_SCHEME} não é suportada pelo placar"
                )
            if entry.get("enabled") is False:
                continue
        else:
            raise PlacarError(f"Alvo de teste inválido no esquema {PROOF_SCHEME}: {entry!r}")
        target_cfg = all_targets.get(target_name)
        if not isinstance(target_cfg, dict):
            raise PlacarError(f"Alvo {target_name} do esquema {PROOF_SCHEME} não existe em targets")
        if target_cfg.get("type") != "bundle.ui-testing":
            raise PlacarError(
                f"Alvo {target_name} no esquema {PROOF_SCHEME} não é bundle.ui-testing"
            )
        if target_name not in resolved:
            resolved.append(target_name)
    if not resolved:
        raise PlacarError(f"Esquema {PROOF_SCHEME} não possui alvos de teste ativos")
    return resolved


def proof_scheme_skipped_tests(project: dict) -> dict[str, set[str]]:
    """Lê `skippedTests` por alvo de teste declarado no esquema `TailtermProva`."""
    schemes = project.get("schemes")
    if not isinstance(schemes, dict) or PROOF_SCHEME not in schemes:
        return {}
    scheme = schemes[PROOF_SCHEME]
    if not isinstance(scheme, dict):
        raise PlacarError(f"Esquema {PROOF_SCHEME} inválido no projeto")
    test_action = scheme.get("test")
    if not isinstance(test_action, dict):
        return {}
    raw_targets = test_action.get("targets")
    if not isinstance(raw_targets, list):
        return {}

    skipped_by_target: dict[str, set[str]] = {}
    for entry in raw_targets:
        if not isinstance(entry, dict) or entry.get("enabled") is False:
            continue
        target_name = entry.get("name")
        if not isinstance(target_name, str):
            continue
        raw_skipped = entry.get("skippedTests")
        if raw_skipped is None:
            continue
        if not isinstance(raw_skipped, list):
            raise PlacarError(
                f"Campo skippedTests inválido para {target_name} no esquema {PROOF_SCHEME}"
            )
        bucket = skipped_by_target.setdefault(target_name, set())
        for item in raw_skipped:
            if not isinstance(item, str) or not item.strip():
                raise PlacarError(
                    f"Entrada inválida em skippedTests de {target_name} no esquema {PROOF_SCHEME}: {item!r}"
                )
            normalized = item.strip()
            if normalized.endswith("()"):
                normalized = normalized[:-2]
            prefix = f"{target_name}/"
            if normalized.startswith(prefix):
                normalized = normalized[len(prefix):]
            bucket.add(normalized)
    return skipped_by_target


def _check_allowed_differences(
    base_settings: dict,
    release_overrides: dict,
    prova_overrides: dict,
    allowed: dict[str, str],
    scope_label: str,
) -> None:
    release_effective = {**base_settings, **release_overrides}
    prova_effective = {**base_settings, **prova_overrides}
    for key in sorted(release_effective.keys() | prova_effective.keys()):
        left = release_effective.get(key)
        right = prova_effective.get(key)
        if left == right:
            continue
        rule = allowed.get(key)
        if rule not in PROVA_RULE_VALUES:
            raise PlacarError(
                f"Configuração {PROOF_CONFIGURATION} difere de Release em ajuste fora da lista "
                f"({scope_label}): {key}"
            )
        expected_left, expected_right = PROVA_RULE_VALUES[rule]
        if expected_left is not None and left != expected_left:
            raise PlacarError(
                f"Ajuste {key} em Release difere do esperado ({expected_left!r}): {left!r}"
            )
        if right != expected_right:
            raise PlacarError(
                f"Ajuste {key} em {PROOF_CONFIGURATION} difere do esperado "
                f"({expected_right!r}): {right!r}"
            )


def check_proof_project(
    project: dict,
    allowlist_path: Path | None = None,
) -> tuple[bool, str | None]:
    """Verifica o esquema `TailtermProva` e a configuração `Prova`.

    Esquema ausente retorna `(False, motivo)` para publicar 0 sem pedir Mac.
    Esquema presente que não qualifica levanta `PlacarError`.
    """
    schemes = project.get("schemes")
    if schemes is None:
        return False, f"Esquema {PROOF_SCHEME} ausente no projeto"
    if not isinstance(schemes, dict):
        raise PlacarError("Seção schemes inválida no projeto")
    if PROOF_SCHEME not in schemes:
        return False, f"Esquema {PROOF_SCHEME} ausente no projeto"

    scheme = schemes[PROOF_SCHEME]
    if not isinstance(scheme, dict):
        raise PlacarError(f"Esquema {PROOF_SCHEME} inválido no projeto")

    test_action = scheme.get("test")
    if not isinstance(test_action, dict) or test_action.get("config") != PROOF_CONFIGURATION:
        raise PlacarError(
            f"Esquema {PROOF_SCHEME} deve executar testes na configuração {PROOF_CONFIGURATION}"
        )
    run_action = scheme.get("run")
    if isinstance(run_action, dict) and "config" in run_action and run_action["config"] != PROOF_CONFIGURATION:
        raise PlacarError(
            f"Esquema {PROOF_SCHEME} (run) usa configuração {run_action['config']!r} "
            f"em vez de {PROOF_CONFIGURATION}"
        )

    proof_scheme_test_targets(project)

    configs = project.get("configs")
    if not isinstance(configs, dict) or PROOF_CONFIGURATION not in configs:
        raise PlacarError(f"Configuração {PROOF_CONFIGURATION} ausente no projeto")

    proof_type = configs.get(PROOF_CONFIGURATION)
    if not isinstance(proof_type, str) or proof_type.lower() != "release":
        raise PlacarError(f"Configuração {PROOF_CONFIGURATION} não é do tipo release no projeto")

    release_type = configs.get("Release", "release")
    if not isinstance(release_type, str) or release_type.lower() != "release":
        raise PlacarError("Configuração Release não é do tipo release no projeto")

    allowed = load_prova_allowlist(allowlist_path)

    root_settings = project.get("settings")
    app_settings = project["targets"]["Tailterm"].get("settings")

    _check_allowed_differences(
        _base_section(root_settings),
        _config_section(root_settings, "Release"),
        _config_section(root_settings, PROOF_CONFIGURATION),
        allowed,
        "projeto",
    )
    _check_allowed_differences(
        _base_section(app_settings),
        _config_section(app_settings, "Release"),
        _config_section(app_settings, PROOF_CONFIGURATION),
        allowed,
        "alvo Tailterm",
    )

    for section in (
        _base_section(root_settings),
        _config_section(root_settings, PROOF_CONFIGURATION),
        _base_section(app_settings),
        _config_section(app_settings, PROOF_CONFIGURATION),
    ):
        if _contains_forbidden_conditions(section):
            raise PlacarError(
                f"Configuração {PROOF_CONFIGURATION} ativa condições de depuração ou teste"
            )

    return True, None


def configuration_qualifies(
    project: dict,
    configuration: str | None,
    allowlist_path: Path | None = None,
) -> tuple[bool, str | None]:
    """Só a configuração `Prova`, declarada no esquema `TailtermProva`, conta."""
    if not isinstance(configuration, str) or not configuration.strip():
        raise PlacarError("Configuração de build obrigatória para apurar resultados do simulador")
    if configuration != PROOF_CONFIGURATION:
        return False, f"Configuração {configuration} não conta no placar (apenas {PROOF_CONFIGURATION} conta)"
    return check_proof_project(project, allowlist_path=allowlist_path)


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


def _can_start_bare_regex(text: str, pos: int) -> bool:
    j = pos - 1
    while j >= 0 and text[j] in " \t":
        j -= 1
    if j < 0:
        return True
    ch = text[j]
    if ch in REGEX_PRECEDING_CHARS:
        return True
    if ch.isalpha() or ch == "_":
        end = j + 1
        while j >= 0 and (text[j].isalnum() or text[j] == "_"):
            j -= 1
        return text[j + 1:end] in REGEX_PRECEDING_KEYWORDS
    return False


def _consume_bare_regex(text: str, pos: int) -> int | None:
    """Tenta consumir literal regex Swift `/.../` em uma linha; devolve novo índice ou None."""
    n = len(text)
    if pos + 1 >= n or text[pos] != "/" or text[pos + 1] in ("/", "*", " ", "\t", "\n", "\r"):
        return None
    if not _can_start_bare_regex(text, pos):
        return None
    j = pos + 1
    in_class = False
    while j < n and text[j] not in ("\n", "\r"):
        ch = text[j]
        if ch == "\\":
            j += 2
            continue
        if ch == "[" and not in_class:
            in_class = True
        elif ch == "]" and in_class:
            in_class = False
        elif ch == "/" and not in_class:
            return j + 1
        j += 1
    return None


def _strip_swift_comments_and_strings(text: str) -> str:
    """Remove comentários, literais de string (com interpolação) e literais regex Swift."""
    n = len(text)

    def scan(i: int, stop_at_rparen: bool) -> tuple[str, int]:
        out: list[str] = []
        paren_depth = 0
        while i < n:
            ch = text[i]
            if stop_at_rparen:
                if ch == "(":
                    paren_depth += 1
                elif ch == ")":
                    if paren_depth == 0:
                        return "".join(out), i + 1
                    paren_depth -= 1

            # Line comment
            if ch == "/" and i + 1 < n and text[i + 1] == "/":
                i += 2
                while i < n and text[i] != "\n":
                    i += 1
                continue

            # Nested block comment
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

            # Extended regex literal (#/.../#) or raw/regular string literal
            if ch == "#" or ch == '"':
                hashes = 0
                j = i
                while j < n and text[j] == "#":
                    hashes += 1
                    j += 1
                if hashes > 0 and j < n and text[j] == "/":
                    j += 1
                    end_regex = "/" + ("#" * hashes)
                    while j < n:
                        if text.startswith(end_regex, j):
                            j += len(end_regex)
                            break
                        if text[j] == "\n":
                            out.append("\n")
                        j += 1
                    out.append(" ")
                    i = j
                    continue
                if j < n and text[j] == '"':
                    triple = text[j:j + 3] == '"""'
                    delim = '"""' if triple else '"'
                    j += len(delim)
                    end_seq = delim + ("#" * hashes)
                    interp_seq = "\\" + ("#" * hashes) + "("
                    while j < n:
                        if text.startswith(interp_seq, j):
                            inner, j = scan(j + len(interp_seq), stop_at_rparen=True)
                            out.append("\n" * inner.count("\n"))
                            continue
                        if text[j] == "\\" and hashes == 0 and j + 1 < n:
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

            # Bare Swift regex literal (/.../)
            if ch == "/":
                after_regex = _consume_bare_regex(text, i)
                if after_regex is not None:
                    out.append(" ")
                    i = after_regex
                    continue

            out.append(ch)
            i += 1
        return "".join(out), i

    cleaned, _ = scan(0, stop_at_rparen=False)
    return cleaned


def _scan_simple_line(
    line: str,
    block_comment_depth: int,
    multiline_end: str | None,
) -> tuple[str, int, str | None]:
    """Remove comentários e strings de uma linha Swift para a conferência simples."""
    out: list[str] = []
    i = 0
    n = len(line)
    while i < n:
        if multiline_end is not None:
            hashes = len(multiline_end) - 3
            if line.startswith(multiline_end, i):
                bs = 0
                k = i - 1
                while hashes == 0 and k >= 0 and line[k] == "\\":
                    bs += 1
                    k -= 1
                if bs % 2 == 0:
                    i += len(multiline_end)
                    multiline_end = None
                    out.append(" ")
                    continue
            if hashes == 0 and line[i] == "\\" and i + 1 < n:
                i += 2
            else:
                i += 1
            continue

        if block_comment_depth > 0:
            if line[i:i + 2] == "/*":
                block_comment_depth += 1
                i += 2
            elif line[i:i + 2] == "*/":
                block_comment_depth -= 1
                i += 2
                if block_comment_depth == 0:
                    out.append(" ")
            else:
                i += 1
            continue

        if line[i:i + 2] == "//":
            break
        if line[i:i + 2] == "/*":
            block_comment_depth = 1
            i += 2
            continue
        if line[i] in ("#", '"'):
            hashes = 0
            j = i
            while j < n and line[j] == "#":
                hashes += 1
                j += 1
            if j < n and line[j:j + 3] == '"""':
                multiline_end = '"""' + ("#" * hashes)
                i = j + 3
                continue
            if j < n and line[j] == '"':
                end_seq = '"' + ("#" * hashes)
                j += 1
                while j < n:
                    if hashes == 0 and line[j] == "\\" and j + 1 < n:
                        j += 2
                        continue
                    if line.startswith(end_seq, j):
                        j += len(end_seq)
                        break
                    j += 1
                out.append(" ")
                i = j
                continue

        out.append(line[i])
        i += 1

    return "".join(out), block_comment_depth, multiline_end


def _simple_tagged_methods(text: str, valid_ids: set[str] | dict[str, str]) -> set[str]:
    """Busca simples por declarações `Classe/func test…_PNNN` para impedir que sintaxe Swift esconda testes."""
    found: set[str] = set()
    block_comment_depth = 0
    multiline_end: str | None = None
    type_stack: list[tuple[str, int]] = []
    for raw_line in text.splitlines():
        line, block_comment_depth, multiline_end = _scan_simple_line(
            raw_line, block_comment_depth, multiline_end
        )
        stripped = line.lstrip()
        if not stripped:
            continue
        expanded = line.expandtabs(4)
        indent = len(expanded) - len(expanded.lstrip(" "))
        type_match = RAW_TYPE_DECL_RE.match(line)
        if type_match:
            while type_stack and type_stack[-1][1] >= indent:
                type_stack.pop()
            type_stack.append((type_match.group(2), indent))
        elif stripped.startswith("}"):
            while type_stack and type_stack[-1][1] >= indent:
                type_stack.pop()
        current_type = type_stack[-1][0] if type_stack else None
        for match in RAW_FUNC_DECL_RE.finditer(line):
            method_name = match.group(1)
            tags = parse_tags(method_name, valid_ids)
            if tags:
                key = f"{current_type}/{method_name}" if current_type else method_name
                found.add(key)
        code_part = line.rstrip()
        if type_match and "{" in code_part and code_part.endswith("}") and code_part.count("{") == code_part.count("}"):
            type_stack.pop()
    return found


def target_source_files(project_path: Path, project: dict, target_name: str) -> list[Path]:
    """Resolve os arquivos `.swift` de um alvo definido no projeto."""
    target = project["targets"].get(target_name)
    if not isinstance(target, dict):
        raise PlacarError(f"Alvo {target_name} ausente em {project_path}")
    sources = target.get("sources")
    if not isinstance(sources, list):
        raise PlacarError(f"Fontes de {target_name} ausentes em {project_path}")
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
                raise PlacarError(f"Exclusões inválidas em {target_name}")
            excludes = tuple(str(e) for e in raw_excludes)
        else:
            raise PlacarError(f"Entrada de fonte inválida em {target_name}: {entry!r}")
        resolved = base_dir / rel_path
        if resolved.is_file():
            candidates = [resolved] if resolved.suffix == ".swift" else []
        elif resolved.is_dir():
            candidates = sorted(p for p in resolved.rglob("*.swift") if p.is_file())
        else:
            raise PlacarError(f"Caminho de teste não encontrado: {resolved}")
        for candidate in candidates:
            rel_to_entry = candidate.relative_to(resolved).as_posix() if resolved.is_dir() else candidate.name
            if any(rel_to_entry == ex or rel_to_entry.startswith(ex.rstrip("/") + "/") for ex in excludes):
                continue
            if candidate not in seen:
                seen.add(candidate)
                files.append(candidate)
    return sorted(files)


def scan_ui_tests(
    source_files: list[Path],
    valid_ids: set[str] | dict[str, str],
) -> dict[str, tuple[str, ...]]:
    """Encontra todos os testes marcados nos arquivos Swift, conferindo com busca simples."""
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

        expected_methods = _simple_tagged_methods(text, valid_ids)
        cleaned = _strip_swift_comments_and_strings(text)
        depth = 0
        type_stack: list[tuple[str, int]] = []
        pending_type: str | None = None
        found_in_file: set[str] = set()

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
            elif method_name is not None:
                tags = parse_tags(method_name, valid_ids)
                if tags:
                    if not type_stack:
                        raise PlacarError(
                            f"Método marcado fora de uma classe em {path}: {method_name}"
                        )
                    current_class = type_stack[-1][0]
                    if re.search(r"\b(?:private|fileprivate)\b", modifiers or ""):
                        raise PlacarError(
                            f"Método marcado {current_class}/{method_name} não pode ser privado"
                        )
                    key = f"{current_class}/{method_name}"
                    if key in marked:
                        raise PlacarError(f"Método de teste duplicado nos fontes: {key}")
                    marked[key] = tags
                    found_in_file.add(key)

        missing = expected_methods - found_in_file
        if missing:
            raise PlacarError(
                f"Método(s) marcado(s) não capturado(s) pelo analisador em {path}: "
                + ", ".join(sorted(missing))
            )

    return dict(sorted(marked.items()))


def scan_project_tests(
    project_path: Path,
    project: dict,
    valid_ids: set[str] | dict[str, str],
) -> dict[str, tuple[str, ...]]:
    """Varre os alvos de teste do esquema `TailtermProva` e rejeita marcas em outros alvos ou em `skippedTests`."""
    scheme_present = has_proof_scheme(project)
    scheme_targets = proof_scheme_test_targets(project) if scheme_present else []
    skipped_by_target = proof_scheme_skipped_tests(project) if scheme_present else {}

    marked: dict[str, tuple[str, ...]] = {}
    scheme_files: set[Path] = set()
    for target_name in scheme_targets:
        files = target_source_files(project_path, project, target_name)
        scheme_files.update(files)
        found = scan_ui_tests(files, valid_ids)
        skipped_entries = skipped_by_target.get(target_name, set())
        for class_and_method, tags in found.items():
            class_name = class_and_method.split("/", 1)[0]
            if class_and_method in skipped_entries or class_name in skipped_entries:
                raise PlacarError(
                    f"Teste marcado está em skippedTests do esquema {PROOF_SCHEME}: "
                    f"{target_name}/{class_and_method}"
                )
            full_key = f"{target_name}/{class_and_method}"
            if full_key in marked:
                raise PlacarError(f"Método de teste duplicado no esquema {PROOF_SCHEME}: {full_key}")
            marked[full_key] = tags

    all_targets = project.get("targets") or {}
    for target_name, target_cfg in sorted(all_targets.items()):
        if target_name in scheme_targets or not isinstance(target_cfg, dict):
            continue
        if target_cfg.get("type") not in ("bundle.ui-testing", "bundle.unit-test"):
            continue
        files = [f for f in target_source_files(project_path, project, target_name) if f not in scheme_files]
        if not files:
            continue
        outside = scan_ui_tests(files, valid_ids)
        if outside and scheme_present:
            names = ", ".join(f"{target_name}/{k}" for k in sorted(outside))
            raise PlacarError(
                f"Teste marcado no alvo {target_name}, fora do esquema {PROOF_SCHEME}: {names}"
            )

    return dict(sorted(marked.items()))


def _inspect_test_children(node: dict, *, parent_skipped: bool) -> tuple[bool, bool]:
    """Devolve `(houve_falha, houve_pulado)` inspecionando os nós filhos de um `Test Case`."""
    children = node.get("children")
    if children is None:
        return False, False
    if not isinstance(children, list):
        raise PlacarError("Campo 'children' inválido no resultado de testes")
    has_failed = False
    has_skipped = False
    for child in children:
        if not isinstance(child, dict):
            raise PlacarError("Nó filho inválido no resultado de testes")
        node_type = child.get("nodeType")
        if not isinstance(node_type, str) or not node_type:
            raise PlacarError("Campo 'nodeType' ausente ou inválido em nó filho")
        if node_type == "Expected Failure":
            has_failed = True
        elif node_type == "Failure Message":
            if not parent_skipped:
                has_failed = True
        elif node_type in RUN_CHILD_TYPES:
            child_result = child.get("result")
            if child_result == "Passed":
                child_failed, child_skipped = _inspect_test_children(child, parent_skipped=False)
                has_failed = has_failed or child_failed
                has_skipped = has_skipped or child_skipped
            elif child_result == "Skipped":
                has_skipped = True
                child_failed, child_skipped = _inspect_test_children(child, parent_skipped=True)
                has_failed = has_failed or child_failed
                has_skipped = has_skipped or child_skipped
            else:
                has_failed = True
            continue
        child_failed, child_skipped = _inspect_test_children(child, parent_skipped=parent_skipped)
        has_failed = has_failed or child_failed
        has_skipped = has_skipped or child_skipped
    return has_failed, has_skipped


def _classify_test_case(node: dict, result: str) -> tuple[bool, bool]:
    """Devolve `(passed, failed)` para um `Test Case` (pulado devolve `(False, False)`)."""
    child_failed, child_skipped = _inspect_test_children(node, parent_skipped=(result == "Skipped"))
    failed = result in ("Failed", "Expected Failure", "Unknown") or child_failed
    if failed:
        return False, True
    if result == "Skipped" or child_skipped:
        return False, False
    return result == "Passed", False


def _validate_devices(devices: object, expected_family: str | None, source_label: str) -> None:
    if expected_family not in ("iPhone", "iPad"):
        if devices is not None and not isinstance(devices, list):
            raise PlacarError(f"Campo 'devices' inválido em {source_label}")
        return
    if not isinstance(devices, list) or not devices:
        raise PlacarError(
            f"Campo 'devices' ausente ou vazio em {source_label}; esperado {expected_family}"
        )
    opposite = "iPad" if expected_family == "iPhone" else "iPhone"
    for entry in devices:
        if not isinstance(entry, dict):
            raise PlacarError(f"Entrada de aparelho inválida em {source_label}")
        model_name = entry.get("modelName")
        if not isinstance(model_name, str) or not model_name.strip():
            raise PlacarError(
                f"Campo 'modelName' ausente ou inválido em {source_label}; esperado {expected_family}"
            )
        model_lower = model_name.lower()
        has_expected = expected_family.lower() in model_lower
        has_opposite = opposite.lower() in model_lower
        if not has_expected or has_opposite:
            raise PlacarError(
                f"Resultado de {source_label} não corresponde à família esperada {expected_family}"
            )


def load_result_metadata(path: Path, expected_family: str) -> dict[str, str]:
    """Lê e valida os metadados de execução (commit, execucao, aparelho) de um resultado."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PlacarError(f"Metadados ilegíveis em {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise PlacarError(f"Metadados inválidos em {path}")
    commit = data.get("commit")
    if not isinstance(commit, str) or not COMMIT_PATTERN.fullmatch(commit):
        raise PlacarError(f"Commit ausente ou inválido em {path}: {commit!r}")
    aparelho = data.get("aparelho")
    if aparelho != expected_family:
        raise PlacarError(
            f"Metadados em {path} são do aparelho {aparelho!r}, esperado {expected_family!r}"
        )
    execucao = data.get("execucao")
    if execucao is not None and (not isinstance(execucao, str) or not execucao.strip()):
        raise PlacarError(f"Número de execução inválido em {path}: {execucao!r}")
    result = {"commit": commit, "aparelho": aparelho}
    if execucao is not None:
        result["execucao"] = execucao.strip()
    return result


def parse_xcresult_tests(
    path: Path,
    valid_ids: set[str] | dict[str, str],
    expected_family: str | None = None,
    allowed_targets: set[str] | list[str] | None = None,
) -> dict[str, TestOutcome]:
    """Lê e valida o JSON de `xcresulttool get test-results tests` para um aparelho."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PlacarError(f"Resultado ilegível em {path}: {exc}") from exc
    if not isinstance(data, dict) or not isinstance(data.get("testNodes"), list):
        raise PlacarError(f"JSON de resultado sem 'testNodes' válido em {path}")

    _validate_devices(data.get("devices"), expected_family, str(path))

    allowed_set = set(allowed_targets) if allowed_targets is not None else None
    outcomes: dict[str, TestOutcome] = {}

    def walk(
        nodes: list,
        bundle_type: str | None,
        bundle_name: str | None,
        suite_name: str | None,
    ) -> None:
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

            next_bundle_type = bundle_type
            next_bundle_name = bundle_name
            next_suite = suite_name
            if node_type in ("UI test bundle", "Unit test bundle"):
                next_bundle_type = node_type
                next_bundle_name = name[:-7] if name.endswith(".xctest") else name
                next_suite = None
            elif node_type == "Test Suite":
                next_suite = name

            if node_type == "Test Case":
                result = node.get("result")
                if not isinstance(result, str) or result not in VALID_TEST_RESULTS:
                    raise PlacarError(
                        f"Status de teste ilegível para {name!r} em {path}: {result!r}"
                    )
                passed, failed = _classify_test_case(node, result)
                method_name = name[:-2] if name.endswith("()") else name
                tags = parse_tags(method_name, valid_ids)
                if tags:
                    if next_bundle_type != "UI test bundle" or not next_bundle_name:
                        raise PlacarError(
                            f"Teste marcado fora de um alvo de interface em {path}: {name!r}"
                        )
                    if allowed_set is not None and next_bundle_name not in allowed_set:
                        raise PlacarError(
                            f"Teste marcado no alvo {next_bundle_name}, fora do esquema "
                            f"{PROOF_SCHEME}, em {path}: {name!r}"
                        )
                    derived_suite = next_suite
                    node_id = node.get("nodeIdentifier")
                    if node_id is not None and not isinstance(node_id, str):
                        raise PlacarError(f"Campo 'nodeIdentifier' inválido em {path}")
                    if not derived_suite and isinstance(node_id, str) and "/" in node_id:
                        derived_suite = node_id.split("/", 1)[0]
                    if not derived_suite:
                        raise PlacarError(f"Teste de tela sem suíte em {path}: {name!r}")
                    key = f"{next_bundle_name}/{derived_suite}/{method_name}"
                    if key in outcomes:
                        outcomes[key] = TestOutcome(
                            tags=tags,
                            passed=outcomes[key].passed and passed,
                            failed=outcomes[key].failed or failed,
                        )
                    else:
                        outcomes[key] = TestOutcome(tags=tags, passed=passed, failed=failed)
                continue

            if children:
                walk(children, next_bundle_type, next_bundle_name, next_suite)

    walk(data["testNodes"], bundle_type=None, bundle_name=None, suite_name=None)
    return outcomes


def verify_result_commits(
    expected_commit: str | None,
    iphone_commit: str | None,
    ipad_commit: str | None,
) -> str | None:
    """Garante que os resultados de iPhone e iPad pertencem ao mesmo commit."""
    for label, sha in (("esperado", expected_commit), ("iPhone", iphone_commit), ("iPad", ipad_commit)):
        if sha is not None and not COMMIT_PATTERN.fullmatch(sha):
            raise PlacarError(f"Commit inválido ({label}): {sha!r}")
    if iphone_commit and ipad_commit and iphone_commit != ipad_commit:
        raise PlacarError(
            f"Resultados de iPhone ({iphone_commit}) e iPad ({ipad_commit}) pertencem a commits diferentes"
        )
    resolved = expected_commit or iphone_commit or ipad_commit
    if expected_commit:
        if iphone_commit and iphone_commit != expected_commit:
            raise PlacarError(
                f"Resultado do iPhone ({iphone_commit}) difere do commit esperado ({expected_commit})"
            )
        if ipad_commit and ipad_commit != expected_commit:
            raise PlacarError(
                f"Resultado do iPad ({ipad_commit}) difere do commit esperado ({expected_commit})"
            )
    return resolved


def compute_score(
    catalog: dict[str, str],
    project: dict,
    configuration: str | None,
    iphone_results: dict[str, TestOutcome] | None,
    ipad_results: dict[str, TestOutcome] | None,
    provas: list[dict[str, str]],
    source_marked: dict[str, tuple[str, ...]] | None = None,
    skip_reason: str | None = None,
    allowlist_path: Path | None = None,
    commit: str | None = None,
    execucao: str | None = None,
    alternativas: list[dict[str, str]] | None = None,
) -> dict:
    """Apura o placar por coluna a partir dos resultados validados."""
    device_families: dict[str, set[str]] = {}
    for entry in provas:
        device_families.setdefault(entry["id"], set()).add(entry["familia"])

    device_both_ids = sorted(
        func_id for func_id, fams in device_families.items() if fams == {"iPhone", "iPad"}
    )
    device_partial = {
        func_id: next(iter(fams))
        for func_id, fams in sorted(device_families.items())
        if len(fams) == 1
    }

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

    if iphone_results is None and ipad_results is None:
        config_counts = False
        motivo = skip_reason
    else:
        config_counts, motivo = configuration_qualifies(
            project,
            configuration,
            allowlist_path=allowlist_path,
        )

    sim_ids: list[str] = []
    portadas_ids: list[str] = []
    for func_id in sorted(catalog):
        required = tests_by_id.get(func_id)
        if config_counts and required:
            sim_iphone = all(key in iphone_map and iphone_map[key].passed for key in required)
            sim_ipad = all(key in ipad_map and ipad_map[key].passed for key in required)
        else:
            sim_iphone = False
            sim_ipad = False

        failed_iphone = bool(required) and any(
            key in iphone_map and iphone_map[key].failed for key in required
        )
        failed_ipad = bool(required) and any(
            key in ipad_map and ipad_map[key].failed for key in required
        )

        if sim_iphone and sim_ipad:
            sim_ids.append(func_id)

        fams = device_families.get(func_id, set())
        proven_iphone = sim_iphone or ("iPhone" in fams and not failed_iphone)
        proven_ipad = sim_ipad or ("iPad" in fams and not failed_ipad)
        if proven_iphone and proven_ipad:
            portadas_ids.append(func_id)

    marked_keys = sorted(all_marked_keys)
    sorted_alts = sorted(alternativas or [], key=lambda item: item["id"])

    return {
        "total_funcoes": len(catalog),
        "commit": commit,
        "execucao": execucao,
        "esquema": PROOF_SCHEME,
        "configuracao": configuration,
        "simulador_elegivel": config_counts,
        "motivo_simulador": motivo,
        "simulador": {
            "total": len(sim_ids),
            "ids": sim_ids,
        },
        "aparelho_fisico": {
            "total": len(device_both_ids),
            "ids": device_both_ids,
            "parciais": device_partial,
        },
        "portadas": {
            "total": len(portadas_ids),
            "ids": portadas_ids,
        },
        "alternativas": {
            "total": len(sorted_alts),
            "ids": [item["id"] for item in sorted_alts],
            "itens": sorted_alts,
        },
        "testes_marcados": marked_keys,
    }


def format_markdown(report: dict, catalog: dict[str, str]) -> str:
    """Formata o resumo em Markdown para `GITHUB_STEP_SUMMARY`."""
    total = report["total_funcoes"]

    def fmt_ids(ids: list[str]) -> str:
        return ", ".join(ids) if ids else "—"

    phys = report["aparelho_fisico"]
    phys_parciais: dict[str, str] = phys.get("parciais") or {}
    phys_parts: list[str] = []
    if phys["ids"]:
        phys_parts.append(", ".join(f"{fid} (iPhone e iPad)" for fid in phys["ids"]))
    if phys_parciais:
        phys_parts.append(
            "parcial: " + ", ".join(f"{fid} ({fam})" for fid, fam in sorted(phys_parciais.items()))
        )
    phys_cell = "; ".join(phys_parts) if phys_parts else "—"

    lines = ["### Placar iOS (iPhone e iPad)", ""]

    meta_parts = []
    if report.get("commit"):
        meta_parts.append(f"Commit: `{report['commit']}`")
    if report.get("execucao"):
        meta_parts.append(f"Execução: `{report['execucao']}`")
    if meta_parts:
        lines.extend([" · ".join(meta_parts), ""])

    lines.extend([
        "| Coluna | Total | Funções |",
        "|---|---:|---|",
        f"| Simulador (iPhone e iPad) | {report['simulador']['total']} / {total} | {fmt_ids(report['simulador']['ids'])} |",
        f"| Aparelho físico | {phys['total']} / {total} | {phys_cell} |",
        f"| Portadas (iPhone e iPad) | {report['portadas']['total']} / {total} | {fmt_ids(report['portadas']['ids'])} |",
    ])

    if report["motivo_simulador"]:
        lines.extend(["", report["motivo_simulador"] + "."])
    elif report["configuracao"]:
        lines.extend([
            "",
            f"Build do simulador: esquema `{report['esquema']}`, configuração `{report['configuracao']}` "
            f"({len(report['testes_marcados'])} teste(s) marcado(s)).",
        ])

    sim_set = set(report["simulador"]["ids"])
    phys_full_set = set(phys["ids"])
    portadas_set = set(report["portadas"]["ids"])
    alts = report.get("alternativas") or {"total": 0, "ids": [], "itens": []}
    alt_set = set(alts.get("ids") or [])

    proven_ids = sorted(sim_set | phys_full_set | set(phys_parciais.keys()) | portadas_set)
    if proven_ids:
        lines.extend(["", "#### Funções com prova", ""])
        for func_id in proven_ids:
            cols = []
            if func_id in sim_set:
                cols.append("simulador (iPhone e iPad)")
            elif func_id in portadas_set and func_id in phys_parciais:
                other = "iPad" if phys_parciais[func_id] == "iPhone" else "iPhone"
                cols.append(f"simulador ({other})")
            if func_id in phys_full_set:
                cols.append("aparelho físico (iPhone e iPad)")
            elif func_id in phys_parciais:
                cols.append(f"aparelho físico ({phys_parciais[func_id]})")
            if func_id in alt_set:
                cols.append("alternativa aceita")
            lines.append(f"- `{func_id}` — {catalog[func_id]} ({', '.join(cols)})")

    alt_items = alts.get("itens") or []
    if alt_items:
        lines.extend([
            "",
            f"#### Alternativas aceitas ({len(alt_items)})",
            "",
            "Alternativa aceita não dispensa prova; o teste marcado ou registro em aparelho prova a alternativa.",
            "",
        ])
        for item in alt_items:
            func_id = item["id"]
            lines.append(
                f"- `{func_id}` — {catalog[func_id]} (`{item['data']}`): {item['alternativa']}"
            )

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
    paridade_path = Path(args.paridade)
    project_path = Path(args.project)
    repo_root = Path(args.repo_root) if args.repo_root else _resolve_repo_root(project_path)
    allowlist_path = Path(args.allowlist) if args.allowlist else None

    catalog = load_paridade(paridade_path)
    provas = load_provas(
        Path(args.provas) if args.provas else None,
        catalog,
        repo_root=repo_root,
    )
    alternativas = load_alternativas(
        Path(args.alternativas) if args.alternativas else None,
        catalog,
    )
    project = load_project(project_path)
    proof_ok, proof_reason = check_proof_project(project, allowlist_path=allowlist_path)
    marked = scan_project_tests(project_path, project, catalog)

    commit = args.commit or os.environ.get("GITHUB_SHA") or _resolve_head_commit(repo_root)
    execucao = args.execucao or os.environ.get("GITHUB_RUN_ID")

    if not proof_ok:
        run_mac = False
        reason = f"{proof_reason}; nenhum Mac foi solicitado"
    elif not marked:
        run_mac = False
        reason = "Nenhum teste de tela marcado com P-NNN; nenhum Mac foi solicitado"
    else:
        run_mac = True
        reason = None

    only_testing = list(marked.keys())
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
            allowlist_path=allowlist_path,
            commit=commit,
            execucao=execucao,
            alternativas=alternativas,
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
    if not args.iphone_meta or not args.ipad_meta:
        raise PlacarError(
            "Metadados de execução obrigatórios (--iphone-meta e --ipad-meta) para comparar os commits"
        )
    if args.iphone and args.ipad and Path(args.iphone).resolve() == Path(args.ipad).resolve():
        raise PlacarError("Os caminhos de iPhone e iPad apontam para o mesmo arquivo")

    project_path = Path(args.project)
    repo_root = Path(args.repo_root) if args.repo_root else _resolve_repo_root(project_path)
    allowlist_path = Path(args.allowlist) if args.allowlist else None

    catalog = load_paridade(Path(args.paridade))
    provas = load_provas(
        Path(args.provas) if args.provas else None,
        catalog,
        repo_root=repo_root,
    )
    alternativas = load_alternativas(
        Path(args.alternativas) if args.alternativas else None,
        catalog,
    )
    project = load_project(project_path)

    allowed_targets: set[str] | None = None
    if has_proof_scheme(project):
        allowed_targets = set(proof_scheme_test_targets(project))

    source_marked: dict[str, tuple[str, ...]] | None = None
    if args.scan_project_tests:
        source_marked = scan_project_tests(project_path, project, catalog)

    iphone_meta = load_result_metadata(Path(args.iphone_meta), "iPhone")
    ipad_meta = load_result_metadata(Path(args.ipad_meta), "iPad")

    expected_commit = args.commit or os.environ.get("GITHUB_SHA")
    commit = verify_result_commits(
        expected_commit,
        iphone_meta["commit"],
        ipad_meta["commit"],
    )
    if commit is None:
        commit = _resolve_head_commit(repo_root)

    execucao = (
        args.execucao
        or os.environ.get("GITHUB_RUN_ID")
        or iphone_meta.get("execucao")
        or ipad_meta.get("execucao")
    )

    iphone_results = (
        parse_xcresult_tests(
            Path(args.iphone),
            catalog,
            expected_family="iPhone",
            allowed_targets=allowed_targets,
        )
        if args.iphone
        else None
    )
    ipad_results = (
        parse_xcresult_tests(
            Path(args.ipad),
            catalog,
            expected_family="iPad",
            allowed_targets=allowed_targets,
        )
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
        allowlist_path=allowlist_path,
        commit=commit,
        execucao=execucao,
        alternativas=alternativas,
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
    p_plan.add_argument("--allowlist", help="Caminho opcional para prova-settings.tsv")
    p_plan.add_argument("--provas", help="Caminho opcional para ios/provas-aparelho.json")
    p_plan.add_argument("--alternativas", help="Caminho opcional para ios/alternativas.json")
    p_plan.add_argument("--repo-root", help="Raiz do repositório Git para validar commits")
    p_plan.add_argument("--commit", help="SHA do commit em execução")
    p_plan.add_argument("--execucao", help="Número da execução no CI")
    p_plan.add_argument("--json-out", help="Arquivo de saída JSON quando não aciona o Mac")
    p_plan.add_argument("--summary-out", help="Arquivo de saída Markdown (padrão: GITHUB_STEP_SUMMARY)")
    p_plan.add_argument("--tests-out", help="Arquivo de saída com a lista de testes para -only-testing")
    p_plan.add_argument("--github-output", help="Arquivo GITHUB_OUTPUT para exportar variáveis")

    p_score = sub.add_parser("score", help="Apura o placar a partir dos resultados por aparelho.")
    p_score.add_argument("--paridade", required=True, help="Caminho para ios/paridade.json")
    p_score.add_argument("--project", required=True, help="Caminho para ios/project.yml")
    p_score.add_argument("--allowlist", help="Caminho opcional para prova-settings.tsv")
    p_score.add_argument("--configuration", required=True, help="Configuração do build executada")
    p_score.add_argument("--iphone", help="JSON do xcresulttool para iPhone")
    p_score.add_argument("--ipad", help="JSON do xcresulttool para iPad")
    p_score.add_argument("--iphone-meta", help="Metadados de commit/execução do resultado do iPhone")
    p_score.add_argument("--ipad-meta", help="Metadados de commit/execução do resultado do iPad")
    p_score.add_argument("--commit", help="SHA do commit em execução")
    p_score.add_argument("--execucao", help="Número da execução no CI")
    p_score.add_argument("--provas", help="Caminho opcional para ios/provas-aparelho.json")
    p_score.add_argument("--alternativas", help="Caminho opcional para ios/alternativas.json")
    p_score.add_argument("--repo-root", help="Raiz do repositório Git para validar commits")
    p_score.add_argument(
        "--scan-project-tests",
        action="store_true",
        help="Inclui todos os métodos marcados nos alvos do esquema TailtermProva como obrigatórios",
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
