#!/usr/bin/env bash
# Builds the native Windows app (crates/desktop, no web view) on a Mac, as a
# portable zip: a test build beside the one of scripts/build-windows.sh, which says
# what has to be installed.
#   scripts/build-windows-native.sh [output folder, default target/windows]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="${1:-$root/target/windows}"
version="$(sed -n 's/^version = "\(.*\)"/\1/p' crates/desktop/Cargo.toml | head -1)"
export PATH="/opt/homebrew/opt/llvm/bin:/opt/homebrew/opt/lld/bin:$HOME/.cargo/bin:$PATH"
export RUSTC_WRAPPER="$root/scripts/rustc-remap.sh"
target=x86_64-pc-windows-msvc
# The C runtime inside the exe: a PC without Microsoft's redistributable runs it.
export CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS="-C target-feature=+crt-static"
build="${CARGO_TARGET_DIR:-$root/target}/windows-native"
CARGO_TARGET_DIR="$build" cargo xwin build --release --locked -p fxmp-desktop --target "$target"
exe="$build/$target/release/fxmp-native.exe"
scripts/check-private-paths.sh "$exe"
if llvm-objdump -p "$exe" | grep -iE "DLL Name: (vcruntime|msvcp)"; then
  echo "the exe needs Microsoft's redistributable" >&2
  exit 1
fi
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/fxmp-native/fxmp-data" "$out"
cp "$exe" "$stage/fxmp-native/"
# A file, so the zip keeps the folder.
echo "fxmp keeps its settings, library and log in this folder. Delete the folder to use the installed app's data instead." > "$stage/fxmp-native/fxmp-data/README.txt"
zip="$out/fxmp-native_${version}_x64_portable.zip"
rm -f "$zip"
(cd "$stage" && zip -qr "$zip" fxmp-native)
echo "== done: $zip"
