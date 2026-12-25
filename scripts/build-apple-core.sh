#!/usr/bin/env bash
# Builds the Rust core for the native Apple apps:
#   apple/build/FxmpCore.xcframework  universal macOS static library + C headers
#   apple/Generated/FxmpCore.swift    the Swift bindings (UniFFI)
# Both are generated (ignored by git); run this after every change to
# crates/apple or crates/app. macOS slice only for now (arm64 + x86_64).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-10.13}"
# A target folder of its own: cargo does not rebuild for another deployment
# target, so objects the Tauri build made for macOS 12 would be reused.
target_dir="$root/target/apple-$MACOSX_DEPLOYMENT_TARGET"
targets=(aarch64-apple-darwin x86_64-apple-darwin)
export RUSTC_WRAPPER="$root/scripts/rustc-remap.sh"
lib=libfxmp_apple.a
build="$root/apple/build"
generated="$root/apple/Generated"

for target in "${targets[@]}"; do
    echo "== cargo build $target (MACOSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET)"
    cargo build --release -p fxmp-apple --target "$target" --target-dir "$target_dir"
done

rm -rf "$build" "$generated"
mkdir -p "$build/lib" "$build/headers" "$generated"

echo "== lipo"
inputs=()
for target in "${targets[@]}"; do
    inputs+=("$target_dir/$target/release/$lib")
done
lipo -create "${inputs[@]}" -output "$build/lib/$lib"
lipo -info "$build/lib/$lib"

echo "== deployment target of the objects"
# Every object must run on the deployment target; arm64 Macs start at 11.0.
newer_than() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" != "$2" ]; }
for arch in x86_64 arm64; do
    floor="$MACOSX_DEPLOYMENT_TARGET"
    if [ "$arch" = arm64 ] && newer_than 11.0 "$floor"; then floor=11.0; fi
    versions="$(otool -arch "$arch" -l "$build/lib/$lib" | awk '
        /cmd LC_BUILD_VERSION/ {b = 1} b && /minos/ {print $2; b = 0}
        /cmd LC_VERSION_MIN_MACOSX/ {v = 1} v && /^ *version/ {print $2; v = 0}' | sort -V | uniq -c)"
    echo "$arch (objects, minimum macOS):"
    echo "$versions"
    newest="$(echo "$versions" | awk '{print $2}' | tail -1)"
    if newer_than "$newest" "$floor"; then
        echo "error: $arch objects need macOS $newest, more than $floor" >&2
        exit 1
    fi
done

echo "== uniffi-bindgen (Swift)"
cargo build -p uniffi-bindgen
./target/debug/uniffi-bindgen generate --language swift \
    --out-dir "$build/bindings" "$target_dir/aarch64-apple-darwin/release/$lib"
mv "$build/bindings/FxmpCore.swift" "$generated/"
cp "$build/bindings/FxmpCoreFFI.h" "$build/headers/"
# Xcode and swiftc find a module by the name module.modulemap in a header folder.
cp "$build/bindings/FxmpCoreFFI.modulemap" "$build/headers/module.modulemap"

echo "== xcframework"
xcodebuild -create-xcframework \
    -library "$build/lib/$lib" -headers "$build/headers" \
    -output "$build/FxmpCore.xcframework"

echo "== done"
echo "  $build/FxmpCore.xcframework"
echo "  $generated/FxmpCore.swift"
