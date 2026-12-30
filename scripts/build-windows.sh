#!/usr/bin/env bash
# Builds the Windows app (crates/desktop) on a Mac, as an installer and a portable
# zip (cross-build).
#   scripts/build-windows.sh [output folder, default target/windows]
# Needs: brew install llvm lld makensis; cargo install cargo-xwin tauri-cli;
# rustup target add x86_64-pc-windows-msvc. The first run downloads Microsoft's
# SDK (cargo-xwin accepts its licence for you). No .msi: that needs Windows.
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
mkdir -p "$stage/fxmp/fxmp-data" "$out"
cp "$exe" "$stage/fxmp/fxmp.exe"
# A file, so the zip keeps the folder.
echo "fxmp keeps its settings, library and log in this folder. Delete the folder to use the installed app's data instead." > "$stage/fxmp/fxmp-data/README.txt"
zip="$out/fxmp_${version}_x64_portable.zip"
rm -f "$zip"
(cd "$stage" && zip -qr "$zip" fxmp)
# Tauri's installer around this exe, named fxmp.exe: it takes the place of an
# installed Tauri build, with its shortcuts, start at login and uninstaller (and the
# other way round). It warns that the exe has no Tauri bundle type: right.
bundle="$(mktemp -d)"
trap 'rm -rf "$stage" "$bundle"' EXIT
mkdir -p "$bundle/$target/release"
cp "$exe" "$bundle/$target/release/fxmp.exe"
CARGO_TARGET_DIR="$bundle" cargo tauri bundle --target "$target" --bundles nsis \
  --config '{"bundle":{"windows":{"webviewInstallMode":{"type":"skip"}}}}'
cp "$bundle/$target/release/bundle/nsis/fxmp_${version}_x64-setup.exe" "$out/"
echo "== done: $out"
