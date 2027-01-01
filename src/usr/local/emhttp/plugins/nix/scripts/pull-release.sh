#!/bin/bash
# Host-side pull: install the newest nix release from GitHub, if it is not installed yet.
# Runs from cron every 10 minutes (see install.sh). Nothing here starts or stops the VM.
# Env (tests and overrides):
#   NIX_PULL_SOURCE  directory with latest.json, nix.plg and the .txz (test mode; no network)
#   NIX_PULL_API     release API base (default: GitHub, seeinlab/seeinlab-unraid)
#   NIX_PLUGIN_CMD   plugin command (default: Unraid's plugin CLI)
#   NIX_STATE        folder for the installed version and the log (default: flash)
set -uo pipefail
API=${NIX_PULL_API:-https://api.github.com/repos/seeinlab/seeinlab-unraid}
PLUGIN_CMD=${NIX_PLUGIN_CMD:-/usr/local/emhttp/plugins/dynamix.plugin.manager/scripts/plugin}
STATE=${NIX_STATE:-/boot/config/plugins/nix}
work=$(mktemp -d /tmp/nix-pull.XXXX)
trap 'rm -rf "$work"' EXIT
# Cron runs this every 10 minutes, also while the array is down: then skip and log to /var/log, and never
# create anything under /mnt/user. NIX_MNT is the test override (the test machine has no array).
if [ -z "${NIX_MNT:-}" ] && ! mountpoint -q /mnt/user; then
  echo "$(date -Is) pull: /mnt/user is not mounted, pull skipped" >> /var/log/nix-pull.log
  exit 0
fi
PULL_LOG=${NIX_PULL_LOG:-/mnt/user/system/nix/log/pull.log}
log() { echo "$(date -Is) $*" | tee -a "$PULL_LOG"; }
# Unraid has no python: read "tag_name" from the GitHub release JSON with sed (first match on stdin).
tag_of() { sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1; }

# 1. newest release tag
if [ -n "${NIX_PULL_SOURCE:-}" ]; then
  tag=$(tag_of < "$NIX_PULL_SOURCE/latest.json") && [ -n "$tag" ] || { log "no latest.json"; exit 1; }
else
  tag=$(curl -fsS --max-time 30 "$API/releases/latest" | tag_of) && [ -n "$tag" ] || { log "release lookup failed"; exit 1; }
fi
version=${tag#v}
case "$version" in *[!0-9.]*|"") log "refusing odd tag: $tag"; exit 1 ;; esac

# 2. already installed?
installed=$(cat "$STATE/installed.version" 2>/dev/null || true)
if [ "$installed" = "$version" ]; then log "nix $version already installed"; exit 0; fi

# 3. fetch .plg and package
base=${NIX_PULL_BASE:-https://github.com/seeinlab/seeinlab-unraid/releases/download/$tag}
if [ -n "${NIX_PULL_SOURCE:-}" ]; then
  cp "$NIX_PULL_SOURCE/nix.plg" "$work/nix.plg" && cp "$NIX_PULL_SOURCE/nix-$version-x86_64-1.txz" "$work/" || { log "source files missing"; exit 1; }
else
  curl -fsSL --max-time 120 -o "$work/nix.plg" "$base/nix.plg" || { log "plg download failed"; exit 1; }
  curl -fsSL --max-time 900 -o "$work/nix-$version-x86_64-1.txz" "$base/nix-$version-x86_64-1.txz" || { log "package download failed"; exit 1; }
fi

# 4. the package must match the sha256 pinned in the .plg it came with
want=$(sed -n 's/.*ENTITY sha256 *"\([0-9a-f]*\)".*/\1/p' "$work/nix.plg")
plgver=$(sed -n 's/.*ENTITY version *"\([^"]*\)".*/\1/p' "$work/nix.plg")
got=$(sha256sum "$work/nix-$version-x86_64-1.txz" | cut -d' ' -f1)
if [ -z "$want" ] || [ "$want" != "$got" ]; then log "sha256 mismatch for nix $version: want '$want' got '$got'; not installed"; exit 1; fi
if [ "$plgver" != "$version" ]; then log "plg version $plgver does not match tag $version; not installed"; exit 1; fi

# 5. install through the plugin CLI, then record the version
mkdir -p "$STATE"
if $PLUGIN_CMD install "$work/nix.plg" forced; then
  echo "$version" > "$STATE/installed.version"
  log "installed nix $version (was '${installed:-none}')"
else
  log "plugin install failed for nix $version"; exit 1
fi
