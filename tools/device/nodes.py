"""Reads a `uiautomator dump` XML file.

Lists the nodes that carry text, a content description, or that can be clicked or scrolled, with
their bounds in pixels and their size in dp, so touch targets can be measured. With --find, prints
only the centre "x y" of the n-th node whose text or description equals the label.

Usage:
  python3 -I nodes.py [--density 3.75] dump.xml [dump.xml ...]
  python3 -I nodes.py --find "Arquivos" [--nth 2] dump.xml
"""

import argparse
import re
import sys
import xml.etree.ElementTree as ET

FLAGS = (("C", "clickable"), ("L", "long-clickable"), ("S", "scrollable"), ("F", "focusable"))


def bounds(node):
    return tuple(map(int, re.findall(r"\d+", node.get("bounds", ""))))


def find(path, label, nth):
    hits = [
        node
        for node in ET.parse(path).iter("node")
        if label in (node.get("text"), node.get("content-desc"))
    ]
    if len(hits) < nth:
        sys.exit(f"not found: {label!r} #{nth} ({len(hits)} matches)")
    x1, y1, x2, y2 = bounds(hits[nth - 1])
    print((x1 + x2) // 2, (y1 + y2) // 2)


def listing(path, density):
    print(f"=== {path} (density {density})")
    for node in ET.parse(path).iter("node"):
        text = node.get("text", "")
        desc = node.get("content-desc", "")
        flags = "".join(mark for mark, key in FLAGS if node.get(key) == "true")
        if not (text or desc or "C" in flags or "S" in flags):
            continue
        x1, y1, x2, y2 = bounds(node)
        width, height = (x2 - x1) / density, (y2 - y1) / density
        kind = node.get("class", "").split(".")[-1]
        print(
            f"{kind:14} {flags:4} [{x1},{y1}][{x2},{y2}] {width:6.1f}x{height:5.1f}dp"
            f"  t={text[:70]!r} d={desc[:50]!r}"
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("dumps", nargs="+")
    parser.add_argument("--density", type=float, default=3.75, help="px per dp: `adb shell wm density` / 160")
    parser.add_argument("--find", metavar="LABEL")
    parser.add_argument("--nth", type=int, default=1)
    args = parser.parse_args()
    if args.find is not None:
        find(args.dumps[0], args.find, args.nth)
        return
    for path in args.dumps:
        listing(path, args.density)


if __name__ == "__main__":
    main()
