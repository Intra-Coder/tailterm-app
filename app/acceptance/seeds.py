"""Seed settings acceptance on a disposable Android emulator.

Requires adb, Python 3 and the trial APK. Pass a directory outside the repository
for the screenshots and recording. The script resets the trial app and changes emulator settings.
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
SHARED_LOGIN = "Também vale para as máquinas sem usuário próprio."
LOGIN_REQUIRED = "Informe o usuário de login."
OLD_EXPLANATION = "Configure uma para ver aqui as máquinas da sua tailnet."
RECONNECT = "Reconectar"
MACHINES = "Máquinas"
CLOSE_FILES = "Fechar arquivos"
MACHINE_OPTIONS = "Opções de homelab"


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
    return any(text in node.get(attribute, "") for attribute in ("text", "content-desc"))


def screen(predicate, expected="the next screen state"):
    deadline = time.monotonic() + 30
    nodes = []
    while time.monotonic() < deadline:
        try:
            dump = shell(
                "rm -f /sdcard/tailterm-ui.xml; "
                "uiautomator dump /sdcard/tailterm-ui.xml >/dev/null && cat /sdcard/tailterm-ui.xml"
            )
            tree = ET.fromstring(dump)
        except (subprocess.CalledProcessError, ET.ParseError):
            continue
        nodes = [node for node in tree.iter("node") if node.get("package") == PACKAGE]
        if predicate(nodes):
            return nodes
    labels = [node.get("text") or node.get("content-desc") for node in nodes]
    raise AssertionError(f"Expected {expected}. Visible labels: {list(filter(None, labels))}")


def has(nodes, text):
    return any(matching(node, text) for node in nodes)


def require(text):
    return screen(lambda nodes: has(nodes, text), text)


def center(node):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.attrib["bounds"]))
    return (x1 + x2) // 2, (y1 + y2) // 2


def tap(node):
    x, y = center(node)
    shell("input", "tap", str(x), str(y))


def press(text):
    candidates = [node for node in require(text) if matching(node, text)]
    exact = [node for node in candidates if text in (node.get("text"), node.get("content-desc"))]
    tap((exact or candidates)[0])


def configure_from_notice():
    nodes = require(NOTICE)
    parents = {child: parent for parent in nodes for child in parent if child in nodes}

    def clickable_ancestor(node):
        while node is not None and node.get("clickable") != "true":
            node = parents.get(node)
        return node

    # The toolbar and the notice share a spoken label. The notice button is below the toolbar.
    actions = {clickable_ancestor(node) for node in nodes if matching(node, CONFIGURE)}
    actions.discard(None)
    assert len(actions) >= 2
    notice_action = max(actions, key=lambda node: center(node)[1])
    # Compose may expose the role in a semantic child of the clickable control.
    assert any(node.get("class") == "android.widget.Button" for node in notice_action.iter("node"))
    assert notice_action.get("focusable") == "true", notice_action.attrib
    tap(notice_action)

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
    assert not has(nodes, OLD_EXPLANATION)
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
    path = f"files/datastore/{name}.preferences_pb"
    adb("shell", "-T", "run-as", PACKAGE, "tee", path, data=payload)
    assert adb("shell", "-T", "run-as", PACKAGE, "cat", path) == payload, f"Incomplete fixture: {name}"


def screenshot(output, name, landscape=None):
    until = time.monotonic() + 10
    while True:
        png = adb("exec-out", "screencap", "-p")
        # PNG stores the actual display width and height in its IHDR chunk.
        width, height = (int.from_bytes(png[offset:offset + 4], "big") for offset in (16, 20))
        if landscape is None or landscape == (width > height):
            (output / f"{name}.png").write_bytes(png)
            return
        if time.monotonic() >= until:
            raise AssertionError(f"Unexpected display size {width}x{height} for {name}")
        time.sleep(0.2)


def wait_for_ime():
    until = time.monotonic() + 10
    while time.monotonic() < until:
        if "mInputShown=true" in shell("dumpsys", "input_method"):
            return
        time.sleep(0.2)
    raise AssertionError("The name field did not open the keyboard")


def require_focused_field(index):
    screen(lambda nodes: len(editables(nodes)) > index
           and editables(nodes)[index].get("focused") == "true",
           f"keyboard focus on field {index + 1}")
    wait_for_ime()


def close_settings_after_save():
    screen(lambda nodes: not has(nodes, SAVE) and has(nodes, CONFIGURE),
           "Machines after saving")


def discard_settings():
    press("Voltar")
    press("Descartar")


def seed_one_manual():
    preferences("manual_machines", [("names", 5, "homelab")])


def verify_login_request(output):
    print("Verifying account prompts for Sessions and Files", flush=True)
    reset()
    seed_one_manual()
    start()
    assert_unconfigured()
    press("homelab")
    require(MACHINE_OPTIONS)
    require_focused_field(0)
    screenshot(output, "opcoes-usuario-obrigatorio")
    shell("input", "keyevent", "KEYCODE_BACK")
    press(SAVE)
    nodes = require(MACHINE_OPTIONS)
    assert editables(nodes) and not has(nodes, CLOSE_FILES) and not has(nodes, RECONNECT)
    screenshot(output, "opcoes-usuario-em-branco")
    press("Cancelar")
    nodes = assert_unconfigured()
    assert not has(nodes, "Sessões (") and not has(nodes, CLOSE_FILES)

    press("homelab")
    require(MACHINE_OPTIONS)
    require_focused_field(0)
    shell("input", "text", "tester")
    shell("input", "keyevent", "KEYCODE_BACK")
    # Keep reads possible while making the atomic DataStore write fail.
    shell("run-as", PACKAGE, "mkdir", "-p", "files/datastore")
    shell("run-as", PACKAGE, "chmod", "500", "files/datastore")
    try:
        press(SAVE)
        nodes = require("Não foi possível salvar as opções. Tente novamente.")
        assert has(nodes, MACHINE_OPTIONS) and has(nodes, "tester")
        assert not has(nodes, RECONNECT) and not has(nodes, CLOSE_FILES)
        screenshot(output, "opcoes-falha-ao-salvar")
    finally:
        shell("run-as", PACKAGE, "chmod", "700", "files/datastore")
    press(SAVE)
    require_session()

    reset()
    seed_one_manual()
    start()
    assert_unconfigured()
    press("Arquivos")
    require(MACHINE_OPTIONS)
    require_focused_field(0)
    shell("input", "text", "tester")
    shell("input", "keyevent", "KEYCODE_ENTER")
    require(CLOSE_FILES)


def require_session():
    nodes = screen(lambda nodes: has(nodes, MACHINES) and has(nodes, RECONNECT), "ended SSH attempt")
    assert not has(nodes, "usuário de login não existe na máquina")
    assert not has(nodes, "informe o usuário de login nas opções da máquina")


def verify_shared_login(output):
    print("Verifying shared login upgrade, reconnect, and empty order", flush=True)
    reset()
    preferences("manual_machines", [("names", 5, "homelab\nelm")])
    preferences("machine_options", [("login/elm", 5, "operator")])
    preferences("seeds", [("order", 5, "acorn")])
    preferences("machine_cache", [("machines", 5, json.dumps([{"address": "cedar", "os": "MACOS"}]))])
    start()
    require("entra como alex")
    require("entra como macuser")
    press("homelab")
    require_session()
    press(MACHINES)

    press(CONFIGURE)
    require("1. acorn")
    tap(field(0))
    shell("input", "text", "pine")
    press(SAVE)
    require(LOGIN_REQUIRED)
    require_focused_field(1)
    shell("input", "text", "tester")
    shell("input", "keyevent", "KEYCODE_BACK")
    require(SHARED_LOGIN)
    screenshot(output, "campo-seeds-conta-compartilhada")
    press(SAVE)
    close_settings_after_save()
    require("entra como tester")
    require("entra como operator")

    # The cached Machine opens directly, and the previous Session remains on its original tab.
    press("cedar")
    require_session()
    press(MACHINES)
    press("homelab")
    require_session()
    press(RECONNECT)
    require_session()
    press(MACHINES)

    press(CONFIGURE)
    require("2. pine")
    press("Remover acorn")
    press("Remover pine")
    press(SAVE)
    assert_unconfigured()
    require("entra como tester")
    require("entra como operator")

    # A legacy order can also be emptied before a shared account is chosen.
    reset()
    seed_one_manual()
    preferences("seeds", [("order", 5, "acorn")])
    start()
    require("entra como alex")
    press(CONFIGURE)
    press("Remover acorn")
    press(SAVE)
    assert_unconfigured()
    stop()
    start()
    assert_unconfigured()
    require("entra como alex")


def verify_settings_round_trip(output):
    print("Verifying Configure, discard, validation, and legacy preferences", flush=True)
    reset()
    start()
    assert_unconfigured()
    configure_from_notice()
    wait_for_ime()
    screen(lambda nodes: any(node.get("focused") == "true" for node in editables(nodes)),
           "the focused Seed name field")
    press("Voltar")
    assert_unconfigured()

    configure_from_notice()
    field(0)
    shell("input", "text", "servidor.exemplo")
    tap(field(1))
    press(SAVE)
    require("Digite o nome curto no MagicDNS, sem o domínio da tailnet.")
    require_focused_field(0)
    screenshot(output, "campo-seeds-erro")
    discard_settings()
    assert_unconfigured()

    configure_from_notice()
    tap(field(1))
    shell("input", "text", "tester")
    press(SAVE)
    require("Informe o nome de uma máquina de consulta.")
    require_focused_field(0)
    screenshot(output, "campo-seeds-falta-nome")
    discard_settings()
    assert_unconfigured()

    configure_from_notice()
    tap(field(0))
    shell("input", "text", "cedar")
    press(SAVE)
    require(LOGIN_REQUIRED)
    require_focused_field(1)
    shell("input", "text", "tester")
    press(SAVE)
    screen(lambda nodes: not has(nodes, SAVE) and has(nodes, CONFIGURE) and not has(nodes, NOTICE),
           "Machines after saving")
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


def set_layout(font_scale, rotation):
    shell("settings", "put", "system", "font_scale", font_scale)
    shell("wm", "user-rotation", "lock", str(rotation))


def scroll(down):
    size = shell("wm", "size").splitlines()[-1]
    width, height = (int(value) for value in size.split()[-1].split("x"))
    rotation = shell("settings", "get", "system", "user_rotation")
    if rotation in ("1", "3"):
        width, height = height, width
    x = str(width // 2)
    positions = [str(height * 2 // 5), str(height * 3 // 4)]
    if not down:
        positions.reverse()
    shell("input", "swipe", x, positions[0], x, positions[1], "350")


def seed_fixture(scenario):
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


def capture_states(output):
    for mode, theme in (("no", "claro"), ("yes", "escuro")):
        shell("cmd", "uimode", "night", mode)
        for font_scale, rotation, layout in (
            ("1.0", 0, "100-em-pe"), ("2.0", 0, "200-em-pe"), ("2.0", 1, "200-deitado"),
        ):
            set_layout(font_scale, rotation)
            for scenario in ("vazio", "manual", "cache"):
                suffix = f"{scenario}-{theme}-{layout}"
                print(f"Capturing {suffix}", flush=True)
                reset()
                seed_fixture(scenario)
                start()
                shell("wm", "user-rotation", "lock", str(rotation))
                nodes = assert_unconfigured()
                screenshot(output, f"maquinas-{suffix}", landscape=rotation != 0)
                if scenario != "vazio":
                    machine = "homelab" if scenario == "manual" else "cedar"
                    if not has(nodes, machine):
                        scroll(down=False)
                        require(machine)
                        screenshot(output, f"maquinas-linhas-{suffix}", landscape=rotation != 0)
                    if scenario == "cache" and rotation == 0:
                        assert has(nodes, "Lista obtida de acorn")
                elif rotation == 0 and font_scale == "1.0":
                    scroll(down=True)
                    assert_unconfigured()
                    shell("input", "keyevent", "KEYCODE_HOME")
                    start()
                    assert_unconfigured()
                    configure_from_notice()
                    require("Ex.: servidor")
                    screenshot(output, f"campo-seeds-{theme}-{layout}", landscape=rotation != 0)
                else:
                    configure_from_notice()
                    wait_for_ime()
                    shell("input", "keyevent", "KEYCODE_BACK")
                    require("Ex.: servidor")
                    screenshot(output, f"campo-seeds-{theme}-{layout}", landscape=rotation != 0)
                stop()


def record_save(output):
    print("Recording Configure, type, Save, and return", flush=True)
    shell("cmd", "uimode", "night", "no")
    set_layout("1.0", 0)
    reset()
    preferences("seeds", [("login_user", 5, "tester")])
    start()
    assert_unconfigured()
    remote = "/sdcard/tailterm-seeds.mp4"
    shell("rm", "-f", remote)
    recorder = subprocess.Popen(
        ["adb", "-e", "shell", "screenrecord", "--size", "720x1520", "--time-limit", "75", remote],
        stdout=subprocess.DEVNULL,
    )
    try:
        until = time.monotonic() + 10
        while shell(f"if test -f {remote}; then echo yes; fi") != "yes":
            if time.monotonic() >= until or recorder.poll() is not None:
                raise RuntimeError("The recorder did not start")
            time.sleep(0.2)
        configure_from_notice()
        require("Ex.: servidor")
        shell("input", "text", "cedar")
        press(SAVE)
        screen(lambda nodes: not has(nodes, SAVE) and has(nodes, CONFIGURE) and not has(nodes, NOTICE),
               "Machines after saving the recorded draft")
        press(CONFIGURE)
        require("1. cedar")
        press("Voltar")
        screen(lambda nodes: not has(nodes, SAVE) and has(nodes, CONFIGURE), "return to Machines")
        if recorder.poll() is not None:
            raise RuntimeError("The recorder stopped before returning to Machines")
    finally:
        if recorder.poll() is None:
            shell('pid=$(pidof screenrecord); if [ -n "$pid" ]; then kill -INT "$pid"; fi')
        recorder.wait(timeout=15)
        adb("pull", remote, str(output / "configurar-e-salvar.mp4"))
        shell("rm", "-f", remote)
    assert (output / "configurar-e-salvar.mp4").stat().st_size > 1024


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifacts", type=Path)
    args = parser.parse_args()
    assert shell("getprop", "ro.kernel.qemu") == "1"
    assert shell("pm", "path", PACKAGE).startswith("package:")
    args.artifacts.mkdir(parents=True, exist_ok=True)
    shell("cmd", "uimode", "night", "no")
    shell("wm", "fixed-to-user-rotation", "enabled")
    set_layout("1.0", 0)
    try:
        verify_settings_round_trip(args.artifacts)
        verify_login_request(args.artifacts)
        verify_shared_login(args.artifacts)
        record_save(args.artifacts)
        capture_states(args.artifacts)
    except Exception:
        screenshot(args.artifacts, "falha-aceitacao")
        raise


if __name__ == "__main__":
    main()
