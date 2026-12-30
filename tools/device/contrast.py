"""Measures text contrast in regions of a full-size screenshot (WCAG 2 contrast ratio).

For each region it takes the most common colour as the background and, among the colours covering
at least 0.25 % of the region, the one with the highest contrast against it as the foreground. Crop
each region tightly around one label. Needs ffmpeg.

Usage:
  python3 -I contrast.py shot.png name:x1:y1:x2:y2 [name:x1:y1:x2:y2 ...]
"""

import collections
import subprocess
import sys


def linear(channel):
    channel /= 255
    return channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4


def luminance(rgb):
    r, g, b = rgb
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)


def ratio(a, b):
    high, low = sorted((luminance(a), luminance(b)), reverse=True)
    return (high + 0.05) / (low + 0.05)


def pixels(image, x1, y1, x2, y2):
    raw = subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-i", image, "-vf", f"crop={x2 - x1}:{y2 - y1}:{x1}:{y1}",
         "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        capture_output=True,
        check=True,
    ).stdout
    return [tuple(raw[i:i + 3]) for i in range(0, len(raw), 3)]


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    image = sys.argv[1]
    for spec in sys.argv[2:]:
        name, *coords = spec.split(":")
        counts = collections.Counter(pixels(image, *map(int, coords)))
        background = counts.most_common(1)[0][0]
        threshold = max(3, sum(counts.values()) // 400)
        candidates = [p for p, n in counts.items() if n >= threshold and p != background]
        foreground = max(candidates, key=lambda p: ratio(p, background)) if candidates else background
        print(
            f"{name:28} bg=#{bytes(background).hex().upper()} fg=#{bytes(foreground).hex().upper()}"
            f" ratio={ratio(foreground, background):.2f}"
        )


if __name__ == "__main__":
    main()
