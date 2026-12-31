#!/usr/bin/env bash
# Build the nix plugin package (.txz) from src/. Output: dist/nix-<version>-x86_64-1.txz + .sha256
set -euo pipefail
VERSION=${1:?usage: build-txz.sh <version>}
here=$(cd "$(dirname "$0")/.." && pwd)
out="$here/dist"
mkdir -p "$out"
pkg="nix-$VERSION-x86_64-1.txz"
tar --sort=name --mtime="@0" --owner=0 --group=0 --numeric-owner -C "$here/src" -cJf "$out/$pkg" usr
(cd "$out" && sha256sum "$pkg" > "$pkg.sha256")
echo "built $out/$pkg"
cat "$out/$pkg.sha256"
