# Guest flake

This folder is the NixOS guest that runs inside the microVM. It is the source of the release files `kernel`, `initrd` and `root.raw.gz`. The plugin itself does not build anything on Unraid.

## What is in it

| File | Role |
|---|---|
| `flake.nix` | Pins nixpkgs and comin. Outputs `nixosConfigurations.unraid` (the host name comin looks for) and the packages `kernel`, `initrd` and `disk` (a raw ext4 root image labelled `nixos`, 4 GiB) |
| `guest.nix` | The system: hostname `unraid`, the `/state` and `/mirror` shares, the network (NAT on `10.77.0.0/24`), comin's remote (`file:///mirror/nix.git`, branch `main`), and the `unraidctl` client for the host |
| `apps.nix` | The reconciler. Reads manifests under `apps/<name>/app.yaml` and applies `Network` and `App` objects through the host verbs (see [architecture](../docs/architecture.md#dispatcher-verbs)) |
| `apps/` | Desired state. Empty in this example: add one folder per object |

## Boot bookkeeping and the optional bootstrap

`nix-init` runs once per boot, after `/state` is mounted. It counts boots in `/state/boot-count`, then:

- If `/state/bootstrap/nixos.bundle` exists and `/state/root/.config/nixos` is not a git clone yet, it clones the bundle there (branch `main`).
- If `/state/bootstrap/on-boot.sh` exists and is executable, it runs it. Its output goes to `/state/last-boot.log`.

The plugin does not create these files. They are an optional hook for setups that want a script to run at every boot.

## Use your own guest config

The guest in this repo is an example. A real host keeps its own flake in its own repo and points the plugin at it (see [configuration](../docs/configuration.md#pointing-the-guest-at-your-own-config)). Your repo must define `nixosConfigurations.unraid`, and the file system labels and the `/state` and `/mirror` mounts must match `guest.nix`.

## Build the release files

Run on a Linux host with Nix and KVM:

```
bash scripts/build-release.sh <version> [guest-dir]
```

`build-release.sh` fetches cloud-hypervisor from GitHub, checks it against a pinned sha256, and builds virtiofsd and socat from nixpkgs (static). It builds the kernel, initrd and root image from this flake, writes the kernel command line (`init=/nix/var/nix/profiles/system/init root=LABEL=nixos rw …`), and gzips the root image. Output: `dist/release/` with `SHA256SUMS`.

The root image is built with `nix build .#disk` in this folder, so the first build downloads a large closure. The release root image is about 700 MB compressed.

## Before you publish a root image

The image contains the closure of the guest system. Check it for private paths, host names, IP addresses and tokens before you publish it (for example, search the decompressed image for your host and user names). Only nixpkgs text should match.
