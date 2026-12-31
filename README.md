# nix: manage Unraid with Nix

`nix` is an Unraid plugin that lets NixOS manage the Unraid host. A NixOS guest runs as a Cloud Hypervisor microVM. The guest pulls its configuration from a Git repository with [comin](https://github.com/nlewo/comin), declares the host's Docker networks and containers, and reconciles them through a fixed set of host verbs over vsock.

- **Status:** tested on Unraid 7.2.9 (install, fresh install with the guest root image download, upgrade, remove, settings, start and stop with the array, host pull of new releases, app lifecycle).
- **Not yet tested live:** a host with no earlier plugin config (the test kept `nix.cfg` on the flash).
- **License:** Apache-2.0. Third-party components and their licenses are listed in [NOTICE](NOTICE).

## Install

In Unraid, open **Plugins → Install Plugin** and paste:

```
https://raw.githubusercontent.com/seeinlab/unraid-nix-plugin/main/nix.plg
```

The installer downloads the release assets from GitHub and checks each one against `SHA256SUMS`. The guest root image (`root.raw.gz`) is downloaded only on the first install.

Then open **Settings → Nix** and press **Start Nix**. Autostart is on by default: the VM starts with the array and stops when the array stops.

## Requirements

- Unraid 6.12 or newer (the plugin declares `min="6.12.0"`). Tested on 7.2.9.
- A `br0` bridge for the host network, and `/mnt/user` (the array) mounted.
- For your own guest configuration: a Git repository with a NixOS flake that defines `nixosConfigurations.unraid` (see [docs/configuration.md](docs/configuration.md)).

Release notes are on the [releases page](https://github.com/seeinlab/unraid-nix-plugin/releases) and in the `<CHANGES>` section of [nix.plg](nix.plg).

## Documentation

| Document | What it covers |
|---|---|
| [docs/architecture.md](docs/architecture.md) | Host, VM and guest: how the pieces talk, the verbs, ownership labels |
| [docs/configuration.md](docs/configuration.md) | Every setting, its limits, and how to point the guest at your own repo |
| [docs/operations.md](docs/operations.md) | Start, stop, autostart, updates, logs, and troubleshooting |
| [docs/security.md](docs/security.md) | Trust boundaries and known limits |
| [docs/development.md](docs/development.md) | Repository layout, building, tests, and the release steps |
| [guest/README.md](guest/README.md) | The example guest flake and how the release root image is built |

## Repository layout

```
nix.plg              installer: version, package checksum, install and remove steps
src/                 files of the package, installed under /usr/local/emhttp/plugins/nix/
  cfg/               default settings (copied to the flash on first install)
  event/             Unraid event hooks (array started, started, stopping services)
  include/           PHP for the settings page
  scripts/           host scripts: start, stop, dispatcher, repo sync, pull, install, remove
  nix.page           the settings page
guest/               example guest flake (NixOS, comin, reconciler), used to build root.raw
scripts/             build-txz.sh (package), build-release.sh (release assets)
test/                local tests and read-only live checks
docs/                documentation
nix.xml              Community Apps template
ca_profile.xml       Community Apps submitter profile
```

## Development

```
bash scripts/build-txz.sh <version>   # builds dist/nix-<version>-x86_64-1.txz
bash test/run-tests.sh                 # local tests, no Unraid needed
```

The local tests never touch `/boot`, `/mnt/user`, iptables or a real VM. Live tests need a real Unraid host; see [docs/development.md](docs/development.md).
