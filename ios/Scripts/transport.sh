#!/bin/bash
# Build ios/Transport for Swift on this Mac, with everything downloaded inside WORK.
#   transport.sh WORK product   framework for a device, as the app ships it
#   transport.sh WORK simulator framework for the simulator, with the production transport
#   transport.sh WORK test      framework for the simulator, with the way to the test server, and
#                               the server itself in WORK/testserver
# The result replaces ios/Packages/TransportBridge/build/Transport.xcframework, ignored by Git.
set -euo pipefail
work=$(cd "$1" && pwd)
kind=$2
ios=$(cd "$(dirname "$0")/.." && pwd)
version=1.27.4
case "$(uname -m)" in
    arm64) arch=arm64 checksum=91a44a2b8a716600ad94a4f143e156116620db8828086a6e3602291be9bd0bb4 ;;
    x86_64) arch=amd64 checksum=2b799377704ef12db39bd254995d5c348c9cc8d86562ca817724390e56c38f43 ;;
    *) echo "No Go for $(uname -m)" >&2; exit 1 ;;
esac

# Nothing from the account is read or written: no Go of its own, no settings, no shared cache.
unset GOROOT GOWORK GOPROXY GOSUMDB GONOSUMDB GONOSUMCHECK GOPRIVATE GOINSECURE GOEXPERIMENT
export GOENV=off GOTOOLCHAIN=local GOFLAGS=-modcacherw
export GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod" GOCACHE="$work/gocache" GOBIN="$work/gobin"
export GOTMPDIR="$work" TMPDIR="$work" PATH="$work/go/bin:$work/gobin:$PATH"

cd "$ios/Transport"
[[ $(sed -n 's/^go //p' go.mod) == "$version" ]] || { echo "go.mod and transport.sh name different versions of Go" >&2; exit 1; }
if [[ ! -x "$GOBIN/gomobile" ]]; then
    archive="$work/go.tar.gz"
    curl -fsSL --retry 3 "https://go.dev/dl/go$version.darwin-$arch.tar.gz" -o "$archive"
    echo "$checksum  $archive" | shasum -a 256 -c -
    tar -xzf "$archive" -C "$work"
    rm "$archive"
    bash prepare.sh
    # go.sum fixes both tools and all that they use.
    go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
fi

output="$ios/Packages/TransportBridge/build/Transport.xcframework"
mkdir -p "$(dirname "$output")"
rm -rf "$output"
case $kind in
    product) options=(-target=ios/arm64) ;;
    simulator) options=(-target="iossimulator/$arch")
        go build -trimpath -o "$work/testserver" ./testserver ;;
    test)
        options=(-target="iossimulator/$arch" -tags=tailtermtest)
        go build -trimpath -o "$work/testserver" ./testserver ;;
    *) echo "Unknown kind $kind" >&2; exit 2 ;;
esac
# Generated modules have no go.sum: Go checks them against sum.golang.org.
gomobile bind "${options[@]}" -trimpath -iosversion=26.0 -o "$output" .
header=$(find "$output" -name Transport.objc.h)
if [[ $kind != test ]]; then diff -u "$ios/../contracts/Transport/Transport.objc.h" "$header"; fi
