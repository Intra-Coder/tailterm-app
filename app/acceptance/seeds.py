"""Seed settings acceptance on a disposable Android emulator.

Requires adb, Python 3 and the trial APK. Pass a directory outside the repository
for the screenshots. The script resets the trial app and changes emulator settings.
"""
import argparse
import json
import re
import subprocess
import time
import xml.etree.ElementTree as ET
from pathlib import Path

PACKAGE = "tech.intrador.tailterm.teste"
ACTIVITY = f"{PACKAGE}/tech.intrador.tailterm.MainActivity"
NOTICE = "Nenhuma máquina de consulta configurada."
CONFIGURE = "Configurar máquinas de consulta"
SAVE = "Salvar"
SEARCHING = "Buscando a lista de máquinas…"


def adb(*args, data=None):
    return subprocess.run(
        ["adb", "-e", *args], input=data, capture_output=True, check=True, timeout=20,
    ).stdout


def shell(*args):
    return adb("shell", *args).decode().strip()


def start():
    shell("am", "start", "-W", "-n", ACTIVITY)


def stop():
    shell("am", "force-stop", PACKAGE)


def reset():
    assert shell("pm", "clear", PACKAGE) == "Success"


def matching(node, text):
    return text in (node.get("text"), node.get("content-desc"))


def screen(predicate):
    deadline = time.monotonic() + 35
    while time.monotonic() < deadline:
        try:
            dump = shell("uiautomator", "dump", "/dev/tty")
        except subprocess.CalledProcessError:
            continue
        start_xml = dump.find("<?xml")
        end_xml = dump.find("</hierarchy>")
        if start_xml != -1 and end_xml != -1:
            nodes = list(ET.fromstring(dump[start_xml:end_xml + len("</hierarchy>")]).iter("node"))
            if predicate(nodes):
                return nodes
    raise AssertionError("Expected screen state did not appear")


def has(nodes, text):
    return any(matching(node, text) for node in nodes)


def require(text):
    return screen(lambda nodes: has(nodes, text))


def tap(node):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.attrib["bounds"]))
    shell("input", "tap", str((x1 + x2) // 2), str((y1 + y2) // 2))


def press(text, last=False):
    candidates = [node for node in require(text) if matching(node, text)]
    tap(candidates[-1] if last else candidates[0])


def editables(nodes):
    return [node for node in nodes if node.get("class") == "android.widget.EditText"]


def field(index):
    nodes = screen(lambda nodes: len(editables(nodes)) > index)
    return editables(nodes)[index]


def assert_unconfigured():
    nodes = require(NOTICE)
    assert has(nodes, CONFIGURE)
    assert not has(nodes, SEARCHING)
    assert not has(nodes, "Tentar de novo")
    return nodes


def varint(number):
    encoded = bytearray()
    while number > 127:
        encoded.append((number & 127) | 128)
        number >>= 7
    return bytes(encoded) + bytes([number])


def wire(field_number, value):
    if isinstance(value, int):
        return varint(field_number * 8) + varint(value)
    payload = value.encode() if isinstance(value, str) else value
    return varint(field_number * 8 + 2) + varint(len(payload)) + payload


def preferences(name, entries):
    # AndroidX Preferences DataStore maps a key to a typed value in each entry.
    payload = b"".join(wire(1, wire(1, key) + wire(2, wire(tag, value))) for key, tag, value in entries)
    private_file(name, payload)


def private_file(name, payload):
    shell("run-as", PACKAGE, "mkdir", "-p", "files/datastore")
    adb("exec-in", "run-as", PACKAGE, "sh", "-c",
        f"'cat > files/datastore/{name}.preferences_pb'", data=payload)


def screenshot(output, name):
    (output / f"{name}.png").write_bytes(adb("exec-out", "screencap", "-p"))


def verify_settings_round_trip():
    reset()
    start()
    assert_unconfigured()
    press(CONFIGURE, last=True)
    screen(lambda nodes: any(node.get("focused") == "true" and
                             node.get("class") == "android.widget.EditText" for node in nodes))
    press("Voltar")
    assert_unconfigured()

    press(CONFIGURE, last=True)
    field(0)
    shell("input", "text", "servidor.exemplo")
    press(SAVE)
    require("Digite o nome curto no MagicDNS, sem o domínio da tailnet.")
    press("Voltar")
    press("Descartar")
    assert_unconfigured()

    press(CONFIGURE, last=True)
    tap(field(0))
    shell("input", "text", "cedar")
    press(SAVE)
    nodes = require("Informe o usuário de login para salvar a lista.")
    tap(editables(nodes)[-1])
    shell("input", "text", "tester")
    press(SAVE)
    screen(lambda nodes: not has(nodes, SAVE) and has(nodes, CONFIGURE) and not has(nodes, NOTICE))
    press(CONFIGURE)
    require("1. cedar")
    require("tester")

    reset()
    preferences("seeds", [("order", 5, "acorn\npine\nelm")])
    start()
    press(CONFIGURE)
    for position, name in enumerate(("acorn", "pine", "elm"), 1):
        require(f"{position}. {name}")
    assert not has(require(SAVE), "tester")

    reset()
    private_file("seeds", b"\xff")
    start()
    nodes = require("Não foi possível acessar as configurações. Tente novamente.")
    assert has(nodes, "Tentar de novo") and not has(nodes, NOTICE)


def capture_states(output):
    for mode in ("no", "yes"):
        shell("cmd", "uimode", "night", mode)
        for font_scale in ("1.0", "2.0"):
            shell("settings", "put", "system", "font_scale", font_scale)
            suffix = f"{'escuro' if mode == 'yes' else 'claro'}-{font_scale}"
            for scenario in ("vazio", "manual", "cache"):
                reset()
                if scenario != "vazio":
                    preferences("seeds", [("order", 5, "")])
                if scenario == "manual":
                    preferences("manual_machines", [("names", 5, "homelab")])
                    preferences("machine_options", [("login/homelab", 5, "tester")])
                    preferences("recent_machines", [("names", 5, "homelab")])
                if scenario == "cache":
                    machines = json.dumps([{"address": "cedar", "online": True}])
                    preferences("machine_cache", [
                        ("machines", 5, machines), ("source_seed", 5, "acorn"),
                        ("source_updated_at", 4, int(time.time() * 1000)),
                    ])
                start()
                nodes = assert_unconfigured()
                if scenario == "manual":
                    assert has(nodes, "homelab")
                if scenario == "cache":
                    assert any("Lista obtida de acorn" in node.get("content-desc", "") or
                               "Lista obtida de acorn" in node.get("text", "") for node in nodes)
                    assert has(nodes, "cedar")
                screenshot(output, f"maquinas-{scenario}-{suffix}")
                if scenario == "vazio":
                    shell("input", "swipe", "180", "300", "180", "640", "500")
                    assert_unconfigured()
                    shell("input", "keyevent", "KEYCODE_HOME")
                    start()
                    assert_unconfigured()
                    press(CONFIGURE, last=True)
                    require("Ex.: servidor")
                    screenshot(output, f"campo-seeds-{suffix}")
                stop()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifacts", type=Path)
    args = parser.parse_args()
    assert shell("getprop", "ro.kernel.qemu") == "1"
    assert shell("pm", "path", PACKAGE).startswith("package:")
    args.artifacts.mkdir(parents=True, exist_ok=True)
    shell("settings", "put", "system", "font_scale", "1.0")
    verify_settings_round_trip()
    capture_states(args.artifacts)


if __name__ == "__main__":
    main()
