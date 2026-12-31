# Configuration

Settings are in `/boot/config/plugins/nix/nix.cfg`. The **Settings → Nix** page edits the keys marked "page" below and checks each value before saving. The file is written once at install; an upgrade keeps your values and adds only keys that are missing.

## Keys

| Key | Default | Limits | Page | Meaning |
|---|---|---|---|---|
| `AUTOSTART` | `yes` | `yes` or `no` | yes | Start the VM when the array starts, stop it when the array stops |
| `RAM_MB` | `4096` | 2048 to 8192 | yes | Guest memory |
| `CPUS` | `2` | 1 to 16 | yes | Boot vCPUs |
| `BALLOON_MB` | `1024` | 0 to `RAM_MB − 2048` | yes | Memory the guest gives back to the host (the guest keeps at least 2048 MB) |
| `CPU_AFFINITY` | empty | `0@[0,1],1@[2,3]` or empty | yes | Pin vCPUs to host CPUs; empty means not pinned |
| `STOP_TIMEOUT` | `120` | 30 to 600 | yes | Seconds to wait for a clean power off before the forced kill |
| `REPO_URL` | empty | `file://`, `https://` or `ssh://`, plain URL characters | yes | Git repo with the guest config. Empty means the repo sync is off |
| `REPO_BRANCH` | `main` | a plain branch name | yes | Branch of `REPO_URL` to sync |
| `REPO_SUBDIR` | empty | one folder name, for example `unraid`; empty means the whole repo | yes | Folder of this host's flake inside the repo |
| `REPO_AUTH_FILE` | empty | a file under `/boot/config/plugins/nix/`, mode 600 or 400 | yes | Credential for the repo. Holds a token (`https://`, user `oauth2`) or a private key (`ssh://`). The secret stays in the file; the setting holds only the path |
| `NIX_HOME`, `BIN`, `BOOT`, `STATE`, `LOG`, `RUN` | `/mnt/user/system/nix`, … | fixed | no | Paths. Change them only in a test |
| `TAP`, `TAP_MAC`, `GUEST_NET`, `GUEST_GW` | `nixtap0`, `52:54:00:c7:00:01`, `10.77.0.0/24`, `10.77.0.1` | fixed | no | Guest network. Leave them as they are |
| `LOG_MAX_BYTES` | `52428800` (50 MB) | number | no | Logs above this size are rotated once (`.1`) |


## Pointing the guest at your own config

The guest reads its NixOS flake from the config mirror. To use your own:

1. Create a Git repo with a flake that defines `nixosConfigurations.unraid` (the hostname the guest uses). The example in [`guest/`](../guest/README.md) is a starting point.
2. If the repo holds several hosts, put this host's flake in a folder and set `REPO_SUBDIR` to that folder's name.
3. Set `REPO_URL` and `REPO_BRANCH` on the Settings page.
4. For a private repo, create a token file (mode 600) under `/boot/config/plugins/nix/`, for example `repo.token`, and set `REPO_AUTH_FILE` to its path. Never put the token in `nix.cfg` or the page.
5. Press **Start Nix** (or wait for the next 10-minute cron run). The guest pulls the new config with comin.

Use `https://` with a read-only token where possible. `ssh://` works, but the host must trust the server's host key; the host keeps known hosts on the flash.

## Changing settings

- Changes on the Settings page apply at the next start. A running VM keeps the values it started with; stop and start it to apply them.
- Upgrades do not overwrite the values in `nix.cfg`.
