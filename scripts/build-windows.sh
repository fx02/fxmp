#!/usr/bin/env bash
# Builds the Windows installer and the portable zip on a Mac (cross-build).
#   scripts/build-windows.sh [output folder, default target/windows]
# Needs: brew install llvm lld makensis; cargo install cargo-xwin;
# rustup target add x86_64-pc-windows-msvc. The first run downloads Microsoft's
# SDK (cargo-xwin accepts its licence for you). No .msi: that needs Windows.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="${1:-$root/target/windows}"
version="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' src-tauri/tauri.conf.json | head -1)"
export PATH="/opt/homebrew/opt/llvm/bin:/opt/homebrew/opt/lld/bin:$HOME/.cargo/bin:$PATH"
export RUSTC_WRAPPER="$root/scripts/rustc-remap.sh"
target=x86_64-pc-windows-msvc
cargo tauri build --runner cargo-xwin --target "$target" --bundles nsis
release="$root/target/$target/release"
scripts/check-private-paths.sh "$release/fxmp.exe"
mkdir -p "$out"
cp "$release/bundle/nsis/fxmp_${version}_x64-setup.exe" "$out/"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/fxmp/fxmp-data"
cp "$release/fxmp.exe" "$stage/fxmp/"
# A file, so the zip keeps the folder.
echo "fxmp keeps its settings, library and log in this folder. Delete the folder to use the installed app's data instead." > "$stage/fxmp/fxmp-data/README.txt"
zip="$out/fxmp_${version}_x64_portable.zip"
rm -f "$zip"
(cd "$stage" && zip -qr "$zip" fxmp)
echo "== done: $out"
