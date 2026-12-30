#!/usr/bin/env bash
# Build and test every Swift package on Linux. A package that stops gets a few minutes, and the log
# then names it and the tests that were still open. The others run all the same.
# test-packages.sh [folder of packages]
set -euo pipefail

folder=${1:-ios/Packages}
scratch=${PACKAGE_SCRATCH:-/tmp/build}
build_limit=${PACKAGE_BUILD_LIMIT:-15m}
test_limit=${PACKAGE_TEST_LIMIT:-5m}
mkdir -p "$scratch"
echo "Cores: $(nproc)"

# Swift Testing writes "◇ Test name() started." and, later, "✔ Test name() passed after…".
still_open() {
  comm -23 \
    <(sed -nE 's/^[^ ]+ Test (.*) started\.$/\1/p' "$1" | grep -vE '^(run|case) ?' | sort -u) \
    <(sed -nE 's/^[^ ]+ Test (.*) (passed|failed) after .*/\1/p' "$1" |
      sed -E 's/ with [0-9]+ test cases?$//' | sort -u)
}

shopt -s nullglob
manifests=("$folder"/*/Package.swift)
if (( ${#manifests[@]} == 0 )); then
  echo "::error::No Swift packages found in $folder"
  exit 1
fi

failed=0
report() {
  echo "::error file=$manifest::$1"
  failed=1
}

for manifest in "${manifests[@]}"; do
  package=${manifest%/Package.swift}
  name=${package##*/}
  log=$scratch/$name.log
  echo "::group::$package"
  args=(--package-path "$package" --scratch-path "$scratch/$name")
  if ! timeout --kill-after=10 "$build_limit" swift package "${args[@]}" dump-package |
    timeout --kill-after=10 "$build_limit" swift ios/Scripts/check-platform.swift; then
    report "Missing or incompatible iOS deployment target, or no answer in $build_limit"
  fi
  args+=(-Xswiftc -warnings-as-errors)
  start=$SECONDS status=0
  timeout --kill-after=10 "$build_limit" swift build --build-tests "${args[@]}" || status=$?
  built=$SECONDS
  if (( status == 124 || status == 137 )); then
    report "The build of $package did not end in $build_limit"
  elif (( status != 0 )); then
    report "Build failed for $package"
  else
    timeout --kill-after=10 "$test_limit" swift test --skip-build "${args[@]}" 2>&1 | tee "$log" || status=$?
    if (( status == 124 || status == 137 )); then
      report "The tests of $package did not end in $test_limit"
      echo "Still open:"
      still_open "$log" | sed 's/^/  /'
    elif (( status != 0 )); then
      report "Tests failed for $package"
    fi
    # The public interface of PrivateRoute, checked against the modules just built.
    if [[ $name == RemoteScreen ]]; then
      if ! modules=$(timeout --kill-after=10 "$build_limit" swift build "${args[@]}" --show-bin-path); then
        report "No folder of modules for the client check of PrivateRoute, or no answer in $build_limit"
      elif ! timeout --kill-after=10 "$build_limit" bash contracts/PrivateRoute/check-client.sh "$modules/Modules"; then
        report "The client check of PrivateRoute failed"
      fi
    fi
  fi
  echo "::endgroup::"
  echo "$name: build $(( built - start )) s, tests $(( SECONDS - built )) s, status $status"
done
exit "$failed"
