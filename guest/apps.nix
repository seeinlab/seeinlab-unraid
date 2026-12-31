{ config, lib, pkgs, unraidctl, ... }:

# Desired state for the Unraid host. Manifests: guest/apps/<name>/app.yaml (k8s-style).
#   Network     nx-* docker network with a fixed subnet and gateway.
#   App         one container from an image pinned by digest. Rendered to spec.json and run by
#               the host with docker run (no compose).
# syncPolicy (App):
#   automated  the timer recreates the object if it disappears, and removing the manifest tears it down.
#   manual     nothing is applied until a sync. Sync = `nix-sync <name>` in the guest, or the host
#              writing /state/apps/<name>/sync-request.
# Networks are always automated: they are created and kept in line with the spec.
let
  appsDir = ./apps;
  # git does not track empty directories, so an empty desired state may have no apps/ at all.
  dirNames =
    if builtins.pathExists appsDir
    then builtins.attrNames (lib.filterAttrs (_: t: t == "directory") (builtins.readDir appsDir))
    else [ ];

  # Build-time YAML -> JSON with yq (IFD). The manifest is the only source of truth.
  readManifest = dir:
    builtins.fromJSON (builtins.readFile (pkgs.runCommand "${dir}-manifest.json"
      { nativeBuildInputs = [ pkgs.yq-go ]; } ''
        yq -o=json eval '.' ${appsDir + "/${dir}/app.yaml"} > $out
      ''));

  docs = map (dir:
    let m = readManifest dir; in {
      inherit dir;
      kind = m.kind or "";
      meta = m.metadata or { };
      spec = m.spec or { };
      top = builtins.attrNames m;
    }) dirNames;

  ofKind = k: lib.filter (d: d.kind == k) docs;
  networkDocs = ofKind "Network";
  networkNames = map (d: d.dir) networkDocs;

  # An App lists its networks. A single network is the default route. With several networks,
  # exactly one has defaultRoute: true; the host gives it priority 0 and the others -1.
  appNetworks = d:
    let raw = d.spec.networks or [ ];
    in map (n: {
      name = n.name or "";
      defaultRoute = n.defaultRoute or (builtins.length raw == 1);
    }) (lib.filter builtins.isAttrs raw);

  netProblems = d: n:
    let net = lib.findFirst (x: x.dir == n.name) null networkDocs;
    in
    lib.optional (net == null) "${d.dir}: network ${n.name} is not a Network manifest"
    ++ lib.optional (net != null && (net.spec.internal or false) && n.defaultRoute)
         "${d.dir}: network ${n.name} is internal and cannot be the default route";

  ipv4 = "[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+";
  nameOk = n: builtins.match "[a-z][a-z0-9-]{0,30}" n != null;
  keysOk = allowed: spec: lib.all (k: builtins.elem k allowed) (builtins.attrNames spec);

  problems = d:
    let
      s = d.spec;
      base =
        lib.optional (!builtins.elem d.kind [ "Network" "App" ]) "${d.dir}: kind must be Network or App"
        ++ lib.optional (!lib.all (k: builtins.elem k [ "apiVersion" "kind" "metadata" "spec" ]) d.top) "${d.dir}: unknown top-level key"
        ++ lib.optional ((d.meta.name or "") != d.dir) "${d.dir}: metadata.name must equal the directory name";
      policyOk = builtins.elem (s.syncPolicy or "") [ "automated" "manual" ];
    in
    base ++ (
      if d.kind == "Network" then
        lib.optional (builtins.match "nx-[a-z][a-z0-9-]{0,27}" d.dir == null) "${d.dir}: Network name must match nx-[a-z][a-z0-9-]{0,27}"
        ++ lib.optional (!keysOk [ "driver" "subnet" "gateway" "internal" "parent" ] s) "${d.dir}: unknown spec key for Network"
        ++ lib.optional (!builtins.elem (s.driver or "bridge") [ "bridge" "macvlan" ]) "${d.dir}: driver must be bridge or macvlan"
        ++ lib.optional ((s.driver or "bridge") == "macvlan" && !(s ? parent)) "${d.dir}: macvlan needs spec.parent (the host interface, e.g. a VLAN sub-interface)"
        ++ lib.optional ((s.driver or "bridge") == "bridge" && s ? parent) "${d.dir}: spec.parent is only for macvlan"
        ++ lib.optional (builtins.match "${ipv4}/[0-9]+" (s.subnet or "") == null) "${d.dir}: spec.subnet must be a CIDR"
        ++ lib.optional (builtins.match ipv4 (s.gateway or "") == null) "${d.dir}: spec.gateway must be an IPv4 address"
        ++ lib.optional (!builtins.isBool (s.internal or false)) "${d.dir}: spec.internal must be true or false"
      else if d.kind == "App" then
        lib.optional (!nameOk d.dir) "${d.dir}: App name must match [a-z][a-z0-9-]{0,30}"
        ++ lib.optional (!keysOk [ "syncPolicy" "image" "ports" "env" "networks" "command" ] s) "${d.dir}: unknown spec key for App"
        ++ lib.optional (!policyOk) "${d.dir}: spec.syncPolicy must be automated or manual"
        ++ lib.optional (!lib.hasInfix "@sha256:" (s.image or "")) "${d.dir}: spec.image must be pinned by digest (@sha256:...)"
        ++ lib.optional (!lib.all (p: builtins.match "[0-9]+:[0-9]+" p != null) (s.ports or [ ])) "${d.dir}: spec.ports entries must be HOST:CONTAINER"
        ++ lib.optional (s ? networks && !(builtins.isList s.networks && s.networks != [ ])) "${d.dir}: spec.networks must be a non-empty list"
        ++ lib.optional (!lib.all (n: builtins.isAttrs n && keysOk [ "name" "defaultRoute" ] n) (s.networks or [ ]))
             "${d.dir}: unknown key in spec.networks entry (allowed: name, defaultRoute)"
        ++ lib.concatMap (n: netProblems d n) (appNetworks d)
        ++ lib.optional (builtins.length (appNetworks d) > 1 && builtins.length (lib.filter (n: n.defaultRoute) (appNetworks d)) != 1)
             "${d.dir}: with several networks exactly one must set defaultRoute: true"
      else [ ]);

  allProblems = lib.concatMap problems docs;

  # One desired entry per object. file is the store path the reconciler copies to the share.
  networkEntry = d: {
    kind = "Network";
    name = d.dir;
    policy = "automated";
    target = "spec.json";
    file = pkgs.writeText "${d.dir}-spec.json" (builtins.toJSON {
      driver = d.spec.driver or "bridge";
      parent = d.spec.parent or null;
      subnet = d.spec.subnet;
      gateway = d.spec.gateway;
      internal = d.spec.internal or false;
    });
  };

  appEntry = d: {
    kind = "App";
    name = d.dir;
    policy = d.spec.syncPolicy;
    target = "spec.json";
    file = pkgs.writeText "${d.dir}-spec.json" (builtins.toJSON {
      image = d.spec.image;
      ports = d.spec.ports or [ ];
      env = d.spec.env or { };
      networks = appNetworks d;
      command = d.spec.command or [ ];
    });
  };

  desired = map networkEntry networkDocs
    ++ map appEntry (ofKind "App");

  desiredJson = pkgs.writeText "desired.json" (builtins.toJSON desired);

  reconcile = pkgs.writeShellApplication {
    name = "nix-reconcile";
    runtimeInputs = [ pkgs.jq pkgs.coreutils pkgs.gnugrep unraidctl ];
    text = ''
      DESIRED=/etc/nix/desired.json
      STATE=/state/apps
      OWNED=$STATE/.owned
      mkdir -p "$STATE"
      touch "$OWNED"
      new=$(mktemp)
      names=$(mktemp)
      trap 'rm -f "$new" "$names"' EXIT
      jq -r '.[].name' "$DESIRED" > "$names"

      # call VERB NAME: success only when the host's last line is "RESULT ok". No reply, a reset
      # connection, a denial or a failure all count as not done, so the object is kept and retried.
      call() {
        out=$(unraidctl "$1" "$2" 2>&1) || true
        if [ "$(printf '%s\n' "$out" | tail -n1)" = 'RESULT ok' ]; then
          return 0
        fi
        echo "nix: $1 $2 -> not done: $out"
        return 1
      }
      verb_for() {
        case "$1" in
          Network) echo net-ensure ;;
          App) echo app-apply ;;
        esac
      }
      remove_verb_for() {
        case "$1" in
          Network) echo net-remove ;;
          App) echo app-remove ;;
        esac
      }

      # Desired objects, networks first.
      while IFS=$'\t' read -r kind name policy target file; do
        dir="$STATE/$name"
        mkdir -p "$dir"
        cp -f "$file" "$dir/$target"
        want=$(sha256sum "$dir/$target" | cut -d' ' -f1)
        applied=$(cat "$dir/applied.sha" 2>/dev/null || true)
        if [ "$policy" = automated ] || [ -f "$dir/sync-request" ]; then
          if call "$(verb_for "$kind")" "$name"; then
            echo "$want" > "$dir/applied.sha"
            rm -f "$dir/pending" "$dir/sync-request"
            echo "nix: $kind $name ok ($policy)"
          fi
        elif [ "$applied" != "$want" ]; then
          echo "$want" > "$dir/pending"
          echo "nix: $kind $name pending sync"
        else
          rm -f "$dir/pending"
        fi
        printf '%s\t%s\t%s\n' "$kind" "$name" "$policy" >> "$new"
      done < <(jq -r '.[] | [.kind, .name, .policy, .target, .file] | @tsv' "$DESIRED")

      # Objects no longer in the manifest: automated ones are removed now (containers and
      # networks only; host data is kept), manual ones wait for a sync.
      # Apps and stacks first, networks last: a network cannot go while a container still uses it.
      for pass in App Network; do
        while IFS=$'\t' read -r kind name policy; do
          [ -n "$name" ] || continue
          [ "$kind" = "$pass" ] || continue
          if grep -qx "$name" "$names"; then continue; fi
          dir="$STATE/$name"
          if [ "$policy" = automated ] || [ -f "$dir/sync-request" ]; then
            if call "$(remove_verb_for "$kind")" "$name"; then
              rm -rf "$dir"
              echo "nix: $kind $name removed"
            else
              printf '%s\t%s\t%s\n' "$kind" "$name" "$policy" >> "$new"
            fi
          else
            mkdir -p "$dir"
            touch "$dir/pending-removal"
            echo "nix: $kind $name removal pending sync"
            printf '%s\t%s\t%s\n' "$kind" "$name" "$policy" >> "$new"
          fi
        done < "$OWNED"
      done

      mv -f "$new" "$OWNED"
      trap - EXIT
      rm -f "$names"
    '';
  };

  sync = pkgs.writeShellApplication {
    name = "nix-sync";
    runtimeInputs = [ reconcile pkgs.coreutils ];
    text = ''
      if [ "$#" -ne 1 ]; then echo "usage: nix-sync <name>" >&2; exit 2; fi
      dir="/state/apps/$1"
      if [ ! -d "$dir" ]; then echo "unknown app: $1" >&2; exit 1; fi
      touch "$dir/sync-request"
      nix-reconcile
    '';
  };
in
{
  assertions = [
    {
      assertion = allProblems == [ ];
      message = lib.concatStringsSep "\n" allProblems;
    }
  ];

  environment.etc."nix/desired.json".source = desiredJson;
  environment.systemPackages = [ reconcile sync ];

  systemd.services.nix-reconcile = {
    description = "nix apps reconciler";
    after = [ "state.mount" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${reconcile}/bin/nix-reconcile";
    };
  };
  systemd.timers.nix-reconcile = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "90s";
      OnUnitActiveSec = "60s";
    };
  };
}
