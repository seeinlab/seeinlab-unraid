#!/bin/bash
# Host-side dispatcher for the nix plugin. One request line per vsock connection, run as root.
# Fixed verbs only. Every object is read from the spec the guest put on the share:
#   $STATE/apps/<name>/spec.json    (Network, App)
# Ownership: containers and networks this plugin creates carry the label nix.owner=nix.
# Production containers and networks are never named by a verb.
#
# Reply contract: the last line is always "RESULT ok" or "RESULT fail". The guest counts a
# request as done only on "RESULT ok". No reply, a reset connection, or a denial is a failure.
. "${NIX_CFG:-/boot/config/plugins/nix/nix.cfg}"
read -ra argv <<< "$(cat)"
verb=${argv[0]:-}; name=${argv[1]:-}; extra=${#argv[@]}

# Keep one previous copy of the request log once it passes the cap.
req="$LOG/requests.log"
[ -f "$req" ] && [ "$(stat -c %s "$req")" -gt "$LOG_MAX_BYTES" ] && mv -f "$req" "$req.1"
printf '%s %s %s\n' "$(date -Is)" "$verb" "$name" >> "$req"

ok_test()  { [[ "$1" =~ ^ctl-test-[a-z0-9][a-z0-9-]{0,39}$ ]]; }
ok_app()   { [[ "$1" =~ ^[a-z][a-z0-9-]{0,30}$ ]]; }
ok_net()   { [[ "$1" =~ ^nx-[a-z][a-z0-9-]{0,27}$ ]]; }
spec()     { cat "$STATE/apps/$1/spec.json"; }
# "absent" is only trusted when Docker answered. A dead daemon must never look like "already gone".
docker_up() { docker info >/dev/null 2>&1 || { echo "denied: docker unavailable"; return 1; }; }

dispatch() {
  case "$verb" in
    status) [ "$extra" -eq 1 ] && uptime || { echo "denied: arguments"; return 1; } ;;
    ps)
      docker_up || return 1
      docker ps -a --filter name=^ctl-test- --filter name=^app- --format '{{.Names}} {{.State}} {{.Image}}' ;;

    # ---- test container (start/stop only, name ctl-test-*) ----
    inspect)
      ok_test "$name" || { echo "denied: name not allowed"; return 1; }
      docker inspect --format '{{.Name}} state={{.State.Status}} image={{.Config.Image}}' "$name" 2>&1 ;;
    start)
      ok_test "$name" || { echo "denied: name not allowed"; return 1; }
      docker start "$name" 2>&1 && echo "start ok: $name" || return 1 ;;
    stop)
      ok_test "$name" || { echo "denied: name not allowed"; return 1; }
      docker stop -t 2 "$name" 2>&1 && echo "stop ok: $name" || return 1 ;;

    # ---- Network kind: nx-* only ----
    net-ensure)
      ok_net "$name" || { echo "denied: network name not allowed"; return 1; }
      [ -f "$STATE/apps/$name/spec.json" ] || { echo "denied: no spec"; return 1; }
      docker_up || return 1
      s=$(spec "$name")
      driver=$(jq -r '.driver // "bridge"' <<< "$s")
      parent=$(jq -r '.parent // empty' <<< "$s")
      subnet=$(jq -r '.subnet' <<< "$s"); gw=$(jq -r '.gateway' <<< "$s")
      internal=$(jq -r '.internal // false' <<< "$s")
      flags=(); [ "$internal" = true ] && flags+=(--internal)
      [ "$driver" = macvlan ] && flags+=(-o "parent=$parent")
      if docker network inspect "$name" >/dev/null 2>&1; then
        cur=$(docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{.Gateway}}{{end}}' "$name")
        cur_int=$(docker network inspect -f '{{.Internal}}' "$name")
        cur_drv=$(docker network inspect -f '{{.Driver}}' "$name")
        cur_par=$(docker network inspect -f '{{index .Options "parent"}}' "$name")
        if [ "$cur" = "$subnet $gw" ] && [ "$cur_int" = "$internal" ] && [ "$cur_drv" = "$driver" ] && [ "$cur_par" = "$parent" ]; then
          echo "net unchanged: $name"; return 0
        fi
        # Stopped containers count too: they keep the attachment, and rm/recreate would break them.
        if [ -n "$(docker ps -aq --filter "network=$name")" ]; then
          echo "denied: $name has attached containers, refusing to change $cur $cur_drv -> $subnet $gw $driver"; return 1
        fi
        [ "$(docker network inspect -f '{{index .Labels "nix.owner"}}' "$name")" = nix ] || { echo "denied: network not owned by nix"; return 1; }
        docker network rm "$name" >/dev/null 2>&1 || { echo "denied: network rm failed"; return 1; }
      fi
      docker network create --driver "$driver" --subnet "$subnet" --gateway "$gw" "${flags[@]}" \
        --label nix.owner=nix "$name" >/dev/null 2>&1 && echo "net ok: $name $driver $subnet" || { echo "net create FAILED: $name"; return 1; } ;;
    net-remove)
      ok_net "$name" || { echo "denied: network name not allowed"; return 1; }
      docker_up || return 1
      if [ -z "$(docker network ls -q --filter "name=^$name\$")" ]; then echo "net absent: $name"; return 0; fi
      [ "$(docker network inspect -f '{{index .Labels "nix.owner"}}' "$name")" = nix ] || { echo "denied: network not owned by nix"; return 1; }
      # Stopped containers keep their attachment in the config, so count them too (not only .Containers).
      if [ -n "$(docker ps -aq --filter "network=$name")" ]; then
        echo "denied: $name has attached containers"; return 1; fi
      docker network rm "$name" >/dev/null 2>&1 && echo "net removed: $name" || { echo "net remove FAILED: $name"; return 1; } ;;

    # ---- App kind (k8s-style spec, rendered here into docker create/connect/start) ----
    app-apply)
      ok_app "$name" || { echo "denied: app name not allowed"; return 1; }
      [ -f "$STATE/apps/$name/spec.json" ] || { echo "denied: no spec"; return 1; }
      docker_up || return 1
      s=$(spec "$name")
      hash=$(sha256sum "$STATE/apps/$name/spec.json" | cut -d' ' -f1)
      img=$(jq -r '.image' <<< "$s")
      # Default-route network first (docker create attaches it at gw-priority 0). The others connect at -1,
      # so the default wins by priority, not by connect order. Tested on Docker 29.5.3, survives restart.
      nets=$(jq -r '(.networks // []) | sort_by(.defaultRoute | not) | .[].name' <<< "$s")
      for n in $nets; do ok_net "$n" || { echo "denied: network not allowed: $n"; return 1; }; done
      first=$(head -n1 <<< "$nets")
      rest=$(tail -n +2 <<< "$nets")
      args=(--name "app-$name" --restart no --label nix.owner=nix --label "nix.spec=$hash")
      while read -r p; do [ -n "$p" ] && args+=(-p "$p"); done < <(jq -r '.ports[]?' <<< "$s")
      while IFS='=' read -r k v; do [ -n "$k" ] && args+=(-e "$k=$v"); done < <(jq -r '.env // {} | to_entries[] | "\(.key)=\(.value)"' <<< "$s")
      [ -n "$first" ] && args+=(--network "$first")
      cur=$(docker inspect -f '{{index .Config.Labels "nix.spec"}}' "app-$name" 2>/dev/null)
      running=$(docker inspect -f '{{.State.Running}}' "app-$name" 2>/dev/null)
      if [ "$cur" = "$hash" ] && [ "$running" = true ]; then echo "app unchanged: $name"; return 0; fi
      # Host-side checks: the spec comes from the guest-writable share, so Nix's checks are not enough.
      [[ "$img" =~ ^[a-z0-9._/-]+@sha256:[a-f0-9]{64}$ ]] || { echo "denied: image must be pinned by digest"; return 1; }
      while read -r p; do
        [[ -z "$p" || "$p" =~ ^[0-9]{1,5}:[0-9]{1,5}$ ]] || { echo "denied: bad port mapping"; return 1; }
      done < <(jq -r '.ports[]?' <<< "$s")
      if [ -n "$cur" ]; then
        [ "$(docker inspect -f '{{index .Config.Labels "nix.owner"}}' "app-$name")" = nix ] || { echo "denied: container not owned by nix"; return 1; }
        docker rm -f "app-$name" >/dev/null 2>&1
      fi
      # Optional command, run inside the container after the image (for images with no long-running default).
      cmd=(); while read -r c; do cmd+=("$c"); done < <(jq -r '.command[]?' <<< "$s")
      docker create "${args[@]}" "$img" "${cmd[@]}" >/dev/null 2>&1 || { echo "app create FAILED: $name"; return 1; }
      for n in $rest; do
        docker network connect --gw-priority -1 "$n" "app-$name" >/dev/null 2>&1 || { echo "app network connect FAILED: $name $n"; return 1; }
      done
      docker start "app-$name" >/dev/null 2>&1 || { echo "app start FAILED: $name"; return 1; }
      # A container that exits at once is a failure, not an ok: check it is still running after a moment.
      sleep 2
      [ "$(docker inspect -f '{{.State.Running}}' "app-$name")" = true ] \
        || { echo "app exited at start: $name (exit $(docker inspect -f '{{.State.ExitCode}}' "app-$name"))"; return 1; }
      echo "app ok: $name" ;;
    app-remove)
      ok_app "$name" || { echo "denied: app name not allowed"; return 1; }
      docker_up || return 1
      # Absent means the name is not listed at all. An existing container without our label is a refusal.
      if [ -z "$(docker ps -aq --filter "name=^app-$name\$")" ]; then echo "app absent: $name"; return 0; fi
      cur=$(docker inspect -f '{{index .Config.Labels "nix.owner"}}' "app-$name" 2>/dev/null) || { echo "app inspect FAILED: $name"; return 1; }
      [ "$cur" = nix ] || { echo "denied: container not owned by nix"; return 1; }
      docker rm -f "app-$name" >/dev/null 2>&1 && echo "app removed: $name" || { echo "app remove FAILED: $name"; return 1; } ;;

    *) echo "denied: verb not allowed"; return 1 ;;
  esac
}

out=$(dispatch); rc=$?
[ -n "$out" ] && printf '%s\n' "$out"
if [ "$rc" -eq 0 ]; then echo "RESULT ok"; else echo "RESULT fail"; fi
