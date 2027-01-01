#!/bin/bash
# Copy the running files of the plugin to the share (/mnt/user/system/nix): helper binaries, scripts and the
# guest boot files, from the flash copies. Refuses to run unless /mnt/user is mounted, so nothing is ever
# written onto the root filesystem under the share mount. install.sh calls it when the share is up; the
# disks_mounted event calls it before the VM starts.
#   ROOT          prefix for every path (empty on Unraid; a temp dir in tests)
#   NIX_MNT       test override: treat /mnt/user as mounted
set -euo pipefail
ROOT=${ROOT:-}
FLASH=$ROOT/boot/config/plugins/nix
FLASH_ART=$FLASH/artifacts
HOME_DIR=$ROOT/mnt/user/system/nix
PLUG=$ROOT/usr/local/emhttp/plugins/nix
if [ -z "${NIX_MNT:-}" ] && ! mountpoint -q "$ROOT/mnt/user"; then
  echo "share-sync: /mnt/user is not mounted; nothing copied"; exit 1
fi
mkdir -p "$HOME_DIR/bin" "$HOME_DIR/boot" "$HOME_DIR/state" "$HOME_DIR/log"
for b in cloud-hypervisor virtiofsd socat; do
  [ -f "$FLASH_ART/$b" ] && install -m 755 "$FLASH_ART/$b" "$HOME_DIR/bin/$b"
done
for s in nix-up.sh nix-down.sh nix-dispatch.sh repo-sync.sh nix-procs.sh; do
  install -m 755 "$PLUG/scripts/$s" "$HOME_DIR/bin/$s"
done
for b in bzImage initrd cmdline; do
  [ -f "$FLASH_ART/$b" ] && install -m 644 "$FLASH_ART/$b" "$HOME_DIR/boot/$b"
done
echo "share-sync: copied to $HOME_DIR"
