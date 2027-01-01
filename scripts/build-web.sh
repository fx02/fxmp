#!/usr/bin/env bash
# The web version as Debian packages, for amd64 and arm64 (Debian 11 and newer),
# built in a Debian 11 container: needs only Docker.
#   scripts/build-web.sh <outdir>
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:?usage: $0 <outdir>}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
docker run --rm -v "$PWD:/src:ro" -v "$out:/out" \
    -v fxmp-web-cargo:/usr/local/cargo/registry -v fxmp-web-target:/target \
    -e CARGO_TARGET_DIR=/target -e OWNER="$(id -u):$(id -g)" \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
    rust:1-bullseye bash -euo pipefail -c '
host="$(dpkg --print-architecture)"
cross="gcc-x86-64-linux-gnu libc6-dev-amd64-cross"
[ "$host" = arm64 ] || cross="gcc-aarch64-linux-gnu libc6-dev-arm64-cross"
apt-get update -qq
apt-get install -y -qq --no-install-recommends $cross >/dev/null
version="$(sed -n "s/^version = \"\(.*\)\"/\1/p" /src/crates/web/Cargo.toml | head -1)"
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc
for arch in amd64 arm64; do
    cpu=x86_64; [ "$arch" = amd64 ] || cpu=aarch64
    target="$cpu-unknown-linux-gnu"
    (cd /src && rustup -q target add "$target" && cargo build --locked --release -p fxmp-web --target "$target")
    d="$(mktemp -d)"
    chmod 755 "$d"
    install -Dm755 "/target/$target/release/fxmp-web" "$d/usr/bin/fxmp-web"
    install -Dm644 /src/crates/web/debian/fxmp-web.service "$d/lib/systemd/system/fxmp-web.service"
    install -Dm644 /src/crates/web/debian/default "$d/etc/default/fxmp-web"
    install -Dm644 /src/LICENSE "$d/usr/share/doc/fxmp-web/copyright"
    install -Dm644 /src/ui/third-party-licenses.txt "$d/usr/share/doc/fxmp-web/third-party-licenses.txt"
    mkdir "$d/DEBIAN"
    install -m755 /src/crates/web/debian/{postinst,prerm,postrm} "$d/DEBIAN/"
    echo /etc/default/fxmp-web > "$d/DEBIAN/conffiles"
    cat > "$d/DEBIAN/control" <<EOF
Package: fxmp-web
Version: $version
Architecture: $arch
Maintainer: fx02 <fx02@users.noreply.github.com>
Section: sound
Priority: optional
Depends: libc6 (>= 2.31), libgcc-s1
Homepage: https://github.com/fx02/fxmp
Description: fxmp music player in the browser
 Plays the music of SMB shares and folders by genre, controlled from a web
 page that also plays the sound.
EOF
    dpkg-deb --root-owner-group -Zxz -b "$d" "/out/fxmp-web_${version}_$arch.deb"
    chown "$OWNER" "/out/fxmp-web_${version}_$arch.deb"
done'
