# Security

This page lists what the plugin trusts, what it does not, and what is still open.

## Trust boundaries

| Party | Trust | Why |
|---|---|---|
| Unraid host and root | Full | The plugin runs as root on the host, and the host owns the array, Docker and the flash |
| Guest (NixOS VM) | Limited | It runs code from its config repo. The host accepts only fixed verbs from it and checks every name |
| Config repo | Trusted by you | Whatever the repo's flake says runs in the guest. Only point `REPO_URL` at a repo you control |
| GitHub releases | Trusted for the package | Every download is checked against `SHA256SUMS`, and the package against the checksum pinned in `nix.plg` |

## What the host enforces

- **Fixed verbs.** The dispatcher accepts `status`, `ps`, `inspect`, `start`, `stop`, `net-ensure`, `net-remove`, `app-apply` and `app-remove`. Anything else is denied. See [architecture.md](architecture.md#dispatcher-verbs).
- **Name patterns.** Container and network names must match a pattern (`ctl-test-*`, `nx-*`, or a lowercase app name). A verb cannot name anything else.
- **Ownership label.** Objects the plugin creates carry `nix.owner=nix`. Production containers and networks are never named by a verb.
- **Host checks.** The host reads the spec from the state share and checks it again; the guest's client is a convenience, not a security boundary.
- **No silent success.** A reply counts as done only on `RESULT ok`. When Docker is down, `absent` is never reported, so a dead daemon cannot look like "already gone".
- **Read-only mirror.** The guest sees the config repo through the `mirror` share, exported read-only. The guest can read it and cannot change the config that comin pulls.
- **Kill by pid only.** Stop kills the recorded Cloud Hypervisor pid. Leftover processes are matched by their full path, so other processes on the host are never touched.
- **Credentials stay in files.** `REPO_AUTH_FILE` holds a path; the token or key is in a file under `/boot/config/plugins/nix/` with mode 600 or 400. The settings page and `nix.cfg` never store the secret.
- **Settings validation.** The Settings page accepts only the keys and value formats listed in [configuration.md](configuration.md). Paths are checked against allowed prefixes.

## What is shared with the guest

- The `state` share is **read-write** for the guest. The guest writes its manifests, sync requests and status there. The host treats everything in it as input and checks it, but the share is the boundary the guest can write to.
- The guest can write `/state/bootstrap/on-boot.sh`, and the guest's boot step runs it as root. This only affects the guest, which is already root there; the plugin never writes that file.
- The guest's memory is shared with the host (`shared=on`, needed for virtiofs). It is not a security boundary against the host.
- The guest has network access through a NAT on `10.77.0.0/24`. Traffic from the guest to the LAN goes through `br0` with masquerade, as set in `nix-up.sh`.

## Known limits

- The public guest image uses public DNS (`1.1.1.1`, `9.9.9.9`), not your LAN resolver. Change `networking.nameservers` in `guest/guest.nix` if you need your own.
- The release package and root image are built from public sources. Each release's root image was scanned for private paths and names by hand; that scan is not a CI gate yet.
- The plugin has been tested on one Unraid host. Other hardware and array layouts are not covered.

## Reporting a problem

Open an issue on the GitHub repo. For a problem that could let a guest or a remote user act on the host, contact the maintainer ([@seeinlab](https://github.com/seeinlab)) privately before opening a public issue.
