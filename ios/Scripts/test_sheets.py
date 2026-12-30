"""Compare what contact-sheets.swift prints with what extract-sheets.py expects, on Linux.

test_sheets.py prepare FOLDER    results of each selection, with no image
test_sheets.sh FOLDER            run the real Swift over them, in the Swift container
test_sheets.py check FOLDER      compare the names, also with the endings that the gallery draws
"""
import ast
from pathlib import Path
import re
import runpy
import sys

from mac_results import batch, MEDIA
from ui_selection import ALL, RECORDINGS, clips

mode, folder = sys.argv[1], Path(sys.argv[2])
selections = {name: [name] for name in ALL if name in MEDIA} | {"all": ALL}
selections["asymmetric"] = ["ConnectionGalleryTests"]
selections["asymmetric-files"] = ["FilesGalleryTests"]
selections["phone"] = ["ManualNoticeUITests"]
selections["session"] = ["SessionUITests", "SessionGalleryTests", "ListGalleryTests"]
gallery = Path(__file__).parents[1] / "AppTests/ConnectionGalleryTests.swift"
endings = set(re.findall(r'^ +\("([a-z-]+)", \.', gallery.read_text(), re.M))
extract = runpy.run_path(str(Path(__file__).with_name("extract-sheets.py")))["extract"]
for selection, classes in selections.items():
    results = folder / selection
    if mode == "prepare":
        results.mkdir(parents=True)
        if selection in ("phone", "session") or selection.startswith("asymmetric"):
            groups = {"iPhone": ("first", classes)}
            if selection.startswith("asymmetric"):
                groups["iPad"] = ("rest", [classes[0].replace("Gallery", "UI")])
            elif selection == "session":
                groups["iPad"] = ("first", classes)
            for family, (phase, names) in groups.items():
                root = results / phase
                batch(root, family, set(names), False)
                (root / family).mkdir()
                (root / family / "manifest.json").write_text("[]")
                for clip in ("connect", "files", "files-retry"):
                    (root / f"iPad-{clip}.mp4").touch()
                (root / (family + "-session.mp4")).touch()
            (results / "ui-classes").write_text(";".join(f + ":" + ",".join(ns) for f, (_, ns) in groups.items()))
            continue
        (results / "ui-classes").write_text(selection)
        for family in RECORDINGS:
            (results / family).mkdir()
            # The hosted tests draw on both, also when a class of the choice runs on one.
            (results / family / "manifest.json").write_text("[]")
            chosen = clips(classes, family)
            (results / ("ui-clips-" + family)).write_text(",".join(chosen))
            for clip in chosen:
                # Like check.sh, which adds the family to a clip that both record.
                both = all(clip in names for names in RECORDINGS.values())
                (results / ((family + "-" if both else "") + clip + ".mp4")).touch()
        continue
    log = (results / "log").read_text().splitlines()
    printed = sorted(line.split()[-1] for line in log if line.startswith("TAILTERM-MEDIA BEGIN "))
    try:
        extract([line for line in log if line.startswith("TAILTERM-UI ")])
        sys.exit("Accepted a log without media")
    except ValueError as error:
        required = ast.literal_eval(str(error).split(": ", 1)[1])
    if printed != required:
        sys.exit(f"{selection}: contact-sheets.swift and extract-sheets.py differ or repeat a name: "
                 f"{sorted(set(printed) ^ set(required))}")
    shown = {name.split("-light-")[1].removesuffix(".png") for name in required if "-gallery-light-" in name}
    if "ConnectionUITests" in classes and (not endings or endings - shown):
        sys.exit(f"{selection}: the gallery draws endings that no sheet shows: {sorted(endings - shown)}")
    print(f"{selection}: {len(printed)} files")
