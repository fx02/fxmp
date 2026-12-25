#!/bin/sh
# RUSTC_WRAPPER for release builds: keeps the home folder's path (the builder's
# user name) out of the binaries. Not RUSTFLAGS: that would replace the linker
# flags Tauri sets for Android.
exec "$@" --remap-path-prefix="$HOME=~"
