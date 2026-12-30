"""Compare what contact-sheets.swift prints with what extract-sheets.py expects, on Linux.

test_sheets.py prepare FOLDER    results of each selection, with no image
test_sheets.sh FOLDER            run the real Swift over them, in the Swift container
test_sheets.py check FOLDER      compare the names
"""
import ast
from pathlib import Path
import runpy
import sys

from ui_selection import ALL, RECORDINGS, clips

mode, folder = sys.argv[1], Path(sys.argv[2])
selections = {name: [name] for name in ALL} | {"all": ALL}
extract = runpy.run_path(str(Path(__file__).with_name("extract-sheets.py")))["extract"]
for selection, classes in selections.items():
    results = folder / selection
    if mode == "prepare":
        results.mkdir(parents=True)
        (results / "ui-classes").write_text(selection)
        for family in RECORDINGS:
            (results / family).mkdir()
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
    print(f"{selection}: {len(printed)} files")
