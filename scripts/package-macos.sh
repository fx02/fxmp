#!/usr/bin/env bash
# Builds the macOS app (scripts/build-macos-native.sh, release) and packs it
# into a drag-to-install disk image like the Tauri one:
#   apple/build/dmg/fxmp_<version>_universal.dmg
# with fxmp.app, an Applications link and the app icon as the volume icon.
# Then checks the image: signature identifier, architectures, minimum macOS
# and version of the app inside it.
#   scripts/package-macos.sh            core + app + image
#   scripts/package-macos.sh --no-core  over the existing core build
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

build_args=()
for arg in "$@"; do
    case "$arg" in
        --no-core) build_args+=(--no-core) ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

scripts/build-macos-native.sh ${build_args[@]+"${build_args[@]}"}

app="$root/apple/build/fxmp.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
out="$root/apple/build/dmg"
dmg="$out/fxmp_${version}_universal.dmg"
work="$(mktemp -d "${TMPDIR:-/tmp}/fxmp-dmg.XXXXXX")"
mount="$work/mount"
cleanup() {
    # Still mounted after a failure: detach (an error here only means it was not).
    hdiutil detach "$mount" -quiet 2>/dev/null || hdiutil detach "$mount" -force -quiet 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
# hdiutil now and then fails with "Resource busy" (CI runners): try again.
retry() {
    local attempt
    for attempt in 1 2 3; do
        "$@" && return 0
        echo "retrying ($attempt): $1 $2" >&2
        sleep 5
    done
    return 1
}

echo "== disk image $dmg"
stage="$work/stage"
mkdir -p "$stage" "$out" "$mount"
ditto "$app" "$stage/fxmp.app"
ln -s /Applications "$stage/Applications"
rm -f "$dmg"
# Writable first, for the volume icon; then compressed.
retry hdiutil create -quiet -volname fxmp -srcfolder "$stage" -fs HFS+ -format UDRW -ov "$work/rw.dmg"
retry hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$mount" "$work/rw.dmg"
cp "$app/Contents/Resources/AppIcon.icns" "$mount/.VolumeIcon.icns"
if command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$mount"
else
    echo "note: SetFile not found; the volume keeps the default icon" >&2
fi
retry hdiutil detach -quiet "$mount"
retry hdiutil convert -quiet "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$dmg"

echo "== check the image"
hdiutil verify -quiet "$dmg"
retry hdiutil attach -quiet -nobrowse -noautoopen -readonly -mountpoint "$mount" "$dmg"
fail() { echo "error: $*" >&2; exit 1; }
inside="$mount/fxmp.app"
[ -d "$inside" ] || fail "no fxmp.app in the image"
[ "$(readlink "$mount/Applications")" = /Applications ] || fail "no Applications link in the image"
identifier="$(codesign -dv "$inside" 2>&1 | sed -n 's/^Identifier=//p')"
[ "$identifier" = hr.pvt.fxmp ] || fail "signature identifier is '$identifier'"
codesign --verify --deep --strict "$inside" || fail "the signature does not verify"
binary="$inside/Contents/MacOS/fxmp"
archs="$(lipo -archs "$binary")"
for arch in x86_64 arm64; do
    case " $archs " in *" $arch "*) ;; *) fail "no $arch in '$archs'" ;; esac
done
minos() {
    otool -arch "$1" -l "$binary" | awk '
        /cmd LC_BUILD_VERSION/ {b = 1} b && /minos/ {print $2; exit}
        /cmd LC_VERSION_MIN_MACOSX/ {v = 1} v && /^ *version/ {print $2; exit}'
}
[ "$(minos x86_64)" = 10.13 ] || fail "x86_64 minos is $(minos x86_64)"
[ "$(minos arm64)" = 11.0 ] || fail "arm64 minos is $(minos arm64)"
plist="$inside/Contents/Info.plist"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = hr.pvt.fxmp ] || fail "bundle id"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" = "$version" ] || fail "version"
echo "fxmp.app: identifier $identifier, $archs, minos x86_64 $(minos x86_64) / arm64 $(minos arm64), version $version"
hdiutil detach -quiet "$mount"
du -h "$dmg"
echo "== done: $dmg"
