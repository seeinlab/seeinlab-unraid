{ config, pkgs, lib, comin, ... }:

let
  # One request line to the host dispatcher (vsock CID 2, port 1024). Fixed verbs only; the
  # host decides what is allowed, so this client is a convenience, not a security boundary.
  unraidctl = pkgs.writeShellApplication {
    name = "unraidctl";
    runtimeInputs = [ pkgs.socat ];
    text = ''
      if [ "$#" -eq 0 ]; then
        echo "usage: unraidctl status|ps|inspect NAME|start NAME|stop NAME" >&2
        exit 2
      fi
      printf '%s\n' "$*" | socat -t 300 - VSOCK-CONNECT:2:1024
    '';
  };
in
{
  imports = [ ./apps.nix ];
  # Passed to apps.nix so the reconciler can call the host through the same client.
  _module.args.unraidctl = unraidctl;

  networking.hostName = "unraid";
  # comin looks up nixosConfigurations.<hostname> in the flake; set explicitly so the name is not implicit.
  services.comin.hostname = "unraid";

  # The config mirror, read-only, from a host folder outside the state share (see nix-up.sh).
  fileSystems."/mirror" = {
    device = "mirror";
    fsType = "virtiofs";
    options = [ "ro" ];
  };
  networking.useDHCP = false;
  # The NAT path is IPv4 only. Without this, nix and curl wait on AAAA records first.
  networking.enableIPv6 = false;
  # The static NAT address has no DHCP to fill resolv.conf, so the resolver is set here.
  # Set these to your own resolver. The guest reaches DNS through the host NAT.
  networking.nameservers = [ "1.1.1.1" "9.9.9.9" ];
  # NetworkManager waits for DHCP and would block network-online.target, so it stays off.
  networking.networkmanager.enable = lib.mkForce false;
  networking.wireless.enable = lib.mkForce false;
  services.openssh.enable = lib.mkForce false;
  networking.firewall.enable = false;

  # Static address on the host-only NAT subnet (see host/nat-up.sh). No LAN address.
  systemd.network.enable = true;
  systemd.network.networks."10-eth0" = {
    # Any ethernet device: NixOS does not name the virtio NIC eth0 by default.
    matchConfig.Type = "ether";
    address = [ "10.77.0.2/24" ];
    gateway = [ "10.77.0.1" ];
    dns = [ "1.1.1.1" ];
  };

  boot.initrd.availableKernelModules = [ "virtio_net" "virtio_pci" "virtio_blk" "virtiofs" "virtio_balloon" "ext4" ];
  # Root is a disk (virtio-blk, ext4). The nix store lives there, not in RAM.
  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };
  boot.loader.grub.enable = false;
  # virtio_balloon with free page reporting: the host gets back the RAM the guest does not use.
  boot.kernelModules = [ "vmw_vsock_virtio_transport" "virtio_balloon" ];
  # No ZFS in this guest.
  boot.supportedFilesystems = lib.mkForce [ "ext4" "vfat" ];

  # Journal is kept small and capped (it lives on the disk root now).
  services.journald.settings.Journal = {
    SystemMaxUse = "32M";
    RuntimeMaxUse = "32M";
  };
  boot.kernelParams = [ "console=ttyS0" "panic=1" ];

  # Persistent state: the host exports /mnt/user/system/nix/state as this virtiofs tag.
  fileSystems."/state" = {
    device = "state";
    fsType = "virtiofs";
    options = [ "nofail" ];
  };

  # Guest root's home lives on the share, so ~/.config/nixos survives VM restarts and resets.
  users.users.root.home = lib.mkForce "/state/root";
  systemd.tmpfiles.rules = [ "d /state/root 0700 root root -" ];

  environment.systemPackages = [ pkgs.git pkgs.socat pkgs.jq unraidctl ];

  # Start-up step (boot counter and a host ping), run after /state is mounted.
  systemd.services.unraid-nix-init = {
    description = "unraid-nix boot bookkeeping, config clone and host-provided boot script";
    wantedBy = [ "multi-user.target" ];
    after = [ "state.mount" "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ pkgs.git pkgs.coreutils pkgs.bash unraidctl ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      n=$(cat /state/boot-count 2>/dev/null || echo 0)
      n=$((n + 1))
      echo "$n" > /state/boot-count
      echo "unraid-nix: boot $n"

      # ~/.config/nixos lives on the share. First boot clones it from the bundle the host staged.
      if [ ! -d /state/root/.config/nixos/.git ] && [ -f /state/bootstrap/nixos.bundle ]; then
        mkdir -p /state/root/.config
        git clone -q -b main /state/bootstrap/nixos.bundle /state/root/.config/nixos && echo "unraid-nix: cloned config from bundle"
      fi

      # Host-provided boot script (the entrypoint, like a fly.io machine config). Its log goes to the share.
      if [ -x /state/bootstrap/on-boot.sh ]; then
        /state/bootstrap/on-boot.sh > /state/last-boot.log 2>&1 || echo "unraid-nix: on-boot.sh failed (see last-boot.log)"
      fi
    '';
  };

  nixpkgs.overlays = [ comin.overlays.default ];

  # comin pulls the config repo and runs `nix build` inside the guest.
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  # Builds stay small: one job at a time, and collect old paths often.
  nix.settings.max-jobs = 1;
  nix.settings.cores = 2;
  nix.gc = {
    automatic = true;
    dates = "hourly";
    options = "--delete-older-than 1h";
  };

  # Pull-based GitOps. The remote is the config repo on the share (created by the host).
  # Commits pushed there are built in the guest and switched to.
  services.comin = {
    enable = true;
    remotes = [{
      name = "origin";
      url = "file:///mirror/unraid-nix.git";
      branches.main.name = "main";
      poller.period = 60;
    }];
  };

  # Records the running generation on the share, so a test (or the owner) can see what switched.
  # comin must survive a failed fetch or build: restart it, do not stay down.
  systemd.services.comin.serviceConfig = {
    Restart = "always";
    RestartSec = 10;
  };

  # Runs after each comin deployment (the new generation is already current).
  services.comin.postDeploymentCommand = toString (pkgs.writeShellScript "comin-post-deployment" ''
    mkdir -p /state/comin
    readlink /run/current-system > /state/comin/active-generation
  '');

  # Status for the host: comin's state and its journal, refreshed every minute.
  systemd.services.comin-status = {
    description = "write comin status to the share";
    after = [ "state.mount" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "comin-status" ''
        mkdir -p /state/comin
        {
          date -Is
          readlink /run/current-system
          systemctl is-active comin
          echo "--- memory"
          ${pkgs.gnugrep}/bin/grep -E "^(MemTotal|MemFree|MemAvailable|Buffers|Cached|Shmem|SReclaimable):" /proc/meminfo
          echo "--- load $(cat /proc/loadavg)"
          echo "--- virtio devices"
          for d in /sys/bus/virtio/devices/*; do echo "$(basename $d) id=$(cat $d/device 2>/dev/null) driver=$(basename "$(readlink $d/driver 2>/dev/null)" 2>/dev/null)"; done
          echo "--- balloon: $(${pkgs.gnugrep}/bin/grep -c virtio_balloon /proc/modules 2>/dev/null) module(s) loaded"
          echo "--- top rss"
          ${pkgs.procps}/bin/ps -eo rss,comm --sort=-rss | head -6
          echo "--- nix store entries: $(ls /nix/store | wc -l)"
          echo "--- mounts"
          ${pkgs.gnugrep}/bin/grep -E " (/|/nix/store|/state) " /proc/mounts | cut -c1-120
          echo "--- probes"
          ${pkgs.iproute2}/bin/ip -4 -br addr 2>&1 || true
          ${pkgs.iproute2}/bin/ip route 2>&1 | head -3
          echo "--- resolv.conf:"; cat /etc/resolv.conf 2>&1
          echo "--- dig via resolver:"; ${pkgs.bind.dnsutils}/bin/dig +time=4 +tries=1 @1.1.1.1 github.com A +short 2>&1 | head -3; echo "rc=$?"
          echo "--- dig via 1.1.1.1:"; ${pkgs.bind.dnsutils}/bin/dig +time=4 +tries=1 @1.1.1.1 github.com A +short 2>&1 | head -3
          ${pkgs.curl}/bin/curl -sS -m 15 -o /dev/null -w "https github.com -> %{http_code}\n" https://github.com/ 2>&1 || true
          ${pkgs.curl}/bin/curl -sS -m 15 -4 -o /dev/null -w "https (ipv4) github.com -> %{http_code}\n" https://github.com/ 2>&1 || true
          ${pkgs.curl}/bin/curl -sS -m 15 -o /dev/null -w "https codeload -> %{http_code}\n" https://codeload.github.com/ 2>&1 || true
          echo "--- ca bundle: $(ls -l /etc/ssl/certs/ca-certificates.crt 2>&1 | cut -c1-80)"
          journalctl -u comin -n 80 --no-pager
        } > /state/comin/status.txt 2>&1
      '';
    };
  };
  systemd.timers.comin-status = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "30s";
      OnUnitActiveSec = "60s";
    };
  };

  # Visible marker for the comin test: it changes the toplevel, so comin really switches.
  environment.etc."comin-test-marker".text = "gen-R\n";

  documentation.enable = false;
  system.stateVersion = "25.11";
}
