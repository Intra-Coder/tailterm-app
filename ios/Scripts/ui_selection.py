"""Restrict a draft to changed UI test classes. Every uncertainty runs the full scheme."""
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
UI = ROOT / "ios/UITests"
CLASS = re.compile(r"\bclass\s+(\w+)\s*:\s*XCTestCase\b")
TEXT = {str(path.relative_to(ROOT)): path.read_text() for path in UI.rglob("*.swift")}
SOURCES = {path: CLASS.findall(text) for path, text in TEXT.items()}
ALL = sorted({name for names in SOURCES.values() for name in names})
# The only lines that shares_code() accepts outside braces.
TEST_CLASS = re.compile(r"(?:@MainActor )?final class (\w+): XCTestCase\b[\w, @]*\{\}?")
LOCAL = re.compile(r"(?:@\w+ )*(?:file)?private (?:(?:static|lazy|final|weak) )*"
                   r"(?:class|struct|enum|actor|protocol|extension|func|var|let|typealias) \w+")
# Even inside braces, these can reach other files.
WIDER = re.compile(r"\b(?:class|extension)\b|\b(?:internal|package|public|open)(?:\s+\w|$)")
DECLARATION = re.compile(r";|\b(?:class|struct|enum|actor|protocol|extension|func|var|let|typealias)\b")
MARKER = re.compile(r'"tailterm-([\w-]+)-"|"([\w-]+)-start"|\bclip:(?:\s*String\s*=)?\s*"([\w-]+)"')
# What the full suite records on each family. The tests themselves say which class marks each clip.
RECORDINGS = {
    "iPhone": ("add", "connect", "files", "files-retry", "session", "reset", "unmark", "remove"),
    "iPad": ("navigation", "keys", "seeds", "connect", "files", "files-retry", "session", "windows", "taken"),
}


def shares_code(path, text=None):
    """False only when we can tell that other test files use nothing from this one.

    This is not a Swift parser. It knows the plain layout of this folder: final test classes and private
    declarations at the margin, their contents indented. Anything else counts as shared.
    """
    if text is None:
        text = TEXT[path]
    if re.search(r'/\*|#"', text):
        return True  # block comments and raw strings could hide a declaration
    names, depth, quoted = [], 0, False
    for line in map(str.rstrip, text.splitlines()):
        if not line or line.lstrip().startswith("//"):
            continue  # prose such as "the last class to run"
        if quoted and not line.lstrip().startswith('"""'):
            continue  # the text of a long string
        if '"""' in line:
            if line.count('"""') > 1 or not quoted and (not line.endswith('"""') or "//" in line):
                return True
            quoted = not quoted
            line = line.replace('"""', '""')
        # Without the text of strings and comments, only real braces are left.
        code = re.sub(r'"(?:\\.|[^"\\])*"|//.*', "", line)
        before, depths = depth, [depth]
        for brace in re.findall("[{}]", code):
            depths.append(depths[-1] + (1 if brace == "{" else -1))
        depth = depths[-1]
        rest = LOCAL.sub("", line, count=1)
        if before:
            # Only a brace alone at the margin may close what began there.
            if line != "}" and (WIDER.search(rest) or min(depths) < 1 or not line.startswith("    ")):
                return True
        elif found := TEST_CLASS.fullmatch(line):
            names.append(found[1])
        elif not re.fullmatch(r"import \w+", line) and (not LOCAL.match(line) or DECLARATION.search(rest)):
            return True
    return quoted or depth != 0 or names != CLASS.findall(text)


def marked(text):
    """Clips a test file marks. Write each name as a literal, in one of these forms:

    mark("add-start")                  the whole marker
    "tailterm-navigation-" + phase     the prefix of every marker in the class
    clip: "files-retry"                an argument or default (clip: String = "files")
    """
    return {name for groups in MARKER.findall(text) for name in groups if name}


def owners(clip):
    return [path for path, text in TEXT.items() if clip in marked(text)]


def clips(classes, family):
    if classes == ALL:
        return list(RECORDINGS[family])
    return [clip for clip in RECORDINGS[family]
            if any(set(SOURCES[path]) & set(classes) for path in owners(clip))]


def changed():
    base, head = os.environ.get("UI_BASE", ""), os.environ.get("UI_HEAD", "")
    if not all(re.fullmatch(r"[a-f0-9]{40}", sha) for sha in (base, head)):
        raise ValueError("Missing PR revisions")
    diff = subprocess.check_output(
        ["git", "diff", "--no-renames", "--name-only", "-z", f"{base}...{head}", "--", "ios/UITests"],
        cwd=ROOT, timeout=30,
    )
    return diff.decode().split("\0")[:-1]


def select(event, draft, paths):
    if event != "pull_request" or draft != "true":
        return ALL
    result = set()
    try:
        for path in paths():
            # A support file, deletion or a class we cannot identify affects the whole scheme.
            names = SOURCES.get(path)
            if not names or shares_code(path):
                return ALL
            result.update(names)
        # Without exactly one owner per clip we cannot tell which recordings to expect.
        if result and any(len(owners(clip)) != 1 for known in RECORDINGS.values() for clip in known):
            return ALL
    except (OSError, ValueError, subprocess.SubprocessError):
        return ALL
    return sorted(result)


def arguments(classes):
    if classes == ALL:
        return []
    return ["-only-testing:TailtermTests"] + ["-only-testing:TailtermUITests/" + name for name in classes]


def summary(classes):
    if classes == ALL:
        return "### iOS · suíte completa"
    omitted = sorted(set(ALL) - set(classes))
    return ("### iOS · seleção parcial em rascunho\n\n"
            "Release e todos os testes hospedados. Classes de interface em ambos os simuladores\n\n"
            + (", ".join(classes) or "Nenhuma") + "\n\nFicaram de fora\n\n" + ", ".join(omitted)
            + "\n\nA prova final exige a suíte completa ao marcar o PR como pronto.")


if __name__ == "__main__":
    classes = select(os.environ.get("GITHUB_EVENT_NAME"), os.environ.get("UI_DRAFT"), changed)
    report = summary(classes)
    print(report)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
            print(report, file=out)
    output = Path(sys.argv[1])
    output.write_text("all" if classes == ALL else ",".join(classes))
    output.with_name("ui-arguments").write_text("".join(arg + "\n" for arg in arguments(classes)))
    for family in RECORDINGS:
        output.with_name("ui-clips-" + family).write_text(",".join(clips(classes, family)))
