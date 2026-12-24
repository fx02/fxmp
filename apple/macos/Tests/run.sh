#!/usr/bin/env bash
# Builds and runs the tests of the native app's pure Swift logic (no core needed).
set -euo pipefail

macos="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$macos/../.." && pwd)"
out="$root/apple/build/tests"
mkdir -p "$out"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx10.13" \
    "$macos"/Sources/Logic/*.swift "$macos/Tests/main.swift" -o "$out/LogicTests"
"$out/LogicTests" "$root/ui/locales"
