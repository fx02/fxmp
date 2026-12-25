#!/usr/bin/env bash
# Builds the macOS app (Swift, AppKit) into apple/build/fxmp.app: universal
# (arm64 + x86_64), macOS 10.13 and later, ad-hoc signed with the identifier
# hr.pvt.fxmp (as the Tauri app was, so macOS keeps its permissions).
#   scripts/build-macos-native.sh            core + app (release)
#   scripts/build-macos-native.sh --no-core  app only, over the existing core build
#   scripts/build-macos-native.sh --debug    DEBUG build: bundle id hr.pvt.fxmp.dev,
#                                            its own data (FXMP_NATIVE_DATA_DIR and
#                                            FXMP_NATIVE_KEYCHAIN_SERVICE are honoured)
#   scripts/build-macos-native.sh --profile  as --debug, but optimized: for measuring
# Runs the Swift logic tests first. scripts/package-macos.sh makes the DMG.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

build_core=1
swift_flags=(-O)
bundle_id=hr.pvt.fxmp
for arg in "$@"; do
    case "$arg" in
        --no-core) build_core=0 ;;
        --debug) swift_flags=(-Onone -g -D DEBUG); bundle_id=hr.pvt.fxmp.dev ;;
        --profile) swift_flags=(-O -g -D DEBUG); bundle_id=hr.pvt.fxmp.dev ;;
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
    -framework IOKit -framework Metal -framework MetalKit -framework QuartzCore)

for arch in arm64 x86_64; do
    echo "== swiftc $arch (macOS $minos)"
    xcrun swiftc "${swift_flags[@]}" -file-prefix-map "$HOME=~" -swift-version 5 -target "$arch-apple-macosx$minos" \
        -module-name fxmp -I "$slice/Headers" -L "$slice" -lfxmp_apple "${frameworks[@]}" \
        -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
        -Xlinker -dead_strip \
        "$root/apple/Generated/FxmpCore.swift" "$macos"/Sources/Logic/*.swift "$macos"/Sources/App/*.swift \
        -o "$objects/fxmp-$arch"
done
lipo -create "$objects/fxmp-arm64" "$objects/fxmp-x86_64" -output "$app/Contents/MacOS/fxmp"
strip -x "$app/Contents/MacOS/fxmp" 2>/dev/null || true
if [ "$bundle_id" = hr.pvt.fxmp ]; then scripts/check-private-paths.sh "$app/Contents/MacOS/fxmp"; fi

sed -e "s/@VERSION@/$version/g" -e "s/@BUNDLE_ID@/$bundle_id/g" -e "s/@COMMIT@/$commit/g" -e "s/@BUILD_DATE@/$build_date/g" "$macos/Info.plist" > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$app/Contents/PkgInfo"
cp ui/locales/en.json ui/locales/hr.json "$app/Contents/Resources/locales/"
cp ui/third-party-licenses.txt LICENSE "$app/Contents/Resources/"
cp "$macos/Resources/visual.metal" "$app/Contents/Resources/"
cp src-tauri/icons/icon.icns "$app/Contents/Resources/AppIcon.icns"
# The menu bar icon (a template image), the Tauri tray's.
cp src-tauri/icons/tray-next.png src-tauri/icons/tray-next@2x.png "$app/Contents/Resources/"

echo "== Swift runtime for macOS before 10.14.4"
# The system's /usr/lib/swift is used where it exists; these copies only on older macOS.
xcrun swift-stdlib-tool --copy --platform macosx \
    --scan-executable "$app/Contents/MacOS/fxmp" \
    --destination "$app/Contents/Frameworks" --strip-bitcode
ls "$app/Contents/Frameworks"
[ -n "$(ls -A "$app/Contents/Frameworks")" ] || rmdir "$app/Contents/Frameworks"

echo "== sign (ad hoc, identifier $bundle_id)"
# The Swift runtime copies keep their own identifiers; the app gets the bundle id.
if [ -d "$app/Contents/Frameworks" ]; then
    codesign --force --sign - "$app"/Contents/Frameworks/*
fi
codesign --force --sign - --identifier "$bundle_id" "$app"
codesign --verify --deep --strict "$app"
codesign -dv "$app" 2>&1 | grep '^Identifier='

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
