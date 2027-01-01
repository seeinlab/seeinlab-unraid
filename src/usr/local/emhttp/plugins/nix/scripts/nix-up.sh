#!/bin/bash
export PATH="/usr/local/sbin:/usr/local/bin:${PATH:-/usr/bin:/bin}"  # emhttpd hooks run with a PATH without /usr/local: mdcmd lives there
# Start the nix microVM on Unraid. Run as root on the host.
# Order: NAT, virtiofsd (state share), Cloud Hypervisor (guest), vsock dispatcher listener.
set -euo pipefail
. "${NIX_CFG:-/boot/config/plugins/nix/nix.cfg}"
# Fail closed: the VM lives on /mnt/user, so it never starts before the shares are mounted.
mountpoint -q /mnt/user || { echo "nix up: /mnt/user is not mounted; not starting"; exit 1; }

mkdir -p "$RUN" "$LOG" "$STATE"
# One start at a time: a second start (button, array event, cron) fails at once instead of racing the first.
# The lock is fd 8; the processes started below close it, so they do not keep it after this script ends.
exec 8>"$RUN/start.lock"
flock -n 8 || { echo "nix up: another start is already running"; exit 1; }
. "$(dirname "$0")/nix-procs.sh"
# Clear leftovers first so the pid files match what is running.
stop_own_procs

# The guest pulls its config from the mirror. Sync it from the configured repo first.
# A failed sync is not fatal: the VM starts with the mirror it already has.
"$(dirname "$0")/repo-sync.sh" || echo "repo sync failed; starting with the existing mirror"
cmdline=$(cat "$BOOT/cmdline")

# Rotate logs before a new start: keep one previous copy of anything over the cap.
rotate() { [ -f "$1" ] && [ "$(stat -c %s "$1")" -gt "$LOG_MAX_BYTES" ] && mv -f "$1" "$1.1" || true; }
for f in serial ch virtiofsd listener requests; do rotate "$LOG/$f.log"; done

# 1. tap + NAT for the guest's own subnet only (nothing on br0 gets an address from us)
ip link show "$TAP" >/dev/null 2>&1 || ip tuntap add dev "$TAP" mode tap user root
ip addr show dev "$TAP" | grep -q "${GUEST_GW}/" || ip addr add "${GUEST_GW}/24" dev "$TAP"
ip link set "$TAP" up
iptables -t nat -C POSTROUTING -s "$GUEST_NET" ! -d "$GUEST_NET" -o br0 -j MASQUERADE 2>/dev/null \
  || iptables -t nat -A POSTROUTING -s "$GUEST_NET" ! -d "$GUEST_NET" -o br0 -j MASQUERADE
iptables -C FORWARD -i "$TAP" -o br0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i "$TAP" -o br0 -j ACCEPT
iptables -C FORWARD -i br0 -o "$TAP" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null \
  || iptables -I FORWARD 2 -i br0 -o "$TAP" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT

# 2. virtiofsd serves the plugin state folder to the guest as tag "state"
rm -f "$RUN/virtiofs.sock"
setsid nohup "$BIN/virtiofsd" --socket-path="$RUN/virtiofs.sock" --shared-dir="$STATE" --sandbox=none \
  > "$LOG/virtiofsd.log" 2>&1 8>&- < /dev/null &
echo $! > "$RUN/virtiofsd.pid"
for _ in $(seq 1 20); do [ -S "$RUN/virtiofs.sock" ] && break; sleep 0.5; done
[ -S "$RUN/virtiofs.sock" ] || { echo "virtiofsd did not come up"; exit 1; }

# 2b. The config mirror: a host-only folder outside the state share, exported to the guest read-only.
#     The guest can read it and cannot write it; comin pulls from it.
MIRROR_DIR="$NIX_HOME/mirror"
mkdir -p "$MIRROR_DIR"
rm -f "$RUN/virtiofs-mirror.sock"
setsid nohup "$BIN/virtiofsd" --socket-path="$RUN/virtiofs-mirror.sock" --shared-dir="$MIRROR_DIR" --readonly --sandbox=none \
  > "$LOG/virtiofs-mirror.log" 2>&1 8>&- < /dev/null &
echo $! > "$RUN/virtiofs-mirror.pid"
for _ in $(seq 1 20); do [ -S "$RUN/virtiofs-mirror.sock" ] && break; sleep 0.5; done
[ -S "$RUN/virtiofs-mirror.sock" ] || { echo "virtiofsd (mirror) did not come up"; exit 1; }

# 3. Cloud Hypervisor. virtiofs needs shared=on memory.
rm -f "$RUN/api.sock" "$RUN/vsock.sock" "$RUN/vsock.sock_1024"
setsid nohup "$BIN/cloud-hypervisor" \
  --kernel "$BOOT/bzImage" --initramfs "$BOOT/initrd" --cmdline "$cmdline" \
  --cpus "boot=${CPUS:-2}${CPU_AFFINITY:+,affinity=[${CPU_AFFINITY}]}" --memory "size=${RAM_MB:-4096}M,shared=on" \
  --balloon "size=$(( ${BALLOON_MB:-1024} * 1024 * 1024 )),deflate_on_oom=on,free_page_reporting=on" \
  --disk path="$BOOT/root.raw",image_type=raw \
  --fs tag=state,socket="$RUN/virtiofs.sock",num_queues=1,queue_size=512 \
  --fs tag=mirror,socket="$RUN/virtiofs-mirror.sock",num_queues=1,queue_size=512 \
  --net tap="$TAP",mac="$TAP_MAC" \
  --serial file="$LOG/serial.log" --console off \
  --api-socket "$RUN/api.sock" \
  --vsock cid=3,socket="$RUN/vsock.sock" \
  > "$LOG/ch.log" 2>&1 8>&- < /dev/null &
echo $! > "$RUN/ch.pid"

# 4. vsock listener: every connection to guest port 1024 runs the dispatcher once
setsid nohup "$BIN/socat" -t 300 UNIX-LISTEN:"$RUN/vsock.sock_1024",fork \
  EXEC:"$BIN/nix-dispatch.sh" > "$LOG/listener.log" 2>&1 8>&- < /dev/null &
echo $! > "$RUN/listener.pid"

echo "nix up: vm pid $(cat "$RUN/ch.pid"), virtiofsd pid $(cat "$RUN/virtiofsd.pid"), listener pid $(cat "$RUN/listener.pid")"
