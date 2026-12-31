# nix (Unraid plugin)

Manage Unraid with Nix. This plugin lets NixOS manage the Unraid host: a NixOS guest (Cloud Hypervisor microVM) declares and reconciles the host's Docker apps and networks from a Git repository, using comin for GitOps.

- `nix.plg`: installer (version, package checksum, install and remove steps).
- `src/`: files that go into the package (`usr/local/emhttp/plugins/nix/`): scripts, event hooks, status page, default settings.
- `scripts/build-txz.sh <version>`: builds `dist/nix-<version>-x86_64-1.txz` and its `.sha256`.
- `test/run-tests.sh`: local tests (install, upgrade keeps settings, bad checksum refused, stop waits then forces only the VM pid, autostart gate, remove keeps data). Runs on any Linux with bash; never touches `/boot`, `/mnt/user`, iptables or a real VM.

Not covered by local tests: real `installpkg`/`upgradepkg` on Unraid, real array start and stop events, the real VM. Those need a live test on an Unraid host; `test/live/` has a read-only check and a browser-driven stop/start cycle for that.

## License

Apache-2.0 (see `LICENSE`). Third-party components and their licenses are listed in `NOTICE`.
