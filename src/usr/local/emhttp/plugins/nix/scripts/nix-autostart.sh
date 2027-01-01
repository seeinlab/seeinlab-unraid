#!/bin/bash
# Start the VM once the array is usable. Run in the background by the array_started and started events,
# so the event never waits. Waits until /mnt/user is mounted and mdcmd reports mdState=STARTED, for at most
# NIX_ARRAY_WAIT seconds (default 900). Then starts nix-up.sh unless the VM is already running.
#   NIX_CFG         settings file (default: the flash copy)
#   NIX_ARRAY_CMD   command that succeeds when the array is up (tests replace it)
CFG=${NIX_CFG:-/boot/config/plugins/nix/nix.cfg}
[ -f "$CFG" ] || exit 0
. "$CFG"
[ "${AUTOSTART:-no}" = yes ] || exit 0
mkdir -p "$RUN" "$LOG"
LOGF="$LOG/autostart.log"
log() { echo "$(date -Is) autostart: $*" >> "$LOGF"; }

# The two events can both fire: one autostart at a time. A second one exits at once.
exec 7>"$RUN/autostart.lock"
flock -n 7 || { log "another autostart is running"; exit 0; }

array_up() {
  if [ -n "${NIX_ARRAY_CMD:-}" ]; then eval "$NIX_ARRAY_CMD"; return; fi
  mountpoint -q /mnt/user && [ "$(mdcmd status 2>/dev/null | sed -n 's/^mdState=//p')" = STARTED ]
}

waited=0; limit=${NIX_ARRAY_WAIT:-900}
until array_up; do
  [ "$waited" -ge "$limit" ] && { log "array not up after ${waited}s: VM not started"; exit 1; }
  sleep 2; waited=$((waited + 2))
done
log "array is up (waited ${waited}s)"

chpid=$(cat "$RUN/ch.pid" 2>/dev/null || true)
if [ -n "$chpid" ] && kill -0 "$chpid" 2>/dev/null; then log "VM already running"; exit 0; fi
log "starting the VM"
"$BIN/nix-up.sh" >> "$LOG/start.log" 2>&1 < /dev/null
log "nix-up exited with $?"
