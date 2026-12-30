#!/usr/bin/env bash
# Build the patched libraries that go.mod points to, in build/sftp and build/crypto.
# Stops if a published module, its license or the patched tree differ from its
# folder in third_party. Run before any go command here, gomobile bind included.
set -euo pipefail
cd "$(dirname "$0")"
if [[ -z ${PATCHED_LIBRARY:-} ]]; then
  for library in sftp crypto; do PATCHED_LIBRARY=$library bash prepare.sh "$@"; done
  exit
fi
pins=third_party/$PATCHED_LIBRARY
target=build/$PATCHED_LIBRARY
# shellcheck source=third_party/sftp/ORIGIN
source "$pins/ORIGIN"

# macOS has shasum and may lack sha256sum. Both print the same lines.
if command -v sha256sum >/dev/null; then hash=(sha256sum); else hash=(shasum -a 256); fi
tree() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 "${hash[@]}" | "${hash[@]}" | cut -d' ' -f1); }
stop() { echo "prepare.sh: $1" >&2; exit 1; }

if [[ ${1:-} != --force && -d $target && $(tree "$target") == "$patched_tree" ]]; then
  exit 0
fi

mkdir -p build
work=$(mktemp -d build/prepare.XXXXXX)
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
# Outside this module, so the replace directive cannot answer for the origin.
# The go command also checks the module against sum.golang.org.
(cd "$work" && GOWORK=off GOFLAGS="-mod=mod -modcacherw" go mod download -json "$module@$version" > download.json)
field() { sed -nE "s/^[[:space:]]*\"$1\": \"([^\"]*)\",?$/\1/p" "$work/download.json"; }
[[ $(field Sum) == "$origin_sum" ]] || stop "$module@$version changed: got $(field Sum), want $origin_sum"
# The hash above is go's own; hash the downloaded archive again, independently.
zip=$("${hash[@]}" "$(field Zip)" | cut -d' ' -f1)
[[ $zip == "$origin_zip" ]] || stop "$module@$version archive changed: got $zip, want $origin_zip"
cp -R "$(field Dir)" "$work/patched"
chmod -R u+w "$work/patched"
cmp -s "$work/patched/LICENSE" "$pins/LICENSE" || stop "the license of $module changed"
patch -s -F 0 -d "$work/patched" -p1 < "$pins/$PATCHED_LIBRARY.patch" || stop "$PATCHED_LIBRARY.patch does not apply"
got=$(tree "$work/patched")
[[ $got == "$patched_tree" ]] || stop "patched tree changed: got $got, want $patched_tree"
if [[ -d $target ]]; then chmod -R u+w "$target"; rm -rf "$target"; fi
mv "$work/patched" "$target"
