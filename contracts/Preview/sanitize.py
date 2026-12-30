"""Run the pinned C sources, including Preview hooks, on binary and Markdown fixtures."""
from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
c = here.parents[1] / "ios/Packages/Preview/Sources/CMarkdown"
cases = [line.split("\t")[1].replace(r"\n", "\n").replace(r"\t", "\t").encode()
         for line in (here / "vectors.tsv").read_text().splitlines()]
cases += [
    b"", b"\xff\xc0\xaf\x80\n\xed\xa0\x80\n\xf0\x9f", bytes(range(256)) * 4096,
    "# 🔎\r\n\r\n> é\x00\r\n".encode(), b"\x00", b"[t](x\x00)\n\n---",
    b"p" * (1 << 20), b"```\n" + b"x" * ((1 << 20) - 8) + b"\n```",
    b"[t](x:a) " * 100000, b"- " * 50000 + b"x\n" + b"\n  \n" * 50000,
    b"> " * 50000 + b"x", b"www.xx.xx#(" * 20000 + b"[x]()",
    b"https://xx.xx#(" * 20000 + b"[x]()",
    b"[x]: " + b"x" * 50000 + b"\n[x]" * 50000,
    b"th|" * 10000 + b"\n" + b"-|" * 10000 + b"\n" + b"td\n" * 10000,
    b"| a | b |\n|---|---|\n" + b"| a | b |\n" * 100000,
    b"[a]: x\n---\n\n# h", b"\n".join(b"[ref%d]: /path" % i for i in range(50000)),
]
with tempfile.TemporaryDirectory() as output:
    binary = Path(output) / "parser"
    subprocess.run(["clang", "-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
                    "-DTAILTERM_PREVIEW", "-I", c / "include", here / "Sanitize.c",
                    c / "upstream/md4c.c", c / "upstream/entity.c", "-o", binary], check=True)
    for case in cases:
        subprocess.run([binary], input=case, timeout=8, check=True)
print(len(cases), "sanitized inputs")
