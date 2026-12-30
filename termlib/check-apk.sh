#!/usr/bin/env bash
# Checks the debug APK, or the debug-based one given as an argument, against the published termlib:
# the native libraries are untouched, each class is there once, and the Kotlin side still matches
# what the native side looks up by name.
# First: ./gradlew assembleDebug (and assembleTrial for app/build/outputs/apk/trial/app-trial.apk).
# Needs JAVA_HOME, ANDROID_HOME and network access.
#
# On a machine with an NDK the Android Gradle Plugin may strip the libraries, and their sums differ.
set -euo pipefail
apk=
[ $# -eq 0 ] || apk=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
export LC_ALL=C
cd "$(dirname "$0")/.."
version=$(sed -n 's/^termlib = "\(.*\)"$/\1/p' gradle/libs.versions.toml)
aar_sha=$(sed -n 's/^val aarSha256 = "\(.*\)"$/\1/p' termlib/build.gradle.kts)
apk=${apk:-app/build/outputs/apk/debug/app-debug.apk}
ours=termlib/build/intermediates/runtime_library_classes_jar/debug/bundleLibRuntimeToJarDebug/classes.jar
dexdump=$(ls "$ANDROID_HOME"/build-tools/*/dexdump | tail -1)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
fail() { echo "FAILED: $1"; exit 1; }

curl -sSfo "$tmp/termlib.aar" "https://repo1.maven.org/maven2/org/connectbot/termlib/$version/termlib-$version.aar"
[ "$(sha "$tmp/termlib.aar")" = "$aar_sha" ] || fail "the AAR's checksum"
mkdir "$tmp/aar" "$tmp/apk"
unzip -q "$tmp/termlib.aar" -d "$tmp/aar"
unzip -q "$apk" 'classes*.dex' 'lib/*' -d "$tmp/apk"

echo "Native libraries, APK against AAR"
for so in "$tmp"/aar/jni/*/libjni_cb_term.so; do
  abi=$(basename "$(dirname "$so")")
  [ "$(sha "$so")" = "$(sha "$tmp/apk/lib/$abi/libjni_cb_term.so")" ] || fail "$abi differs"
  echo "  $abi $(sha "$so")"
done

echo "Classes in the APK"
for dex in "$tmp"/apk/classes*.dex; do "$dexdump" "$dex"; done 2>/dev/null |
  sed -n "s/.*Class descriptor.*'\(Lorg\/connectbot\/terminal\/.*\)'.*/\1/p" | sort > "$tmp/classes"
[ -s "$tmp/classes" ] || fail "no termlib class found"
[ -z "$(uniq -d "$tmp/classes")" ] || fail "a class is there twice"
echo "  $(wc -l < "$tmp/classes" | tr -d ' ') termlib classes, each one once"

echo "What the Kotlin and native sides expect of each other"
members() { "$JAVA_HOME/bin/javap" -s -p -constants -cp "$1" "org.connectbot.terminal.$2" | grep -v Compiled | sort; }
for class in TerminalNative TerminalCallbacks TermRect CursorPosition TerminalProperty \
  'TerminalProperty$BoolValue' 'TerminalProperty$IntValue' 'TerminalProperty$ColorValue' CellData; do
  members "$tmp/aar/classes.jar" "$class" > "$tmp/a"
  members "$ours" "$class" > "$tmp/b"
  cmp -s "$tmp/a" "$tmp/b" || fail "$class changed"
done
echo "  9 classes unchanged"
"$JAVA_HOME/bin/javap" -p -cp "$ours" org.connectbot.terminal.TerminalNative |
  sed -n 's/.* native .* \(native[A-Za-z]*\)(.*/Java_org_connectbot_terminal_TerminalNative_\1/p' | sort > "$tmp/declared"
[ -s "$tmp/declared" ] || fail "no native function found"
for so in "$tmp"/apk/lib/*/libjni_cb_term.so; do
  strings -a "$so" | grep -E '^Java_[A-Za-z_]+$' | sort -u | cmp -s - "$tmp/declared" || fail "native functions of $so"
done
echo "  $(wc -l < "$tmp/declared" | tr -d ' ') native functions, same names in every library"
echo "All good."
