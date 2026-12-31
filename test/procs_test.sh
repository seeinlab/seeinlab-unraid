#!/usr/bin/env bash
# Tests for scripts/nix-procs.sh: leftovers of this plugin are stopped, another socat is not.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }
work=$(mktemp -d /tmp/nix-procs-test.XXXX); trap 'rm -rf "$work"' EXIT
BIN=$work/nix/bin; OTHER=$work/unraid-nix/bin
mkdir -p "$BIN" "$OTHER"
# A process whose command line starts with the path: exec -a sets argv[0] to the path, then sleeps.
fake() { bash -c 'exec -a "$0" bash -c "read -t 600 x"' "$1" < /dev/zero & }
fake "$BIN/socat"; ours1=$!
fake "$BIN/virtiofsd"; ours2=$!
fake "$BIN/cloud-hypervisor"; ours3=$!
fake "$OTHER/socat"; decoy=$!
sleep 1
for p in $ours1 $ours2 $ours3 $decoy; do kill -0 "$p" 2>/dev/null || { echo "FAIL setup: $p not running"; exit 1; }; done
. "$here/src/usr/local/emhttp/plugins/nix/scripts/nix-procs.sh"
stop_own_procs >/dev/null
sleep 1
alive() { kill -0 "$1" 2>/dev/null; }
alive "$ours1" && bad "P1 leftover socat still running" || ok "P1 leftover socat stopped"
alive "$ours2" && bad "P2 leftover virtiofsd still running" || ok "P2 leftover virtiofsd stopped"
alive "$ours3" && bad "P3 leftover cloud-hypervisor still running" || ok "P3 leftover cloud-hypervisor stopped"
alive "$decoy" && ok "P4 another plugin's socat untouched" || bad "P4 decoy was killed"
kill "$decoy" 2>/dev/null; wait 2>/dev/null
echo "---"; echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
