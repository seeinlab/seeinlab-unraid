# Operations

## Install, upgrade, remove

**Install:** Plugins → Install Plugin, paste `https://raw.githubusercontent.com/seeinlab/unraid-nix-plugin/main/nix.plg`.

- The first install downloads the guest root image (`root.raw.gz`, about 700 MB) and unpacks it to `/mnt/user/system/nix/boot/root.raw`. Later installs skip it when `root.raw` exists.
- Every download is checked against `SHA256SUMS`, and the package against the checksum pinned in `nix.plg`. A mismatch stops the install before anything is copied.

**Upgrade:** Install the new `nix.plg` again, or wait for the host pull (below). Your settings and `root.raw` are kept. Missing settings keys are added with their defaults.

**Remove:** Plugins → nix → Remove. This stops the VM, removes the cron job, and deletes the running copies in `/mnt/user/system/nix/bin` and `boot/` (the kernel and initrd). It keeps:

- `/boot/config/plugins/nix/` (settings, downloaded artifacts, the release package),
- `/mnt/user/system/nix/boot/root.raw` (the guest disk),
- `/mnt/user/system/nix/state/` (guest state),
- `/mnt/user/system/nix/log/` (logs).

Delete those folders yourself if you want a clean removal.

## Start and stop

- **Settings → Nix → Start Nix / Stop Nix.** The running state is read from `/var/run/nix/ch.pid`.
- **Autostart** (`AUTOSTART=yes`, the default): the VM starts when the array starts, and it is stopped when the array stops (`stopping_svcs`).
- **Stop** asks the guest to power off (power button through the Cloud Hypervisor API), waits up to `STOP_TIMEOUT` seconds, and then kills the VM's recorded pid. Check the UI log for `power button` and whether `forcing` appears: a clean stop has no forced kill.

The guest's own power-off is the normal way down. Do not use `kill` or `pkill` on the VM; use Stop Nix.

## Host pull (automatic updates)

A cron job on the flash runs every 10 minutes:

- `pull-release.sh` reads the newest GitHub release tag, and if it is newer than `installed.version`, downloads the `.plg` and package, checks the package against the checksum in that `.plg`, and installs it with the plugin CLI. Log: `/mnt/user/system/nix/log/pull.log`.
- `repo-sync.sh` fetches the config repo (see [configuration.md](configuration.md)). It skips the fetch when the remote branch has not moved. Log: `repo-sync.log`.

A pull never starts or stops the VM. A release that changes the guest files takes effect at the next VM start.

## Logs

All in `/mnt/user/system/nix/log/`. Each log is rotated once above `LOG_MAX_BYTES` (50 MB), keeping one `.1` copy.

| File | What it shows |
|---|---|
| `ui.log` | Start and stop from the page or the array events: pids, power button, listener stop |
| `ch.log` | Cloud Hypervisor (VM process) messages |
| `serial.log` | The guest console: boot, services, comin |
| `virtiofsd.log`, `virtiofs-mirror.log` | The two shares |
| `listener.log` | The vsock listener |
| `requests.log` | Every request the host dispatcher received (verb and name) |
| `repo-sync.log` | Config repo sync |
| `pull.log` | Host pull of releases |

## Checking the guest

- The settings page shows `/mnt/user/system/nix/state/comin/status.txt`, which the guest writes. Line 3 of that file is comin's state (`active` when it runs). The check below reads the same file.
- `test/live/check.sh` runs read-only checks against a host (see [development.md](development.md)).

## Troubleshooting

| Symptom | Check |
|---|---|
| Start does nothing or the page says stopped | `ui.log` for the start lines. The page reads `ch.pid`, so reload it after a few seconds |
| Start fails with `virtiofsd did not come up` | `virtiofsd.log`. If it says `Error creating pid file`, a virtiofsd from an earlier failed start is still running and holds the pid file. Stop the plugin's leftover helpers by path (`stop_own_procs` in `nix-procs.sh`), remove the stale pid files in `/var/run/nix`, then start again |
| The guest does not boot | `serial.log`. Check that `bzImage`, `initrd` and `cmdline` on the share match the release `SHA256SUMS` |
| The host pull logs `release lookup failed` | Hosts on 2026.12.46 or older run a pull script that needs `python3`. Install 2026.12.47 once with the plugin CLI |
| `repo sync failed` in `ui.log` | `repo-sync.log`: the URL, the branch, the token file (mode 600), or the host key for `ssh://` |
| Nothing changes after a repo push | The mirror syncs every 10 minutes and at each start. Press Start Nix to sync now |
| Settings save refused | The message on the page says which key and which limit |

## Known limits

- Live tests so far: install, fresh install with the root image download, upgrade, remove, settings, start and stop with the array, host pull, app lifecycle. A host with no `nix.cfg` on the flash is not tested yet.
- The `stop_own_procs` step prints `No such file` lines when a process ends between listing and checking. This is noise, not a failure.
