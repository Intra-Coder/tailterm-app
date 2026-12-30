"""Write estados.md from the table that SessionTableTests checks cell by cell. --check only compares."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[2]
source = (root / "ios/AppTests/SessionTableTests.swift").read_text()
page = root / "contracts/App/estados.md"


def names(kind):
    body = source.split(f"private enum {kind}:", 1)[1].split("\n    var ", 1)[0].split("\n}", 1)[0]
    return re.findall(r"(\w+) = \"([^\"]+)\"", body)


states, events = names("State"), names("Event")
over = re.search(r"var isOver: Bool \{ \[(.*?)\]", source)[1]
over = {item.strip(" .") for item in over.split(",")}
text = source.split('static let text = """\n', 1)[1].split('\n    """', 1)[0]
cells = dict(line.strip().split("\t", 1) for line in text.splitlines() if line.strip())


def reason(state, event):
    if event in ("reconnect", "close") and state not in over:
        return "Impossível: só aparece no painel do fim"
    if event in ("output", "drop", "disconnect", "zero") and state in over:
        return "Impossível: a conexão já acabou"
    if event == "refuse" and state != "question":
        return "Impossível: não há pergunta"
    if event in ("own", "goesOn") and state != "place":
        return "Impossível: nenhum texto é esperado"
    if event == "focus" and state == "question":
        return "Impossível: só a pergunta toma o foco, e o app não conta isso como perda"
    if state == "away" and event in ("key", "paste", "symbol", "arrives", "fails", "expires", "focus", "away", "window", "disconnect"):
        return "Impossível: ninguém toca num app que está fora"
    return None


head = (root / "contracts/App/estados-abertura.md").read_text()
out = [head.rstrip(), ""]
used = set()
for state, title in states:
    out += [f"## {title}", "", "| O que acontece | Sai na hora | Sai depois | É descartado | A tela mostra | O VoiceOver fala |",
            "| --- | --- | --- | --- | --- | --- |"]
    for event, name in events:
        key = f"{title} · {name}"
        why = reason(state, event)
        if (why is None) != (key in cells):
            raise SystemExit(f"{key}: no line in the table, or a line that cannot be")
        used.add(key)
        out.append(f"| {name} | {cells[key]} |" if why is None else f"| {name} | {why} | | | | |")
    out.append("")
if set(cells) - used:
    raise SystemExit(f"Unknown: {set(cells) - used}")
result = "\n".join(out)
if "--check" in sys.argv:
    if not page.exists() or page.read_text() != result:
        raise SystemExit("estados.md is not the table of SessionTableTests. Run contracts/App/estados.py")
else:
    page.write_text(result)
