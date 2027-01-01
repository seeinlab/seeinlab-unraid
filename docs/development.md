# Development

## Layout

See the layout in the [README](../README.md#repository-layout). The package is built from `src/` only: whatever is under `src/usr/` ends up on the host. Everything else in the repo (tests, docs, the guest flake) stays out of the package.

## Build the package

```
bash scripts/build-txz.sh 2026.12.47
```

Writes `dist/nix-2026.12.47-x86_64-1.txz` and its `.sha256`. The archive is reproducible: sorted names, fixed mtime, owner 0.

## Tests

| Command | Covers | Needs |
|---|---|---|
| `bash test/run-tests.sh` | Install, upgrade keeps settings, bad checksum refused, remove keeps data, cron, icon, settings merge, leftover process stop, host pull (6 cases), settings validation (PHP, when `php` is in PATH) | bash, tar, sha256sum. Never touches `/boot`, `/mnt/user`, iptables or a VM |
| `bash test/repo_sync_test.sh` | Repo sync: subtree split, fast path, auth refusals, failed fetch keeps the mirror | git, bash. Uses local `file://` repos |
| `php test/settings_test.php` | Settings validation and atomic save | PHP 8 |

`run-tests.sh` builds the package first, so it tests what `src/` contains now.

## Live tests

These run against a real Unraid host. They change nothing unless noted.

- **`test/live/check.sh`** (read only). Checks the installed version, hooks, scripts, kernel checksums against the release, autostart, repo token mode, the running VM, Docker, and the guest's status file.

  ```
  HOST=root@<host> KEY=~/.ssh/<key> EXPECT_SUBDIR=unraid bash test/live/check.sh
  ```

  Kernel checks use `dist/release/SHA256SUMS`. Copy it there from the release, or the kernel line fails.

- **`test/live/cycle.js`** (changes state). Stops and starts the array through a logged-in browser on the Chrome DevTools port, and checks that the VM follows the array. It stops Docker and the containers on the host. Run it only with the owner's go-ahead.

  ```
  CDP=http://127.0.0.1:9333 HOST=root@<host> KEY=~/.ssh/<key> node test/live/cycle.js
  ```

Live tests before a release: install from the new `nix.plg`, Start and Stop from the page, then `check.sh`.

## Release

Releases have two halves: the package (cheap, built here) and the guest files (kernel, initrd, cloud-hypervisor, virtiofsd, socat, cmdline, `root.raw.gz`). The guest files change only when the guest flake changes.

1. Bump `version` in `nix.plg`, then build with `scripts/build-txz.sh <version>`.
2. Put the new package's sha256 in the `sha256` entity of `nix.plg`.
3. Run `bash test/run-tests.sh`, then the live tests on a host.
4. Commit, push `main`, and tag `v<version>`.
5. Create the GitHub release with the package, `nix.plg`, `SHA256SUMS` and the guest files. If the guest files did not change, copy them from the previous release (check their checksums against its `SHA256SUMS`).

For a new guest image, run `scripts/build-release.sh <version> [guest-dir]` on a Linux host with Nix and KVM. It fetches cloud-hypervisor by a pinned checksum and builds the rest from the guest flake. See [guest/README.md](../guest/README.md).

Hosts pick up the new release through the host pull within 10 minutes.

## Conventions

- Scripts are bash with `set -euo pipefail` or `set -uo pipefail`. Scripts that run from Unraid events must never block emhttpd: start long work in the background.
- Unraid has no `python3`. Keep host scripts to bash, `sed` and `grep`, which are on the host.
- Keep host paths in `nix.cfg` and read them from there; tests override them with `NIX_CFG`.
- Commits: the author is the public identity of this repo. Do not commit internal host names, IPs or tokens.
