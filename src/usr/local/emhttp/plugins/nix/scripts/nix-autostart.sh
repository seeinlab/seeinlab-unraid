#!/bin/bash
# Start the VM once the array's disks are mounted. Run in the background by the disks_mounted event (and by
# the started event as a fallback), so the event never waits. Waits until /mnt/user is a mount point and the
# VM's files are on it, for at most NIX_ARRAY_WAIT seconds (default 120). Then starts nix-up.sh unless the VM
# is already running.
#   NIX_CFG         settings file (default: the flash copy)
#   NIX_ARRAY_CMD   command that succeeds when the disks are up (tests replace it)
export PATH="/usr/local/sbin:/usr/local/bin:${PATH:-/usr/bin:/bin}"  # emhttpd hooks run with a PATH without /usr/local
CFG=${NIX_CFG:-/boot/config/plugins/nix/nix.cfg}
[ -f "$CFG" ] || exit 0
. "$CFG"
[ "${AUTOSTART:-no}" = yes ] || exit 0
# Log to the rootfs: /mnt/user is not mounted yet, so the plugin's own log folder is not there.
LOGF=${NIX_AUTOSTART_LOG:-/var/log/nix-autostart.log}
log() { echo "$(date -Is) autostart: $*" >> "$LOGF"; }
mkdir -p "${RUN:-/var/run/nix}" 2>/dev/null

# The disks_mounted and started events can both fire: one autostart at a time.
exec 7>"${RUN:-/var/run/nix}/autostart.lock"
flock -n 7 || { log "another autostart is running"; exit 0; }

array_up() {
  if [ -n "${NIX_ARRAY_CMD:-}" ]; then eval "$NIX_ARRAY_CMD"; return; fi
  # The disks are up when /mnt/user is mounted and the VM's files are readable on it.
  mountpoint -q /mnt/user && [ -f "$BOOT/root.raw" ] && [ -x "$BIN/cloud-hypervisor" ]
}

waited=0; limit=${NIX_ARRAY_WAIT:-120}
until array_up; do
  [ "$waited" -ge "$limit" ] && { log "disks not up after ${waited}s: VM not started"; exit 1; }
  sleep 2; waited=$((waited + 2))
done
log "disks are up (waited ${waited}s)"

chpid=$(cat "$RUN/ch.pid" 2>/dev/null || true)
if [ -n "$chpid" ] && kill -0 "$chpid" 2>/dev/null; then log "VM already running"; exit 0; fi
log "starting the VM"
mkdir -p "$LOG"
"$BIN/nix-up.sh" >> "$LOG/start.log" 2>&1 < /dev/null
log "nix-up exited with $?"
