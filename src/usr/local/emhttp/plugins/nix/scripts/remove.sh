#!/bin/bash
# Remove the plugin's running parts. Keeps the flash config and everything on the share (the guest disk and state).
set -uo pipefail
ROOT=${ROOT:-}
NIX_CFG=$ROOT/boot/config/plugins/nix/nix.cfg
[ -f "$NIX_CFG" ] && export NIX_CFG
if [ -x "$ROOT/mnt/user/system/nix/bin/nix-down.sh" ]; then
  "$ROOT/mnt/user/system/nix/bin/nix-down.sh" || true
fi
# No more pulls after removal: the cron line goes with the plugin.
rm -f "$ROOT/boot/config/plugins/dynamix/nix-pull.cron"
# The running copies on the share go now. The copies on the flash (boot/config/plugins/nix/artifacts) stay.
HOME_DIR=$ROOT/mnt/user/system/nix
rm -rf "$HOME_DIR/bin"
rm -f "$HOME_DIR/boot/bzImage" "$HOME_DIR/boot/initrd" "$HOME_DIR/boot/cmdline"
rm -f "$ROOT/boot/config/plugins/nix/installed.version"
# Kept on purpose: settings (nix.cfg), logs (log/), guest disk (boot/root.raw) and guest state (state/).
echo "nix: stopped the VM if it was running. Kept: $ROOT/boot/config/plugins/nix (config, artifacts), $HOME_DIR/log, $HOME_DIR/boot/root.raw, $HOME_DIR/state"
