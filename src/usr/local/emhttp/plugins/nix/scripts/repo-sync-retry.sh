#!/bin/bash
# Retry the repo sync until it succeeds. Forgejo runs as a Docker container on this host, so at boot the repo
# can be unreachable when the VM starts; the mirror is then brought up to date as soon as the repo answers.
# Runs in the background from the disks_mounted event. Stops at the first success.
#   NIX_CFG             settings file (default: the flash copy)
#   NIX_SYNC_TRIES      attempts (default 20)
#   NIX_SYNC_WAIT       seconds between attempts (default 60)
#   NIX_SYNC_CMD        the sync to run (default: the share copy; tests replace it)
export PATH="/usr/local/sbin:/usr/local/bin:${PATH:-/usr/bin:/bin}"
CFG=${NIX_CFG:-/boot/config/plugins/nix/nix.cfg}
[ -f "$CFG" ] || exit 0
. "$CFG"
SYNC=${NIX_SYNC_CMD:-$BIN/repo-sync.sh}
tries=${NIX_SYNC_TRIES:-20}; wait=${NIX_SYNC_WAIT:-60}
LOGF=${NIX_SYNC_RETRY_LOG:-$LOG/repo-sync.log}
for i in $(seq 1 "$tries"); do
  if bash "$SYNC" >> "$LOGF" 2>&1; then
    echo "$(date -Is) repo-sync-retry: synced on attempt $i" >> "$LOGF"
    exit 0
  fi
  [ "$i" -lt "$tries" ] && sleep "$wait"
done
echo "$(date -Is) repo-sync-retry: not synced after $tries attempts; the cron keeps trying every 10 minutes" >> "$LOGF"
exit 1
