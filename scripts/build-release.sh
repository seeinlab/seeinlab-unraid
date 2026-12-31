#!/usr/bin/env bash
# Build every release asset on a Linux build host with KVM: static helpers, guest boot files, root image.
# Output: dist/release/ with the files and SHA256SUMS. Nothing is uploaded here.
set -euo pipefail
VERSION=${1:?usage: build-release.sh <version> <path-to-unraid-guest-flake-dir>}
GUEST=${2:?usage: build-release.sh <version> <path-to-unraid-guest-flake-dir>}
here=$(cd "$(dirname "$0")/.." && pwd)
out="$here/dist/release"
rm -rf "$out"; mkdir -p "$out"

# Official upstream release asset, pinned by its sha256 (GitHub API digest for v55.0). Not built from source.
CH_VERSION=v55.0
CH_SHA256=ce7133bf535ed5a4e2a63ea1f26025445a5b1241f73ddfb81ff2fbcb2e803a59
ch="$out/.cloud-hypervisor.download"
curl -fL --retry 3 -o "$ch" "https://github.com/cloud-hypervisor/cloud-hypervisor/releases/download/$CH_VERSION/cloud-hypervisor-static"
echo "$CH_SHA256  $ch" | sha256sum -c -
vfs=$(nix build 'nixpkgs#pkgsStatic.virtiofsd' --no-link --print-out-paths)/bin/virtiofsd
soc=$(nix build 'nixpkgs#pkgsStatic.socat' --no-link --print-out-paths)/bin/socat
kern=$(nix build "path:$GUEST#kernel" --no-link --print-out-paths)/bzImage
init=$(nix build "path:$GUEST#initrd" --no-link --print-out-paths)/initrd
disk=$(nix build "path:$GUEST#disk" --no-link --print-out-paths)/nixos.img

install -m 755 "$ch" "$out/cloud-hypervisor"
rm -f "$ch"
install -m 755 "$vfs" "$out/virtiofsd"
install -m 755 "$soc" "$out/socat"
install -m 644 "$kern" "$out/bzImage"
install -m 644 "$init" "$out/initrd"
gzip -c -1 "$disk" > "$out/root.raw.gz"
# Kernel command line for the guest (same as host/prep-artifacts.sh). The plugin needs it on the share.
echo "init=/nix/var/nix/profiles/system/init root=LABEL=nixos rw console=ttyS0 panic=1 loglevel=4 nohibernate lsm=landlock,yama,bpf" > "$out/cmdline"

(cd "$out" && sha256sum cloud-hypervisor virtiofsd socat bzImage initrd cmdline root.raw.gz > SHA256SUMS)
echo "release $VERSION built in $out"
ls -l "$out" | awk 'NR>1{print $5, $9}'
