#!/usr/bin/env bash
# Tests for the start lock in nix-up.sh: a second start fails while one runs, and a background child
# does not keep the lock after the starting script ends. Offline: only the lock pattern is tested.
set -uo pipefail
work=$(mktemp -d /tmp/nix-lock-test.XXXX)
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }

# The same lock lines as nix-up.sh, run as a script that starts a child and exits.
cat > "$work/start.sh" <<'S'
#!/usr/bin/env bash
RUN=$1
exec 8>"$RUN/start.lock"
flock -n 8 || { echo "busy"; exit 1; }
setsid nohup sleep 30 8>&- < /dev/null >/dev/null 2>&1 &
echo $! > "$RUN/child.pid"
echo started
S
chmod +x "$work/start.sh"

out=$(bash "$work/start.sh" "$work"); [ "$out" = started ] && ok "first start takes the lock" || bad "first start takes the lock ($out)"
sleep 0.5
# The script has exited, but its child sleep is still alive: the lock must be free.
if flock -n "$work/start.lock" true; then ok "child does not keep the lock after the start ends"; else bad "child keeps the lock"; fi

# A start while another holds the lock must fail at once.
exec 7>"$work/start.lock"; flock -n 7
out=$(bash "$work/start.sh" "$work"); rc=$?
[ "$rc" -ne 0 ] && [ "$out" = busy ] && ok "second start is refused while one runs" || bad "second start is refused (rc=$rc out=$out)"
exec 7>&-
kill "$(cat "$work/child.pid")" 2>/dev/null
echo "---"; echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
