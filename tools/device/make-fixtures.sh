#!/usr/bin/env bash
# Builds File browser test fixtures in the folder given as $1, on the Machine the phone browses.
# Run it there, e.g. `ssh <machine> bash -s -- /tmp/tailterm-fixtures < tools/device/make-fixtures.sh`,
# and delete the folder afterwards (browse/locked is mode 000: `chmod 700` it first).
# Needs ffmpeg (with libwebp) and the DejaVu fonts on the Machine.
set -euo pipefail
ROOT=${1:?fixture root}
mkdir -p -- "$ROOT"
cd -- "$ROOT"
ROOT=$PWD
FONT=/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf
label() { # label <text> <fontsize>
  echo "drawtext=fontfile=$FONT:text='$1':fontsize=${2:-96}:fontcolor=white:box=1:boxcolor=black@0.7:boxborderw=20:x=(w-text_w)/2:y=(h-text_h)/2"
}
ff() { ffmpeg -hide_banner -loglevel error -y "$@"; }

# ---------- browse/: order, hidden entries, links, breadcrumbs, permissions ----------
mkdir -p browse && cd browse
mkdir -p Alpha beta Zeta _under 10-folder 2-folder ábaco-pasta .hidden-folder deep/level1/level2 locked
echo "inside the hidden folder" > .hidden-folder/inside.txt
echo "you found the deep target" > deep/level1/level2/target.txt
echo "level1 file" > deep/level1/here.txt
echo "secret in a locked folder" > locked/cannot-see.txt
echo "a" > apple.txt
head -c 3000 /dev/zero | tr '\0' 'b' > Banana.txt; echo >> Banana.txt
printf '# cherry\n' > cherry.md
echo "zebra" > Zebra.txt
echo "ten" > 10.txt
echo "two" > 2.txt
echo "acento" > ábaco.txt
echo "underscore" > _notes.txt
echo "spaces" > "name with spaces.txt"
echo "hidden file" > .hidden-file.txt
echo "dot profile" > .profile-like
head -c 2621440 /dev/zero | tr '\0' 'm' > medium-2.5MiB.txt
ln -s deep/level1 link-to-folder
ln -s apple.txt link-to-apple.txt
ln -s does-not-exist broken-link
ln -s "$ROOT/media" abs-link-to-media
# Distinct modification times, so the column is checkable.
touch -h -d '2024-01-02 03:04' apple.txt Alpha
touch -h -d '2025-06-15 12:30' Banana.txt beta
touch -h -d '2026-11-30 23:59' Zebra.txt Zeta
cd "$ROOT"

# ---------- media/: images, PDF, unsupported type, large file ----------
mkdir -p media && cd media
ff -f lavfi -i testsrc2=size=1600x1200 -vf "$(label 'PNG photo' 120)" -frames:v 1 photo.png
ff -f lavfi -i smptebars=size=1600x1200 -vf "$(label 'JPEG photo' 120)" -frames:v 1 -q:v 3 photo.jpg
ff -f lavfi -i testsrc=size=480x360:rate=4 -t 4 -vf "$(label 'GIF %{n}' 64)" -loop 0 anim.gif
ff -f lavfi -i rgbtestsrc=size=1600x1200 -vf "$(label 'WebP photo' 120)" -frames:v 1 -c:v libwebp photo.webp
# A fine grid with small text: zoom makes the difference visible.
ff -f lavfi -i "color=c=white:size=1600x1200" -vf "drawgrid=w=40:h=40:t=2:c=black,drawtext=fontfile=$FONT:text='zoom me - tiny text':fontsize=18:fontcolor=red:x=780:y=590" -frames:v 1 zoom-grid.png
head -c 52428800 /dev/urandom > huge-50MiB.png
python3 -I - <<'PY'
# A one-page PDF with a correct xref table.
objs = [
    b"<< /Type /Catalog /Pages 2 0 R >>",
    b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
    None,
    b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
]
text = b"BT /F1 36 Tf 72 700 Td (Tailterm acceptance PDF) Tj ET"
objs[3] = b"<< /Length %d >>\nstream\n" % len(text) + text + b"\nendstream"
out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
offsets = []
for i, body in enumerate(objs, 1):
    offsets.append(len(out))
    out += b"%d 0 obj\n" % i + body + b"\nendobj\n"
xref = len(out)
out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
for off in offsets:
    out += b"%010d 00000 n \n" % off
out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)
open("doc.pdf", "wb").write(out)
PY
ZIPDIR=$(mktemp -d)
echo "readme inside the zip" > "$ZIPDIR/readme.txt"
python3 -I -m zipfile -c archive.zip "$ZIPDIR/readme.txt"
rm -rf -- "$ZIPDIR"
printf '#!/bin/sh\necho hello\n' > run.sh && chmod 0755 run.sh
cd "$ROOT"

# ---------- text/: editor, save, line breaks, permissions, refusals, Markdown preview ----------
mkdir -p text/img && cd text
ff -f lavfi -i testsrc2=size=800x400 -vf "$(label 'relative img/pic.png' 48)" -frames:v 1 img/pic.png
ff -f lavfi -i smptebars=size=800x400 -vf "$(label 'angle brackets' 48)" -frames:v 1 "img/my image.png"
ff -f lavfi -i rgbtestsrc=size=800x400 -vf "$(label 'percent20 form' 48)" -frames:v 1 "img/other image.png"
ff -f lavfi -i "color=c=navy:size=800x400" -vf "$(label 'absolute path' 48)" -frames:v 1 img/abs.png
ff -f lavfi -i "color=c=darkgreen:size=800x400" -vf "$(label 'parent ../media' 48)" -frames:v 1 ../media/up.png
cat > note.md <<EOF
# Nota de aceitação

Um parágrafo com **negrito**, *itálico* e \`código\`.

- item um
- item dois
  - sub-item

1. primeiro
2. segundo

- [x] tarefa feita
- [ ] tarefa pendente

> Uma citação.

> [!NOTE]
> Um alerta de nota.

\`\`\`kotlin
fun main() = println("olá")
\`\`\`

| coluna | valor |
|--------|-------|
| a      | 1     |

Imagem relativa:

![relativa](img/pic.png)

Imagem com espaço entre sinais de menor e maior:

![colchetes](<img/my image.png>)

Imagem com %20:

![percent](img/other%20image.png)

Imagem absoluta na máquina:

![absoluta]($ROOT/text/img/abs.png)

Imagem na pasta acima:

![acima](../media/up.png)

Imagem da web (deve mostrar só o texto alternativo):

![texto alternativo da web](https://example.com/web.png)

Imagem que não existe:

![sumida](img/missing.png)

[um link](https://example.com)
EOF
printf 'plain text line one\nline two\n' > plain.txt
printf 'lf one\nlf two\nlf three\n' > lf.txt
printf 'crlf one\r\ncrlf two\r\ncrlf three\r\n' > crlf.txt
printf '#!/bin/sh\necho script ran\n' > script.txt && chmod 0755 script.txt
printf 'private line\n' > private.txt && chmod 0600 private.txt
printf 'conflict base\n' > conflict.txt
printf 'conflict base two\n' > conflict2.txt
printf 'unsaved base\n' > unsaved.txt
printf 'no final newline' > nofinal.txt
python3 -I -c "import sys; sys.stdout.write(('x' * 1023 + '\n') * 1024)" > exactly-1MiB.txt
python3 -I -c "import sys; sys.stdout.write(('x' * 1023 + '\n') * 1024 + 'y')" > over-1MiB.txt
python3 -I -c "import sys; sys.stdout.write(('line of text for the big file\n') * 52000)" > big-1.5MiB.txt
printf 'A\xe7\xe3o em Latin-1\n' > latin1.txt
cp img/pic.png binary.txt
printf '# arquivo md não UTF-8: \xe9\n' > latin1.md
cd "$ROOT"

# Last: the locked folder loses every permission bit.
chmod 000 browse/locked
