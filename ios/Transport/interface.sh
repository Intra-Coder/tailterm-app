#!/usr/bin/env bash
# Compare the Objective-C interface that gomobile generates with the one in
# contracts/Transport. With --write, update the contract instead.
set -euo pipefail
cd "$(dirname "$0")"
contract=../../contracts/Transport/Transport.objc.h
# The underscore keeps the generated Go out of this module.
rm -rf build/_bind
go tool gobind -lang=objc -outdir build/_bind .
header=build/_bind/src/gobind/Transport.objc.h
# gobind leaves out what it cannot translate and only says so in a comment.
if grep -n skipped "$header"; then
  echo "interface.sh: gomobile does not support the types above" >&2
  exit 1
fi
if [[ ${1:-} == --write ]]; then
  mkdir -p "$(dirname "$contract")"
  cp "$header" "$contract"
else
  diff -u "$contract" "$header"
fi
