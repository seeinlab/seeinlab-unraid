#!/bin/bash
export PATH="/usr/local/sbin:/usr/local/bin:${PATH:-/usr/bin:/bin}"  # emhttpd hooks run with a PATH without /usr/local: mdcmd lives there
# Stop the nix microVM and its helpers. Only touches nix resources.
# Order: power button through the CH API, wait up to STOP_TIMEOUT, then a forced kill of the recorded PID only.
set -uo pipefail
. "${NIX_CFG:-/boot/config/plugins/nix/nix.cfg}"
. "$(dirname "$0")/nix-procs.sh"

ch_pid=$(cat "$RUN/ch.pid" 2>/dev/null || true)
if [ -n "$ch_pid" ] && kill -0 "$ch_pid" 2>/dev/null; then
  curl -s --max-time 5 --unix-socket "$RUN/api.sock" -X PUT http://localhost/api/v1/vm.power-button -o /dev/null \
    -w "power button: %{http_code}\n" 2>/dev/null
  for _ in $(seq 1 "${STOP_TIMEOUT:-60}"); do kill -0 "$ch_pid" 2>/dev/null || break; sleep 1; done
  if kill -0 "$ch_pid" 2>/dev/null; then
    echo "guest still running after ${STOP_TIMEOUT:-60}s, forcing ch pid $ch_pid"
    kill -KILL "$ch_pid" 2>/dev/null
  fi
fi

for f in virtiofsd virtiofs-mirror listener; do
  pid=$(cat "$RUN/$f.pid" 2>/dev/null) || continue
  kill -0 "$pid" 2>/dev/null && { kill "$pid"; echo "$f ($pid) stopped"; }
done
# Anything left from earlier starts (the pid files only know the last ones).
stop_own_procs
rm -f "$RUN"/ch.pid "$RUN"/virtiofsd.pid "$RUN"/virtiofs-mirror.pid "$RUN"/listener.pid
rm -f "$RUN/api.sock" "$RUN/vsock.sock" "$RUN/vsock.sock_1024" "$RUN/virtiofs.sock" "$RUN/virtiofs-mirror.sock"

if [ "${NIX_NO_NET:-0}" != 1 ]; then
iptables -t nat -D POSTROUTING -s "$GUEST_NET" ! -d "$GUEST_NET" -o br0 -j MASQUERADE 2>/dev/null
iptables -D FORWARD -i "$TAP" -o br0 -j ACCEPT 2>/dev/null
iptables -D FORWARD -i br0 -o "$TAP" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
ip link del "$TAP" 2>/dev/null && echo "tap removed"
fi
