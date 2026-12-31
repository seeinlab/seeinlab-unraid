#!/usr/bin/env bash
# Read-only live check of the nix plugin on an Unraid host. Changes nothing, safe to run at any time.
#   HOST=root@unraid.example KEY=~/.ssh/unraid_key bash test/live/check.sh
# Exit 0 when every check passes, 1 otherwise. Prints one PASS/FAIL line per check.
# Optional: CONTAINER=<name> checks a container, EXPECT_SUBDIR=<folder> checks REPO_SUBDIR, and the kernel check
# needs dist/release/SHA256SUMS from a local build (it is skipped when that file is absent).
set -uo pipefail
HOST=${HOST:?set HOST, e.g. root@unraid.example}
KEY=${KEY:?set KEY, path to the ssh key}
here=$(cd "$(dirname "$0")/../.." && pwd)
VERSION=$(sed -n 's/.*ENTITY version *"\([^"]*\)".*/\1/p' "$here/nix.plg")
PLG_SHA=$(sed -n 's/.*ENTITY sha256 *"\([0-9a-f]*\)".*/\1/p' "$here/nix.plg")
REL_SHA=$(sed -n 's/^\([0-9a-f]*\)  bzImage$/\1/p' "$here/dist/release/SHA256SUMS" 2>/dev/null)
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }
r() { ssh -o BatchMode=yes -i "$KEY" "$HOST" "$@" 2>/dev/null; }

[ "$(r cat /boot/config/plugins/nix/installed.version)" = "$VERSION" ] && ok "installed version is $VERSION" || bad "installed version is not $VERSION"
for h in array_started started stopping_svcs; do
  r test -x /usr/local/emhttp/plugins/nix/event/$h && ok "event hook $h installed" || bad "event hook $h missing"
done
for s in nix-up.sh nix-down.sh repo-sync.sh nix-procs.sh; do
  r test -x /mnt/user/system/nix/bin/$s && ok "share script $s present" || bad "share script $s missing"
done
[ "$(r sha256sum /mnt/user/system/nix/boot/bzImage | cut -d' ' -f1)" = "$REL_SHA" ] && ok "kernel on share matches the release" || bad "kernel on share does not match the release (or no local SHA256SUMS)"
r "grep -q '^AUTOSTART=\"yes\"' /boot/config/plugins/nix/nix.cfg" && ok "AUTOSTART is yes" || bad "AUTOSTART is not yes"
if r "grep -q '^REPO_URL=\"\"' /boot/config/plugins/nix/nix.cfg"; then ok "repo sync not configured (nothing to check)"; else [ "$(r stat -c %a /boot/config/plugins/nix/repo.token 2>/dev/null)" = 600 ] && ok "repo token mode 600" || bad "repo token missing or mode is not 600"; fi
if [ -n "${EXPECT_SUBDIR:-}" ]; then r "grep -qx 'REPO_SUBDIR=\"$EXPECT_SUBDIR\"' /boot/config/plugins/nix/nix.cfg" && ok "REPO_SUBDIR is $EXPECT_SUBDIR" || bad "REPO_SUBDIR is not $EXPECT_SUBDIR"; fi

array=$(r mdcmd status | sed -n 's/^mdState=//p')
vm=$(r 'ps -eo args | grep -c "[c]loud-hypervisor --kernel"')
if [ "$array" = STARTED ]; then
  [ "${vm:-0}" -ge 1 ] && ok "array started and VM running" || bad "array started but VM not running"
  r test -S /var/run/docker.sock && ok "docker up with the array" || bad "docker not up with the array"
  if [ -n "${CONTAINER:-}" ]; then
    r docker ps --format '{{.Names}}' | grep -qx "$CONTAINER" && ok "container $CONTAINER running" || bad "container $CONTAINER not running"
  fi
else
  [ "${vm:-0}" -eq 0 ] && ok "array $array and VM off" || bad "array $array but VM still running"
fi
age=$(r 'echo $(( $(date +%s) - $(stat -c %Y /mnt/user/system/nix/state/comin/status.txt) ))')
[ -n "$age" ] && [ "$age" -lt 900 ] 2>/dev/null && ok "guest status written ${age}s ago" || bad "guest status stale or missing (age: ${age:-none})"
r sed -n 3p /mnt/user/system/nix/state/comin/status.txt | grep -qx active && ok "comin active in the guest" || bad "comin not active (or VM off)"
echo "---"; echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
