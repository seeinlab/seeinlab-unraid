# Architecture

The plugin has three parts: the **host** (Unraid, with the plugin scripts), the **VM** (Cloud Hypervisor, started by the host), and the **guest** (NixOS inside the VM, which decides what the host should run).

```
 Unraid host                                    NixOS guest (microVM)
 ───────────────────────────────────────        ───────────────────────────────────
 Settings page, event hooks                      comin: pulls the config from /mirror
 nix-up.sh / nix-down.sh  ── starts/stops ──▶   NixOS system (flake nixosConfigurations.unraid)
 repo-sync.sh  ── fetches repo ──▶ mirror        reconciler (apps.nix): desired state
 virtiofsd  "state"  (rw) ◀──────────────────▶   /state   (manifests, spec.json, boot info)
 virtiofsd  "mirror" (ro) ──────────────────▶   /mirror  (git repo, read only)
 nix-dispatch.sh  ◀── vsock port 1024 ──────    unraidctl (socat, CID 2)
 docker, nx-* networks, App containers
```

## Host

| Piece | Path (on Unraid) | Role |
|---|---|---|
| Plugin files | `/usr/local/emhttp/plugins/nix/` | Settings page, hooks, scripts. Unraid keeps them in RAM and reinstalls them at boot from the package on the flash |
| Flash config | `/boot/config/plugins/nix/nix.cfg` | Settings. Kept across upgrades and removes |
| Flash artifacts | `/boot/config/plugins/nix/artifacts/` | Cloud Hypervisor, virtiofsd, socat, kernel, initrd, cmdline. Copied back to the share at install |
| Share folder | `/mnt/user/system/nix/` | Running copies: `bin/`, `boot/` (kernel, initrd, `root.raw`), `state/`, `mirror/`, `log/` |
| Runtime | `/var/run/nix/` | Pid files and sockets (`ch.pid`, `api.sock`, `vsock.sock_1024`, …) |
| Cron | `/boot/config/plugins/dynamix/nix-pull.cron` | Every 10 minutes: pull a newer release, sync the config repo |

The host starts the VM in this order (`nix-up.sh`):

1. Stop any leftover processes of this plugin (matched by path, never other processes).
2. Sync the config repo into the mirror (a failed sync is not fatal: the VM starts with the mirror it has).
3. Create the TAP device and NAT for the guest subnet `10.77.0.0/24` only.
4. Start virtiofsd for the `state` share (read-write) and the `mirror` share (read-only).
5. Start Cloud Hypervisor with the kernel, initrd, cmdline, memory, balloon, disk and the two shares.
6. Start the vsock listener on port 1024, which runs the dispatcher for each connection.

## VM

Cloud Hypervisor runs the guest with the settings from `nix.cfg`: `RAM_MB` (memory, shared for virtiofs), `CPUS` (boot vCPUs, optional `CPU_AFFINITY`), and `BALLOON_MB` (memory the guest gives back to the host, with free page reporting). The root disk is `root.raw`, an ext4 image labelled `nixos`.

Stop (`nix-down.sh`) presses the power button through the Cloud Hypervisor API, waits up to `STOP_TIMEOUT` seconds for the guest to power off, and only then kills the recorded pid. Nothing else is killed.

## Guest

The guest is a NixOS system built from a flake. Its hostname is `unraid`, and comin looks for `nixosConfigurations.unraid`.

- **comin** runs `nixos-rebuild` from the config in `/mirror` (branch `main`). The mirror is read-only, so the guest cannot change the config it pulls from.
- **Persistent state** lives in `/state` (the `state` share). The root home is `/state/root`.
- **Reconciler** (`apps.nix` in the guest flake): takes the desired state from `guest/apps/<name>/app.yaml` (see below) and asks the host to make it true.
- **unraidctl** is the guest's client for the host dispatcher (`socat` to vsock CID 2, port 1024).

### Desired state

Each object is a manifest in the guest flake, under `apps/<name>/app.yaml`:

| Kind | What it makes | Sync policy |
|---|---|---|
| `Network` | A Docker network `nx-<name>` with a fixed subnet and gateway | Always automated |
| `App` | One container from an image pinned by digest, run with `docker run` (no compose). Optional `command` runs in the container after the image | `automated` (recreated if it disappears, removed with its manifest) or `manual` (only on sync) |

### Dispatcher verbs

The host accepts only these verbs (`nix-dispatch.sh`). Anything else is denied.

| Verb | Effect |
|---|---|
| `status` | Host uptime |
| `ps` | List containers (only when Docker answers) |
| `inspect NAME`, `start NAME`, `stop NAME` | Act on one container |
| `net-ensure NAME`, `net-remove NAME` | Create or remove an `nx-*` network |
| `app-apply NAME`, `app-remove NAME` | Create or remove an App from its spec |

An App counts as ok only when its container is still running a moment after start; a container that exits at start is a failure.

Each reply ends with `RESULT ok` or `RESULT fail`. The guest counts a request as done only on `RESULT ok`. No reply, a reset connection or a denial counts as a failure.

### Ownership

Containers and networks created by the plugin carry the label `nix.owner=nix`. The host names only the objects that match the name patterns (`ctl-test-*` for tests, `nx-*` for networks, a lowercase name for apps). Containers that the plugin did not create are never named by a verb, so production containers stay out of reach.

## Config repo and mirror

`repo-sync.sh` fetches the repo set in `REPO_URL`, branch `REPO_BRANCH`. When `REPO_SUBDIR` is set, only that folder is taken as the root of the mirror (a subtree split), so one shared repo can hold several hosts. The mirror is always `main`, so the guest config does not change when the repo changes. The sync takes a lock, so the cron and Start never run it at the same time.

See [configuration.md](configuration.md) for the settings and [operations.md](operations.md) for how a repo change reaches the guest.
