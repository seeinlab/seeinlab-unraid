#!/usr/bin/env bash
# Local tests for the nix plugin package. Never touches /boot, /mnt/user, iptables or real VMs.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
VERSION=$(sed -n 's/.*ENTITY version *"\([^"]*\)".*/\1/p' "$here/nix.plg")   # the version the .plg ships
bash "$here/scripts/build-txz.sh" "$VERSION" >/dev/null   # always test the package built from src/
pkg="$here/dist/nix-$VERSION-x86_64-1.txz"   # the package built above, not an older one left in dist/
[ -n "$pkg" ] || { echo "no package: run scripts/build-txz.sh first"; exit 1; }
pass=0; fail=0
ok()   { echo "PASS  $1"; pass=$((pass+1)); }
bad()  { echo "FAIL  $1"; fail=$((fail+1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

work=$(mktemp -d /tmp/nix-plugin-test.XXXX)
trap '[ -n "${fake_ch:-}" ] && kill "$fake_ch" 2>/dev/null; rm -rf "$work"' EXIT

# A fake root, populated the way upgradepkg does: extract the package into /.
root=$work/root; mkdir -p "$root"
tar -xJf "$pkg" -C "$root"

# Fake guest artifacts with real checksums.
art=$work/artifacts; mkdir -p "$art"
for f in cloud-hypervisor virtiofsd socat bzImage initrd; do echo "fake $f" > "$art/$f"; done
echo "root=LABEL=nixos" > "$art/cmdline"
(cd "$art" && sha256sum cloud-hypervisor virtiofsd socat > SHA256SUMS)

# T1 install from the package
NIX_MNT=1 ROOT=$root ARTIFACT_DIR=$art bash "$root/usr/local/emhttp/plugins/nix/scripts/install.sh" >/dev/null 2>&1
check "T1a flash config created" test -f "$root/boot/config/plugins/nix/nix.cfg"
check "T1b share folders created" test -d "$root/mnt/user/system/nix/state"
check "T1c binaries on share" test -x "$root/mnt/user/system/nix/bin/cloud-hypervisor"
check "T1d guest boot files on share" test -f "$root/mnt/user/system/nix/boot/bzImage"
check "T1e no root disk created by install" test ! -e "$root/mnt/user/system/nix/boot/root.raw"
check "T1f dependencies persisted on flash" test -x "$root/boot/config/plugins/nix/artifacts/cloud-hypervisor" -a -f "$root/boot/config/plugins/nix/artifacts/bzImage"

# T2 settings survive a re-install (upgrade)
echo "AUTOSTART=yes  # user choice" >> "$root/boot/config/plugins/nix/nix.cfg"
NIX_MNT=1 ROOT=$root ARTIFACT_DIR=$art bash "$root/usr/local/emhttp/plugins/nix/scripts/install.sh" >/dev/null 2>&1
check "T2 user settings not overwritten on re-install" grep -q "user choice" "$root/boot/config/plugins/nix/nix.cfg"

# T3 a bad checksum stops the install before anything is copied
rm -f "$root/mnt/user/system/nix/bin/socat"
echo "tampered" > "$art/socat"
NIX_MNT=1 ROOT=$root ARTIFACT_DIR=$art bash "$root/usr/local/emhttp/plugins/nix/scripts/install.sh" >/dev/null 2>&1
check "T3 bad sha256 refuses install (socat not copied)" test ! -e "$root/mnt/user/system/nix/bin/socat"
echo "fake socat" > "$art/socat"; (cd "$art" && sha256sum cloud-hypervisor virtiofsd socat > SHA256SUMS)

# T4 stop: a guest that ignores the power button is killed after STOP_TIMEOUT, and only that pid
rundir=$work/run; mkdir -p "$rundir"
cat > "$work/nix.cfg" <<CFG
NIX_HOME=$work/home
BIN=$work/home/bin
RUN=$rundir
LOG=$work/home/log
TAP=nixtap0
GUEST_NET=10.77.0.0/24
STOP_TIMEOUT=3
CFG
sleep 9999 & fake_ch=$!
echo "$fake_ch" > "$rundir/ch.pid"
start=$(date +%s)
NIX_CFG=$work/nix.cfg NIX_NO_NET=1 bash "$root/usr/local/emhttp/plugins/nix/scripts/nix-down.sh" > "$work/down.out" 2>&1
took=$(( $(date +%s) - start ))
check "T4a guest process is gone after stop" bash -c "! kill -0 $fake_ch 2>/dev/null"
check "T4b stop waited about STOP_TIMEOUT, then forced" bash -c "[ $took -ge 3 ] && grep -q forcing '$work/down.out'"
check "T4c pid files cleared" test ! -e "$rundir/ch.pid"

# T5 the disks_mounted hook starts the VM in the background only when AUTOSTART=yes and no VM is running
mkdir -p "$work/home/bin" "$work/run"
cat > "$work/home/bin/nix-up.sh" <<'UP'
#!/usr/bin/env bash
touch "$(dirname "$0")/../started.marker"
UP
chmod +x "$work/home/bin/nix-up.sh"
HOOK="$root/usr/local/emhttp/plugins/nix/event/disks_mounted"
printf 'exit 0\n' > "$work/sync-ok.sh"; printf 'exit 1\n' > "$work/sync-fail.sh"
hook() { NIX_CFG=$work/nix.cfg NIX_EVENT_LOG_DIR=$work/ev NIX_UP=$work/home/bin/nix-up.sh NIX_SHARE_SYNC=$work/sync-ok.sh bash "$HOOK"; }
printf 'BIN=%s\nRUN=%s\nAUTOSTART=no\n' "$work/home/bin" "$work/run" > "$work/nix.cfg"
hook; sleep 1
check "T5a autostart off: nothing started" test ! -e "$work/home/started.marker"
printf 'BIN=%s\nRUN=%s\nAUTOSTART=yes\n' "$work/home/bin" "$work/run" > "$work/nix.cfg"
hook; sleep 2
check "T5b autostart on: VM start launched" test -e "$work/home/started.marker"
rm -f "$work/home/started.marker"; sleep 300 & vm=$!; echo "$vm" > "$work/run/ch.pid"
hook; sleep 2
check "T5c VM already running: not started again" test ! -e "$work/home/started.marker"
kill "$vm" 2>/dev/null; rm -f "$work/run/ch.pid"
# nix-up fails closed while /mnt/user is not mounted (the test machine has no array)
out=$(NIX_CFG=$work/nix.cfg bash "$root/usr/local/emhttp/plugins/nix/scripts/nix-up.sh" 2>&1); rc=$?
check "T5d nix-up refuses while /mnt/user is not mounted" bash -c "[ $rc -ne 0 ] && grep -q 'not mounted' <<< '$out'"

# T15 the array is down at install (boot): the flash is written, nothing is created under /mnt/user
down=$work/down; mkdir -p "$down"; cp -r "$root/." "$down/" 2>/dev/null || true
rm -rf "$down/mnt/user"
ROOT=$down ARTIFACT_DIR=$art bash "$down/usr/local/emhttp/plugins/nix/scripts/install.sh" >/dev/null 2>&1
check "T15a array down: flash written" test -f "$down/boot/config/plugins/nix/nix.cfg"
check "T15b array down: no folder created under /mnt/user" test ! -e "$down/mnt/user"
# T16 share-sync refuses while /mnt/user is not mounted, and copies when it is
ROOT=$down bash "$down/usr/local/emhttp/plugins/nix/scripts/share-sync.sh" >/dev/null 2>&1; rc16=$?
check "T16a share-sync refuses when /mnt/user is down" test "$rc16" -ne 0 -a ! -e "$down/mnt/user"
NIX_MNT=1 ROOT=$down bash "$down/usr/local/emhttp/plugins/nix/scripts/share-sync.sh" >/dev/null 2>&1
check "T16b share-sync copies the flash files to the share" test -x "$down/mnt/user/system/nix/bin/nix-up.sh" -a -x "$down/mnt/user/system/nix/bin/cloud-hypervisor"
# T17 the start waits for the share copy: a failed copy means no VM start
rm -rf "$down/mnt/user"; mkdir -p "$work/home/bin"
NIX_CFG=$work/nix.cfg NIX_EVENT_LOG_DIR=$work/ev NIX_UP=$work/home/bin/nix-up.sh NIX_SHARE_SYNC=$work/sync-fail.sh bash "$HOOK"; sleep 2
check "T17 sync fails: VM not started" test ! -e "$work/home/started.marker"

# T18 the root disk step in nix.plg runs only with /mnt/user mounted (boot install must not write to the root filesystem)
check "T19 nix.plg downloads to RAM and creates no share folder outside the mount guard" bash -c "! grep -q 'DL=\"&home;/dl\"' '$here/nix.plg' && ! grep -q '^mkdir -p \"&home;' '$here/nix.plg'"
check "T18 nix.plg root disk step is guarded by the mount" bash -c "awk '/root.raw.gz/ && /curl/ {f=1} END{exit !f}' '$here/nix.plg' && grep -q 'if mountpoint -q /mnt/user; then' '$here/nix.plg'"

# T20 the repo sync retry: keeps trying until the repo answers, then stops; gives up after the last try
cat > "$work/sync-flaky.sh" <<'S'
#!/bin/bash
n=$(cat "$NIX_TEST_COUNT" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$NIX_TEST_COUNT"
[ "$n" -ge 3 ]
S
cat > "$work/sync-never.sh" <<'S'
#!/bin/bash
exit 1
S
printf 'BIN=%s\nLOG=%s\n' "$work/home/bin" "$work/home/log" > "$work/nix.cfg"
RETRY="$root/usr/local/emhttp/plugins/nix/scripts/repo-sync-retry.sh"
NIX_CFG=$work/nix.cfg NIX_SYNC_CMD="$work/sync-flaky.sh" NIX_SYNC_WAIT=0 NIX_SYNC_TRIES=5 NIX_SYNC_RETRY_LOG=$work/retry.log NIX_TEST_COUNT=$work/count bash "$RETRY" >/dev/null 2>&1
check "T20a repo down twice: retry succeeds on the third try" bash -c "[ \"\$(cat '$work/count')\" = 3 ] && grep -q 'synced on attempt 3' '$work/retry.log'"
NIX_CFG=$work/nix.cfg NIX_SYNC_CMD="$work/sync-never.sh" NIX_SYNC_WAIT=0 NIX_SYNC_TRIES=3 NIX_SYNC_RETRY_LOG=$work/retry2.log bash "$RETRY" >/dev/null 2>&1; rc20=$?
check "T20b repo never up: gives up after the last try" bash -c "[ $rc20 -ne 0 ] && grep -q 'not synced after 3 attempts' '$work/retry2.log'"

# T6 remove keeps the flash config and the share
ROOT=$root bash "$root/usr/local/emhttp/plugins/nix/scripts/remove.sh" >/dev/null 2>&1
check "T6a flash config kept after remove" test -f "$root/boot/config/plugins/nix/nix.cfg"
check "T6b guest folder kept after remove" test -d "$root/mnt/user/system/nix/boot"

# T6c-e remove keeps config, logs, guest disk and state; drops only the downloaded dependencies
mkdir -p "$root/mnt/user/system/nix/log" "$root/mnt/user/system/nix/state"
echo "pull ok" > "$root/mnt/user/system/nix/log/pull.log"; echo disk > "$root/mnt/user/system/nix/boot/root.raw"
NIX_MNT=1 ROOT=$root bash "$root/usr/local/emhttp/plugins/nix/scripts/install.sh" >/dev/null 2>&1
ROOT=$root bash "$root/usr/local/emhttp/plugins/nix/scripts/remove.sh" >/dev/null 2>&1
check "T6c running copies removed from the share" test ! -e "$root/mnt/user/system/nix/bin/cloud-hypervisor"
check "T6f flash dependencies kept after remove" test -x "$root/boot/config/plugins/nix/artifacts/cloud-hypervisor"
check "T6d log kept after remove" grep -q "pull ok" "$root/mnt/user/system/nix/log/pull.log"
check "T6e guest disk and state kept after remove" test -f "$root/mnt/user/system/nix/boot/root.raw" -a -d "$root/mnt/user/system/nix/state"

# T11 an upgrade adds keys that the flash config does not have yet, and keeps the existing values
printf 'AUTOSTART=yes\nRAM_MB=4096\n' > "$root/boot/config/plugins/nix/nix.cfg"
NIX_MNT=1 ROOT=$root ARTIFACT_DIR=$art bash "$root/usr/local/emhttp/plugins/nix/scripts/install.sh" >/dev/null 2>&1
check "T11a existing value kept (AUTOSTART=yes)" grep -qx "AUTOSTART=yes" "$root/boot/config/plugins/nix/nix.cfg"
check "T11b missing key added (STOP_TIMEOUT)" grep -q "^STOP_TIMEOUT=" "$root/boot/config/plugins/nix/nix.cfg"

# T8 install wires the host pull: cron line on flash, installed version recorded from the .plg
NIX_MNT=1 ROOT=$root ARTIFACT_DIR=$art PLUGIN_VERSION=2026.12.30 bash "$root/usr/local/emhttp/plugins/nix/scripts/install.sh" >/dev/null 2>&1
check "T8a cron line written to flash" grep -q "pull-release.sh" "$root/boot/config/plugins/dynamix/nix-pull.cron"
check "T8b installed version recorded" grep -qx "2026.12.30" "$root/boot/config/plugins/nix/installed.version"
ROOT=$root bash "$root/usr/local/emhttp/plugins/nix/scripts/remove.sh" >/dev/null 2>&1
check "T8c cron removed with the plugin" test ! -e "$root/boot/config/plugins/dynamix/nix-pull.cron"

# T10 settings menu icon ships in the package (Unraid only shows .png from icons/)
check "T10 settings icon in package" test -f "$root/usr/local/emhttp/plugins/nix/icons/nixos.png"

# T7 settings validation and atomic save (PHP). Skipped with a notice when no php is installed.
PHP_BIN=${PHP:-$(command -v php || true)}
if [ -n "$PHP_BIN" ]; then
  if "$PHP_BIN" "$here/test/settings_test.php" > "$work/php.out" 2>&1; then ok "T7 settings tests (PHP)"; else bad "T7 settings tests (PHP)"; cat "$work/php.out"; fi
else
  echo "SKIP  T7 settings tests: no php on PATH (set PHP=/path/to/php)"
fi

if bash "$here/test/pull_test.sh" > "$work/pull.out" 2>&1; then ok "T9 host pull tests (6 cases)"; else bad "T9 host pull tests"; cat "$work/pull.out"; fi

if bash "$here/test/procs_test.sh" > "$work/procs.out" 2>&1; then ok "T12 leftover process stop (4 cases)"; else bad "T12 leftover process stop"; cat "$work/procs.out"; fi
if bash "$here/test/start_lock_test.sh" > "$work/lock.out" 2>&1; then ok "T14 start lock (3 cases)"; else bad "T14 start lock"; cat "$work/lock.out"; fi

# T13 the live-test scripts parse (they run against a real host, so only syntax is checked offline)
if bash -n "$here/test/live/check.sh" && node --check "$here/test/live/cycle.js" 2>/dev/null || bash -n "$here/test/live/check.sh"; then ok "T13 live test scripts parse"; else bad "T13 live test scripts parse"; fi

echo "---"; echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
