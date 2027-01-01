#!/bin/bash
# Install or upgrade the nix plugin files. Safe to re-run.
#   ROOT          prefix for every path (empty on Unraid; a temp dir in tests)
#   ARTIFACT_DIR  where the downloaded kernel, initrd and helper binaries are (temporary, in RAM)
# Never overwrites: the flash config (nix.cfg), the root disk (root.raw) or guest state.
set -euo pipefail
ROOT=${ROOT:-}
ARTIFACT_DIR=${ARTIFACT_DIR:-/tmp/nix-artifacts}
FLASH=$ROOT/boot/config/plugins/nix
HOME_DIR=$ROOT/mnt/user/system/nix
PLUG=$ROOT/usr/local/emhttp/plugins/nix

# The share is written only when /mnt/user is mounted (share-sync.sh). Unraid re-runs this script at boot,
# often before the array is up: then only the flash is written and the disks_mounted event copies the rest.
mkdir -p "$FLASH"

# 1. Settings: written once. Later upgrades keep the user's values, and add keys that a newer version
#    needs (with the default value) when the flash file does not have them yet.
if [ ! -f "$FLASH/nix.cfg" ]; then
  cp "$PLUG/cfg/nix.cfg.default" "$FLASH/nix.cfg"
else
  while IFS= read -r line; do
    case "$line" in
      [A-Z_]*=*)
        key=${line%%=*}
        grep -q "^$key=" "$FLASH/nix.cfg" || printf '%s\n' "$line" >> "$FLASH/nix.cfg"
        ;;
    esac
  done < "$PLUG/cfg/nix.cfg.default"
fi

# 2. Helper binaries and scripts: checked against the sums in the package, then copied to the share.
if [ -f "$ARTIFACT_DIR/SHA256SUMS" ]; then
  (cd "$ARTIFACT_DIR" && sha256sum -c --quiet SHA256SUMS)
fi
# The downloaded dependencies are kept on the flash (USB) too, so they survive without the share.
FLASH_ART=$FLASH/artifacts
mkdir -p "$FLASH_ART"
for b in cloud-hypervisor virtiofsd socat; do
  [ -f "$ARTIFACT_DIR/$b" ] && install -m 755 "$ARTIFACT_DIR/$b" "$FLASH_ART/$b"
done

# 3. Guest boot files: replaced when the version changes. root.raw is not touched here.
for b in bzImage initrd cmdline; do
  [ -f "$ARTIFACT_DIR/$b" ] && install -m 644 "$ARTIFACT_DIR/$b" "$FLASH_ART/$b"
done

# 4. Host pull: cron on the flash runs the pull every 10 minutes (Unraid merges dynamix/*.cron into root's crontab).
#    PLUGIN_VERSION, when set by the .plg, is recorded as installed so the pull does not reinstall the same release.
mkdir -p "$ROOT/boot/config/plugins/dynamix"
printf '%s\n' '*/10 * * * * /bin/bash /usr/local/emhttp/plugins/nix/scripts/pull-release.sh >/dev/null 2>&1' \
  '*/10 * * * * /mnt/user/system/nix/bin/repo-sync.sh >/dev/null 2>&1' \
  > "$ROOT/boot/config/plugins/dynamix/nix-pull.cron"
if [ -n "${PLUGIN_VERSION:-}" ]; then echo "$PLUGIN_VERSION" > "$FLASH/installed.version"; fi

# Hooks that are no longer shipped (array_started fired before the disks were mounted): remove the stale copies.
rm -f "$PLUG/event/array_started" "$PLUG/event/started"

# 5. The share: copied now when /mnt/user is mounted; otherwise the disks_mounted event does it.
if [ -n "${NIX_MNT:-}" ] || mountpoint -q /mnt/user 2>/dev/null; then
  ROOT="$ROOT" bash "$PLUG/scripts/share-sync.sh"
else
  echo "nix: /mnt/user is not mounted; the share is copied when the disks mount"
fi

echo "nix: installed; root disk and state left as they were"
