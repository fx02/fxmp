#!/usr/bin/env bash
# Builds the native macOS app (Swift, AppKit) into apple/build/fxmp.app:
# universal (arm64 + x86_64), macOS 10.13 and later, ad-hoc signed.
#   scripts/build-macos-native.sh            core + app (release)
#   scripts/build-macos-native.sh --no-core  app only, over the existing core build
#   scripts/build-macos-native.sh --debug    DEBUG build (FXMP_NATIVE_DATA_DIR and
#                                            FXMP_NATIVE_KEYCHAIN_SERVICE are honoured)
# Runs the Swift logic tests first.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

build_core=1
swift_flags=(-O)
for arg in "$@"; do
    case "$arg" in
        --no-core) build_core=0 ;;
        --debug) swift_flags=(-Onone -g -D DEBUG) ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

if [ "$build_core" = 1 ]; then
    scripts/build-apple-core.sh
fi

macos="$root/apple/macos"
build="$root/apple/build"
slice="$build/FxmpCore.xcframework/macos-arm64_x86_64"
if [ ! -f "$slice/libfxmp_apple.a" ] || [ ! -f "$root/apple/Generated/FxmpCore.swift" ]; then
    echo "error: no core build; run without --no-core" >&2
    exit 1
fi
version="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' src-tauri/tauri.conf.json | head -1)"
minos=10.13
commit="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
build_date="$(date -u +%Y-%m-%d)"

echo "== logic tests"
"$macos/Tests/run.sh" | tail -1

app="$build/fxmp.app"
objects="$build/native-objects"
rm -rf "$app" "$objects"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/locales" "$app/Contents/Frameworks" "$objects"

frameworks=(-framework AppKit -framework MediaPlayer -framework Security -framework CoreFoundation
    -framework CoreAudio -framework AudioToolbox -framework AudioUnit -framework SystemConfiguration
    -framework IOKit)

for arch in arm64 x86_64; do
    echo "== swiftc $arch (macOS $minos)"
    xcrun swiftc "${swift_flags[@]}" -swift-version 5 -target "$arch-apple-macosx$minos" \
        -module-name fxmp -I "$slice/Headers" -L "$slice" -lfxmp_apple "${frameworks[@]}" \
        -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
        -Xlinker -dead_strip \
        "$root/apple/Generated/FxmpCore.swift" "$macos"/Sources/Logic/*.swift "$macos"/Sources/App/*.swift \
        -o "$objects/fxmp-$arch"
done
lipo -create "$objects/fxmp-arm64" "$objects/fxmp-x86_64" -output "$app/Contents/MacOS/fxmp"
strip -x "$app/Contents/MacOS/fxmp" 2>/dev/null || true

sed -e "s/@VERSION@/$version/g" -e "s/@COMMIT@/$commit/g" -e "s/@BUILD_DATE@/$build_date/g" "$macos/Info.plist" > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$app/Contents/PkgInfo"
cp ui/locales/en.json ui/locales/hr.json "$app/Contents/Resources/locales/"
cp src-tauri/icons/icon.icns "$app/Contents/Resources/AppIcon.icns"

echo "== Swift runtime for macOS before 10.14.4"
# The system's /usr/lib/swift is used where it exists; these copies only on older macOS.
xcrun swift-stdlib-tool --copy --platform macosx \
    --scan-executable "$app/Contents/MacOS/fxmp" \
    --destination "$app/Contents/Frameworks" --strip-bitcode
ls "$app/Contents/Frameworks"
[ -n "$(ls -A "$app/Contents/Frameworks")" ] || rmdir "$app/Contents/Frameworks"

echo "== sign (ad hoc)"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"

echo "== minimum macOS of the app binary"
for arch in arm64 x86_64; do
    printf '%s: minos ' "$arch"
    otool -arch "$arch" -l "$app/Contents/MacOS/fxmp" | awk '
        /cmd LC_BUILD_VERSION/ {b = 1} b && /minos/ {print $2; exit}
        /cmd LC_VERSION_MIN_MACOSX/ {v = 1} v && /^ *version/ {print $2; exit}'
done
lipo -info "$app/Contents/MacOS/fxmp"
du -sh "$app"
rm -rf "$objects"
echo "== done: $app"
