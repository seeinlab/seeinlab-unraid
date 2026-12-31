# Sourced by nix-up.sh and nix-down.sh. Stops every process this plugin started, found by its binary path,
# not only the pids in the run folder: a restart overwrites the pid files and would leave the old ones running.
# Only processes whose command line starts with $BIN/<name> are touched (never another plugin's socat).
stop_own_procs() {
  local p pid cmd
  for p in /proc/[0-9]*; do
    pid=${p#/proc/}
    [ "$pid" = "$$" ] && continue
    cmd=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null) || continue
    case "$cmd" in
      "$BIN/socat "*|"$BIN/virtiofsd "*|"$BIN/cloud-hypervisor "*)
        kill "$pid" 2>/dev/null && echo "stopped leftover ${cmd%% *} ($pid)"
        ;;
    esac
  done
}
