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


def bounds(node):
    return tuple(map(int, re.findall(r"\d+", node.attrib["bounds"])))


def center(node):
    x1, y1, x2, y2 = bounds(node)
    return (x1 + x2) // 2, (y1 + y2) // 2


def node_with_text(nodes, text, exact=False):
    candidates = [
        node for node in nodes
        if any(
            (node.get(attribute) == text if exact else text in node.get(attribute, ""))
            for attribute in ("text", "content-desc")
        )
    ]
    assert candidates, f"Expected node with {'exact ' if exact else ''}label {text!r}"
    return candidates[0]


def clickable_ancestor(nodes, target):
    parents = {child: parent for parent in nodes for child in parent if child in nodes}
    node = target
    while node is not None and node.get("clickable") != "true":
        node = parents.get(node)
    return node if node is not None else target


def safe_horizontal_bounds(display_width, display_height):
    safe_left = 0
    safe_right = display_width
    dump = shell("dumpsys", "window", "displays") + "\n" + shell("dumpsys", "window", "windows")
    assert dump.strip(), "dumpsys window returned empty output"
    side_types = (
        "ITYPE_NAVIGATION_BAR",
        "navigationBars",
        "ITYPE_LEFT_DISPLAY_CUTOUT",
        "ITYPE_RIGHT_DISPLAY_CUTOUT",
        "displayCutout",
    )
    pattern = re.compile(
        r"InsetsSource\s+[^\n]*type=(" + "|".join(side_types) + r")\b[^\n]*frame=\[(\d+),(\d+)\]\[(\d+),(\d+)\]([^\n]*)"
    )
    matches = pattern.findall(dump)
    assert matches, f"No navigation/cutout InsetsSource found in dumpsys window output for {display_width}x{display_height}"
    for source_type, raw_x1, raw_y1, raw_x2, raw_y2, tail in matches:
        if "visible=false" in tail:
            continue
        x1, y1, x2, y2 = map(int, (raw_x1, raw_y1, raw_x2, raw_y2))
        if x2 <= x1 or y2 <= y1:
            continue
        if "NAVIGATION_BAR" in source_type or source_type == "navigationBars":
            if y2 - y1 <= display_height // 2:
                continue
        if x1 == 0 and x2 < display_width // 2:
            safe_left = max(safe_left, x2)
        elif x2 == display_width and x1 > display_width // 2:
            safe_right = min(safe_right, x1)
    return safe_left, safe_right


def assert_safe_horizontal_margins(targets, display_size, label):
    width, height = display_size
    safe_left, safe_right = safe_horizontal_bounds(width, height)
    assert safe_left > 0 or safe_right < width, (
        f"Expected side inset in landscape for {label}, got safe=[{safe_left},{safe_right}] in {width}x{height}"
    )
    details = []
    for name, node in targets:
        x1, y1, x2, y2 = bounds(node)
        assert x1 >= safe_left and x2 <= safe_right, (
            f"{label}: {name} bounds=[{x1},{y1}][{x2},{y2}] cross safe horizontal bounds [{safe_left},{safe_right}]"
        )
        details.append(f"{name}=[{x1},{x2}]")
    print(f"Verified safe horizontal margins for {label}: safe=[{safe_left},{safe_right}] in {width}x{height} ({', '.join(details)})", flush=True)


def check_settings_title(nodes, display_size, label, title_text="Máquinas de consulta", extra_right_action=None):
    width, _ = display_size
    title = node_with_text(nodes, title_text, exact=True)
    back = clickable_ancestor(nodes, node_with_text(nodes, "Voltar", exact=True))
    save = clickable_ancestor(nodes, node_with_text(nodes, SAVE, exact=True))
    tx1, ty1, tx2, ty2 = bounds(title)
    bx1, by1, bx2, by2 = bounds(back)
    sx1, sy1, sx2, sy2 = bounds(save)
    assert tx1 >= bx2, f"{label}: title [{tx1},{ty1}][{tx2},{ty2}] overlaps back button [{bx1},{by1}][{bx2},{by2}]"
    assert tx2 <= sx1, f"{label}: title [{tx1},{ty1}][{tx2},{ty2}] overlaps save button [{sx1},{sy1}][{sx2},{sy2}]"
    extra_log = ""
    if extra_right_action is not None:
        menu = clickable_ancestor(nodes, node_with_text(nodes, extra_right_action, exact=True))
        mx1, my1, mx2, my2 = bounds(menu)
        assert tx2 <= mx1, f"{label}: title [{tx1},{ty1}][{tx2},{ty2}] overlaps {extra_right_action} [{mx1},{my1}][{mx2},{my2}]"
        assert mx2 <= sx1, f"{label}: {extra_right_action} [{mx1},{my1}][{mx2},{my2}] overlaps save button [{sx1},{sy1}][{sx2},{sy2}]"
        extra_log = f" menu_x1={mx1}"
    assert bx1 >= 0 and sx2 <= width, f"{label}: buttons out of display width {width}: back={bx1}, save={sx2}"
    height = ty2 - ty1
    print(f"{label}: title height={height}px bounds=[{tx1},{ty1}][{tx2},{ty2}] back_x2={bx2}{extra_log} save_x1={sx1}", flush=True)
    return height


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
            return width, height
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


def wait_for_orientation(landscape, rotation=None):
    until = time.monotonic() + 20
    attempt = 0
    while True:
        png = adb("exec-out", "screencap", "-p")
        width, height = (int.from_bytes(png[offset:offset + 4], "big") for offset in (16, 20))
        if landscape == (width > height):
            return width, height
        if time.monotonic() >= until:
            rot = shell("wm", "user-rotation")
            raise AssertionError(
                f"Unexpected display size {width}x{height} while waiting for landscape={landscape} (user-rotation={rot})"
            )
        attempt += 1
        if rotation is not None and attempt % 10 == 0:
            shell("wm", "user-rotation", "lock", str(rotation))
        time.sleep(0.2)


def verify_extra_keys(output):
    for mode, theme in (("no", "claro"), ("yes", "escuro")):
        # Open Teclas extras once per theme in portrait at 100% so the session menu fits without scrolling.
        shell("cmd", "uimode", "night", mode)
        set_layout("1.0", 0)
        reset()
        seed_fixture("manual")
        start()
        shell("wm", "user-rotation", "lock", "0")
        wait_for_orientation(landscape=False, rotation=0)
        nodes = assert_unconfigured()
        if not has(nodes, "homelab"):
            scroll(down=False)
            require("homelab")
        press("homelab")
        require_session()
        press("Ações da sessão")
        press("Teclas extras")
        ek_100 = require("Escolha as teclas mostradas")
        _, y1_100, x2_100, y2_100 = bounds(node_with_text(ek_100, "Escolha as teclas mostradas"))
        h_100 = y2_100 - y1_100
        for rotation, layout in ((0, "200-em-pe"), (1, "200-deitado")):
            suffix = f"{theme}-{layout}"
            print(f"Verifying ExtraKeysSettingsScreen ({suffix})", flush=True)
            if rotation != 0:
                shell("wm", "user-rotation", "lock", str(rotation))
                wait_for_orientation(landscape=True, rotation=rotation)
            shell("settings", "put", "system", "font_scale", "2.0")
            ek_nodes = screen(
                lambda nodes: has(nodes, "Escolha as teclas mostradas")
                and (bounds(node_with_text(nodes, "Escolha as teclas mostradas"))[3]
                     - bounds(node_with_text(nodes, "Escolha as teclas mostradas"))[1]) > h_100 * (1.15 if rotation != 0 else 1.5)
                and (rotation == 0 or bounds(node_with_text(nodes, "Escolha as teclas mostradas"))[2] > x2_100 + 200),
                f"ExtraKeysSettingsScreen at 200% ({suffix})",
            )
            display_size = screenshot(output, f"teclas-extras-{suffix}", landscape=rotation != 0)
            if rotation == 0:
                safe_left, safe_right = safe_horizontal_bounds(*display_size)
                assert safe_left == 0 and safe_right == display_size[0], (
                    f"Unexpected portrait horizontal inset [{safe_left},{safe_right}] in {display_size}"
                )
                check_settings_title(
                    ek_nodes,
                    display_size,
                    f"ExtraKeysSettingsScreen ({suffix})",
                    title_text="Teclas extras",
                    extra_right_action="Mais opções",
                )
            else:
                targets = [("explanation", node_with_text(ek_nodes, "Escolha as teclas mostradas"))]
                if not has(ek_nodes, "Esc"):
                    scroll(down=False)
                    ek_nodes = require("Esc")
                    targets = []
                esc_label = node_with_text(ek_nodes, "Esc", exact=True)
                esc_row = clickable_ancestor(ek_nodes, esc_label)
                assert esc_row.get("checkable") == "true" or esc_row.get("class") == "android.widget.Switch", (
                    f"Expected ExtraKeyRow switch node for Esc, got {esc_row.attrib}"
                )
                row_x1, _, row_x2, _ = bounds(esc_row)
                assert row_x2 - row_x1 > display_size[0] // 2, (
                    f"Expected whole ExtraKeyRow bounds spanning handle and switch, got [{row_x1},{row_x2}]"
                )
                targets.append(("Esc row (handle + switch)", esc_row))
                assert_safe_horizontal_margins(
                    targets,
                    display_size,
                    f"ExtraKeysSettingsScreen ({suffix})",
                )
        stop()


def capture_states(output):
    title_heights = {}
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
                display_size = screenshot(output, f"maquinas-{suffix}", landscape=rotation != 0)
                if rotation == 0:
                    safe_left, safe_right = safe_horizontal_bounds(*display_size)
                    assert safe_left == 0 and safe_right == display_size[0], (
                        f"Unexpected portrait horizontal inset [{safe_left},{safe_right}] in {display_size}"
                    )
                if scenario != "vazio":
                    machine = "homelab" if scenario == "manual" else "cedar"
                    overflow_label = f"Mais opções de {machine}"
                    need_card_actions = rotation != 0 and scenario == "cache"
                    if not has(nodes, machine) or need_card_actions:
                        scroll(down=False)
                        nodes = require(machine)
                        if need_card_actions:
                            nodes = require(overflow_label)
                        display_size = screenshot(output, f"maquinas-linhas-{suffix}", landscape=rotation != 0)
                    if need_card_actions:
                        machine_label = node_with_text(nodes, machine)
                        card = clickable_ancestor(nodes, machine_label)
                        assert card.get("clickable") == "true", f"Expected clickable card for {machine}, got {card.attrib}"
                        assert bounds(card)[2] > bounds(machine_label)[2], (
                            f"Expected whole card bounds wider than {machine} label: card={bounds(card)}, label={bounds(machine_label)}"
                        )
                        assert_safe_horizontal_margins(
                            [
                                (f"card {machine}", card),
                                ("Arquivos", clickable_ancestor(nodes, node_with_text(nodes, "Arquivos"))),
                                ("Opções", clickable_ancestor(nodes, node_with_text(nodes, overflow_label))),
                            ],
                            display_size,
                            f"MachineListScreen ({suffix})",
                        )
                    if scenario == "cache" and rotation == 0:
                        assert has(nodes, "Lista obtida de acorn")
                elif rotation == 0 and font_scale == "1.0":
                    scroll(down=True)
                    assert_unconfigured()
                    shell("input", "keyevent", "KEYCODE_HOME")
                    start()
                    assert_unconfigured()
                    configure_from_notice()
                    seed_nodes = require("Ex.: servidor")
                    display_size = screenshot(output, f"campo-seeds-{theme}-{layout}", landscape=False)
                    if theme == "claro":
                        title_heights[layout] = check_settings_title(seed_nodes, display_size, f"SettingsScreen ({theme}-{layout})")
                else:
                    configure_from_notice()
                    wait_for_ime()
                    shell("input", "keyevent", "KEYCODE_BACK")
                    seed_nodes = require("Ex.: servidor")
                    display_size = screenshot(output, f"campo-seeds-{theme}-{layout}", landscape=rotation != 0)
                    if rotation != 0:
                        assert_safe_horizontal_margins(
                            [
                                ("explanation", node_with_text(seed_nodes, "Uma máquina de consulta")),
                                ("name field", editables(seed_nodes)[0]),
                            ],
                            display_size,
                            f"SeedSettingsScreen ({theme}-{layout})",
                        )
                    elif theme == "claro":
                        title_heights[layout] = check_settings_title(seed_nodes, display_size, f"SettingsScreen ({theme}-{layout})")
                        assert title_heights["200-em-pe"] >= title_heights["100-em-pe"] * 2.4, (
                            f"Expected Settings title to wrap to two lines at 200% font scale: "
                            f"100%={title_heights['100-em-pe']}px, 200%={title_heights['200-em-pe']}px"
                        )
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
        verify_extra_keys(args.artifacts)
    except Exception:
        screenshot(args.artifacts, "falha-aceitacao")
        raise


if __name__ == "__main__":
    main()
