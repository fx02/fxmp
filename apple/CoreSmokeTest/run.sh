#!/usr/bin/env bash
# Builds the smoke test against apple/build/FxmpCore.xcframework (run
# scripts/build-apple-core.sh first) for arm64 (macOS 11) and x86_64
# (macOS 10.13, run under Rosetta on Apple Silicon) and runs both.
set -euo pipefail

apple="$(cd "$(dirname "$0")/.." && pwd)"
slice="$apple/build/FxmpCore.xcframework/macos-arm64_x86_64"
out="$apple/build/smoke"
mkdir -p "$out"

frameworks=(-framework Security -framework CoreFoundation -framework CoreAudio
    -framework AudioToolbox -framework AudioUnit -framework AppKit
    -framework SystemConfiguration -framework IOKit)

for spec in arm64:11.0 x86_64:10.13; do
    arch="${spec%%:*}"
    minos="${spec#*:}"
    echo "== $arch (macOS $minos)"
    xcrun swiftc -O -target "$arch-apple-macosx$minos" \
        -I "$slice/Headers" -L "$slice" -lfxmp_apple "${frameworks[@]}" \
        "$apple/Generated/FxmpCore.swift" "$apple/CoreSmokeTest/main.swift" \
        -o "$out/CoreSmokeTest-$arch"
    vtool -show-build "$out/CoreSmokeTest-$arch" | awk '/minos|^ *version/{print "binary " $1 " " $2; exit}'
    arch "-$arch" "$out/CoreSmokeTest-$arch"
done
