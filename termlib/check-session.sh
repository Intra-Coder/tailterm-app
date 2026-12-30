#!/usr/bin/env bash
# Host checks for the Android Session's reconnect and history policy.
set -euo pipefail
cd "$(dirname "$0")/.."
session=app/src/main/kotlin/tech/intrador/tailterm/session/SessionViewModel.kt
version=$(sed -n 's/^termlib = "\(.*\)"$/\1/p' gradle/libs.versions.toml)
test "$version" = "0.5.2" || { echo "Update the libvterm source pin for termlib $version"; exit 1; }
source_commit=d27063ea540231114d594b95d59f7443ca5ec6a2
source_sha256=c463952be7ef28275ec06d45b06094bb583c72eb42f52943854facd6ea8b58c3
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT

# Check the app call site. The native harness cannot instantiate the Android
# ViewModel or see the factory argument that sizes Kotlin's ScrollbackHistory.
grep -Eq '^[[:space:]]*if \(previous != null\) feed\(RESET_MODES_FOR_NEW_SESSION\)$' "$session" ||
    { echo "Reopening an existing Android Session must feed the terminal reset"; exit 1; }
grep -Eq '^[[:space:]]*maxScrollbackLines = 10_000,$' "$session" ||
    { echo "The Android emulator factory must retain 10,000 rows of history"; exit 1; }
reset=$(sed -n 's/^private val RESET_MODES_FOR_NEW_SESSION = "\(.*\)"\.toByteArray()$/\1/p' "$session")
test -n "$reset" || { echo "Cannot read the Android Session reset"; exit 1; }

curl -fsSL "https://codeload.github.com/connectbot/termlib/tar.gz/$source_commit" -o "$tmp/source.tar.gz"
tar -xzf "$tmp/source.tar.gz" -C "$tmp" "termlib-$source_commit/lib/src/main/cpp/libvterm"
libvterm="$tmp/termlib-$source_commit/lib/src/main/cpp/libvterm"
# Pin the names and bytes of the sources and headers, independent of the archive.
actual_sha256=$(
    cd "$libvterm"
    test -z "$(find include src ! -type d ! -type f -print)" || exit 1
    find include src -type f -exec shasum -a 256 {} + | LC_ALL=C sort | shasum -a 256 | cut -d' ' -f1
)
test "$actual_sha256" = "$source_sha256" ||
    { echo "libvterm sources differ from the pinned contents"; exit 1; }
cc -std=c99 -O1 -DVTERM_STATIC -I"$libvterm/include" \
    termlib/check-session.c "$libvterm"/src/*.c -o "$tmp/check-session"
"$tmp/check-session" "$(printf '%b' "$reset")"
