#!/usr/bin/env bash
# Fails when a built file holds the builder's home folder: cargo reuses objects
# compiled before scripts/rustc-remap.sh was in use (delete the target folder then).
#   scripts/check-private-paths.sh <file>...
set -euo pipefail
for file in "$@"; do
    [ -f "$file" ] || { echo "error: no $file" >&2; exit 1; }
    found="$(grep -a -c -F "$HOME/" "$file" || true)"
    if [ "$found" != 0 ]; then
        echo "error: $file holds paths under $HOME" >&2
        exit 1
    fi
done
