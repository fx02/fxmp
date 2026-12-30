#!/usr/bin/env bash
# Builds the Android app (android/, Android 8+): the Rust core as a shared library
# with its Kotlin interface (UniFFI), then the APK.
#
#   scripts/build-android.sh [output.apk]    arm64 and armv7, signed
#   scripts/build-android.sh --debug         arm64, installs beside the real app
#
# Needs JDK 17, the Android SDK with NDK 27 and, for the signed one, a key outside
# the repository: FXMP_ANDROID_KEYS (default ~/Documents/PVT/fxmp-keys) holds
# fxmp-release.jks (alias "fxmp") and password.txt. Keep that key: an update
# must be signed with the same one, or Android refuses to install it.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
debug=
if [[ "${1:-}" == --debug ]]; then debug=1; shift; fi
keys="${FXMP_ANDROID_KEYS:-$HOME/Documents/PVT/fxmp-keys}"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export NDK_HOME="${NDK_HOME:-$(ls -d "$ANDROID_HOME"/ndk/* | sort -V | tail -1)}"
export PATH="$JAVA_HOME/bin:$PATH"
target_dir="${CARGO_TARGET_DIR:-$root/target}"
version="$(sed -n 's/^version = "\(.*\)"/\1/p' crates/apple/Cargo.toml | head -1)"
out="${1:-$target_dir/fxmp_${version}_android.apk}"
if [[ -z "$debug" ]]; then
  for f in fxmp-release.jks password.txt; do
    [[ -f "$keys/$f" ]] || { echo "missing $keys/$f" >&2; exit 1; }
  done
fi

# uniffi-bindgen reads the symbols; llvm-strip takes them out afterwards.
export CARGO_PROFILE_RELEASE_STRIP=false
export RUSTC_WRAPPER="$root/scripts/rustc-remap.sh"
export FXMP_COMMIT="${FXMP_COMMIT:-$(git rev-parse --short HEAD)}" FXMP_DATE="${FXMP_DATE:-$(date +%F)}"
llvm="$(echo "$NDK_HOME"/toolchains/llvm/prebuilt/*/bin)"
generated="$root/android/app/generated"
rm -rf "$generated"
mkdir -p "$generated/kotlin" "$generated/assets/locales"
cp ui/locales/{en,hr}.json "$generated/assets/locales/"
cp ui/third-party-licenses.txt "$generated/assets/"

# <Rust target> <clang's name for it> <Android's name for it>
core() {
  local target="$1" clang="$llvm/$2" abi="$3" name
  name="$(echo "$target" | tr - _)"
  export "CC_$name=$clang-clang" "CXX_$name=$clang-clang++" "AR_$name=$llvm/llvm-ar"
  export "CARGO_TARGET_$(echo "$name" | tr '[:lower:]' '[:upper:]')_LINKER=$clang-clang"
  # 16 KB pages: Android 15 and later may use them.
  cargo rustc --release -p fxmp-apple --lib --crate-type cdylib --target "$target" --target-dir "$target_dir" \
    -- -C link-arg=-Wl,-z,max-page-size=16384
  mkdir -p "$generated/jniLibs/$abi"
  "$llvm/llvm-strip" "$target_dir/$target/release/libfxmp_apple.so" -o "$generated/jniLibs/$abi/libfxmp_apple.so"
  scripts/check-private-paths.sh "$generated/jniLibs/$abi/libfxmp_apple.so"
}
core aarch64-linux-android aarch64-linux-android26 arm64-v8a
[[ -n "$debug" ]] || core armv7-linux-androideabi armv7a-linux-androideabi26 armeabi-v7a

cargo run -q -p uniffi-bindgen --target-dir "$target_dir" -- generate --language kotlin --no-format \
  --out-dir "$generated/kotlin" "$target_dir/aarch64-linux-android/release/libfxmp_apple.so"

if [[ -n "$debug" ]]; then
  (cd android && ./gradlew --console=plain -q testDebugUnitTest assembleDebug)
  echo android/app/build/outputs/apk/debug/app-debug.apk
  exit
fi
(cd android && ./gradlew --console=plain -q testDebugUnitTest assembleRelease)
build_tools="$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)"
aligned="$(mktemp -t fxmp-aligned.XXXXXX)"
"$build_tools/zipalign" -f -P 16 4 android/app/build/outputs/apk/release/app-release-unsigned.apk "$aligned"
"$build_tools/apksigner" sign --ks "$keys/fxmp-release.jks" --ks-key-alias fxmp \
  --ks-pass "file:$keys/password.txt" --out "$out" "$aligned"
rm -f "$aligned"
"$build_tools/apksigner" verify "$out"
echo "$out"
