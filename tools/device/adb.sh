#!/usr/bin/env bash
# Guarded adb helper for checks on the owner's phone.
#
# Usage: ADB_SERIAL=<address:port> tools/device/adb.sh <command> [args]
#   state                  print wakefulness, keyguard and the focused window
#   see                    dump the UI and list its labelled and clickable nodes with dp sizes
#   dump <name>            save the UI dump to $DEVICE_OUT/<name>.xml
#   shot <name>            save $DEVICE_OUT/<name>.png (full size, for measuring), <name>.xml,
#                          and <name>.s.png (540 px wide, for reading); prints the small copy's path
#   tap <x> <y>            tap at pixel coordinates
#   tapt <label> [n]       tap the centre of the n-th node (default 1) whose text or description is <label>
#   text <string>          type text literally (spaces, apostrophes and %s allowed)
#   key <keycode>          send a key event, e.g. KEYCODE_BACK
#   swipe x1 y1 x2 y2 ms   swipe
#
# Input commands, dumps and screenshots refuse to run unless the phone is awake, unlocked and the
# app APP names (or a popup it owns) has focus. ALLOW=chooser also accepts the system app chooser, and
# ALLOW=drive the Google Drive PDF viewer.
#
# Environment:
#   ADB_SERIAL  required; the address:port shown under Wireless debugging (it changes when toggled)
#   APP         tailterm (default), or trial for the trial copy "Tailterm teste"
#   ADB         default $ANDROID_HOME/platform-tools/adb (run through `mise x --` for ANDROID_HOME)
#   DEVICE_OUT  default ${TMPDIR:-/tmp}/tailterm-device; dumps and screenshots go here
set -euo pipefail
umask 077

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
: "${ADB_SERIAL:?set ADB_SERIAL to the phone address:port}"
ADB=${ADB:-${ANDROID_HOME:?set ANDROID_HOME or ADB; run through mise x --}/platform-tools/adb}
OUT=${DEVICE_OUT:-${TMPDIR:-/tmp}/tailterm-device}
case "${APP:-tailterm}" in
  tailterm) PACKAGE=tech.intrador.tailterm ;;
  trial) PACKAGE=tech.intrador.tailterm.teste ;;
  *) echo "STOP: APP must be tailterm or trial, not $APP" >&2; exit 1 ;;
esac
mkdir -p "$OUT"
if [[ ! -O $OUT ]]; then
  echo "STOP: $OUT is not owned by this user" >&2
  exit 1
fi
chmod 700 "$OUT"
A=("$ADB" -s "$ADB_SERIAL")

state() {
  local power window
  power=$("${A[@]}" shell dumpsys power)
  window=$("${A[@]}" shell dumpsys window)
  grep -m1 -o 'mWakefulness=[A-Za-z]*' <<<"$power" || true
  grep -m1 -o 'isKeyguardShowing=[a-z]*' <<<"$window" || true
  grep -m1 mCurrentFocus <<<"$window" | sed 's/^ *//'
}

guard() {
  local power window focus focused owner package uid expected user focused_app component
  power=$("${A[@]}" shell dumpsys power)
  window=$("${A[@]}" shell dumpsys window)
  focus=$(grep -m1 mCurrentFocus <<<"$window" || true)
  if [[ $power != *mWakefulness=Awake* || $window != *isKeyguardShowing=false* ]]; then
    echo "STOP: the phone is asleep or locked" >&2
    exit 3
  fi
  # The window title in mCurrentFocus is app-controlled, so it proves nothing. Use the window id to
  # find the owner the system recorded for that window in WINDOW MANAGER WINDOWS.
  if [[ $focus =~ mCurrentFocus=Window\{([0-9a-f]+)\ u[0-9]+ ]]; then
    focused=${BASH_REMATCH[1]}
  else
    echo "STOP: no focused window: $focus" >&2
    exit 4
  fi
  owner=$(awk -v id="$focused" 'index($0, "Window{" id " ") && /Window #[0-9]+ Window/ {found = 1; next}
    found && /mOwnerUid=/ {print; exit}' <<<"$window")
  uid=
  package=
  if [[ $owner =~ mOwnerUid=([0-9]+) ]]; then uid=${BASH_REMATCH[1]}; fi
  if [[ $owner =~ package=([^[:space:]]+) ]]; then package=${BASH_REMATCH[1]}; fi
  if [[ -z $uid || -z $package || ! $package =~ ^[a-zA-Z0-9_.]+$ ]]; then
    echo "STOP: cannot identify the focused window's owner: $focus" >&2
    exit 4
  fi
  # Android 12-13 hosts the chooser in the `android` package, so identify it by the system-reported
  # activity component, never by the window title.
  focused_app=$(grep -m1 mFocusedApp= <<<"$window" || true)
  if [[ $focused_app =~ mFocusedApp=ActivityRecord\{[^}]*\ u[0-9]+\ ([^ ]+) ]]; then
    component=${BASH_REMATCH[1]}
  else
    component=
  fi
  case "$package" in
    "$PACKAGE") ;;
    com.android.intentresolver)
      [[ ${ALLOW:-} == chooser ]] || { echo "STOP: chooser has focus; set ALLOW=chooser: $focus" >&2; exit 4; } ;;
    android)
      if [[ $component == android/com.android.internal.app.ChooserActivity ]]; then
        [[ ${ALLOW:-} == chooser ]] || { echo "STOP: chooser has focus; set ALLOW=chooser: $focus" >&2; exit 4; }
      else
        echo "STOP: focus is not Tailterm's: $focus" >&2; exit 4
      fi ;;
    com.google.android.apps.docs)
      [[ ${ALLOW:-} == drive ]] || { echo "STOP: Drive has focus; set ALLOW=drive: $focus" >&2; exit 4; } ;;
    *) echo "STOP: focus is not Tailterm's: $focus" >&2; exit 4 ;;
  esac
  # The package name is app-settable too, so also require the owner UID the system assigned to it.
  # `cmd package` prints the full UID for the window's Android user on both old and new releases;
  # consume all of it so the producer cannot take a broken pipe under pipefail.
  user=$((uid / 100000))
  if ! expected=$("${A[@]}" shell cmd package list packages -U --user "$user" "$package" |
    awk -v p="$package" '$1 == "package:" p {gsub(/\r/, "", $2); sub(/^uid:/, "", $2); found = $2}
      END {if (found != "") print found}'); then
    echo "STOP: cannot check $package on the phone" >&2
    exit 4
  fi
  if [[ -z $expected ]]; then
    echo "STOP: cannot find the owner of $package on the phone" >&2
    exit 4
  fi
  if [[ $uid != "$expected" ]]; then
    echo "STOP: focus is not Tailterm's: $focus" >&2
    exit 4
  fi
}

dump() {
  guard
  local remote="/data/local/tmp/tailterm-ui-$$.xml" tmp="$OUT/.$1.$$.xml" msg
  "${A[@]}" shell rm -f "$remote"
  # uiautomator dump exits 0 without writing when it times out, so require a new file and retrieve it
  # with pull, which reports a missing remote file.
  msg=$("${A[@]}" shell uiautomator dump "$remote" 2>&1) || {
    echo "STOP: uiautomator dump failed: $msg" >&2
    return 1
  }
  if ! "${A[@]}" pull "$remote" "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    echo "STOP: no UI dump from the phone: $msg" >&2
    return 1
  fi
  "${A[@]}" shell rm -f "$remote"
  if [[ ! -s $tmp ]]; then
    rm -f "$tmp"
    echo "STOP: the phone returned an empty UI dump${msg:+: $msg}" >&2
    return 1
  fi
  mv -f "$tmp" "$OUT/$1.xml"
}

density() {
  "${A[@]}" shell wm density | awk -F': ' '/Override density/ {o = $2} /Physical density/ {p = $2} END {print (o ? o : p) / 160}'
}

send_text() { # one literal argument to `input text`
  local quoted
  printf -v quoted "'%s'" "${1//\'/\'\\\'\'}"
  "${A[@]}" shell "input text $quoted"
}

type_text() { # literal text; split it so `input text` never sees "%s"
  local text=$1 head tail
  while [[ $text == *%s* ]]; do
    head=${text%%"%s"*}
    tail=${text#*"%s"}
    send_text "$head%"
    text="s$tail"
  done
  send_text "$text"
}

cmd=${1:?command; see the header of $0}
shift
case "$cmd" in
  state) state ;;
  see)
    dump _see
    python3 -I "$HERE/nodes.py" --density "$(density)" "$OUT/_see.xml" ;;
  dump)
    dump "${1:?name}"
    echo "$OUT/$1.xml" ;;
  shot)
    name=${1:?name}
    guard
    "${A[@]}" exec-out screencap -p >"$OUT/$name.png"
    dump "$name"
    ffmpeg -hide_banner -loglevel error -y -i "$OUT/$name.png" -vf scale=540:-1 "$OUT/$name.s.png"
    echo "$OUT/$name.s.png" ;;
  tap)
    guard
    "${A[@]}" shell input tap "${1:?x}" "${2:?y}" ;;
  tapt)
    dump _tapt
    read -r x y < <(python3 -I "$HERE/nodes.py" --find "${1:?label}" --nth "${2:-1}" "$OUT/_tapt.xml")
    echo "tap '$1' at $x $y"
    guard
    "${A[@]}" shell input tap "$x" "$y" ;;
  text)
    guard
    type_text "${1:?text}" ;;
  key)
    guard
    "${A[@]}" shell input keyevent "${1:?keycode}" ;;
  swipe)
    guard
    "${A[@]}" shell input swipe "$@" ;;
  *)
    echo "unknown command: $cmd; see the header of $0" >&2
    exit 1 ;;
esac
