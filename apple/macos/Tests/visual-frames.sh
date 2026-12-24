#!/usr/bin/env bash
# Draws pictures of every effect of the visualization for a song, without a window:
#   apple/macos/Tests/visual-frames.sh <song> <folder> [width height] [effect …]
# Needs ffmpeg. To look at a changed effect, and to see what it costs.
set -euo pipefail

song="$1"; folder="$2"; shift 2
macos="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$macos/../.." && pwd)"
out="$root/apple/build/tests"
mkdir -p "$out" "$folder"
cargo build -q --release --manifest-path "$root/Cargo.toml" -p fxmp-core --example visual-dump
ffmpeg -loglevel error -t 60 -i "$song" -f f32le -ar 48000 -ac 2 - |
    "${CARGO_TARGET_DIR:-$root/target}/release/examples/visual-dump" > "$out/song.frames"
xcrun swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx10.13" \
    "$macos/Sources/Logic/Visual.swift" "$macos/Sources/App/VisualRenderer.swift" \
    "$macos/Tests/visual-frames.swift" -framework Metal -framework ImageIO -o "$out/visual-frames"
"$out/visual-frames" "$macos/Resources/visual.metal" "$out/song.frames" "$folder" "$@"
