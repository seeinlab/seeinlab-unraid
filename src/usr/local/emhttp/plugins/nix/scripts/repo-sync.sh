#!/bin/bash
# Sync the guest's git mirror from the repo set in nix.cfg (REPO_URL, REPO_BRANCH, REPO_SUBDIR, REPO_AUTH_FILE).
# REPO_SUBDIR is the folder of this host's flake in a shared repo (for example unraid). The mirror gets that
# folder as its root, so the guest always sees its flake at the top and its config does not change.
# The guest always pulls branch main of the mirror, so the guest config stays the same when the repo changes.
# Runs before each VM start and from cron. A failed fetch leaves the mirror as it was.
#   ssh://   auth file = private key (mode 600 or 400); host keys go to known_hosts on the flash
#   https:// auth file = token (mode 600 or 400), user name oauth2
#   file://  local repo, for tests
set -uo pipefail
NIX_CFG=${NIX_CFG:-/boot/config/plugins/nix/nix.cfg}
. "$NIX_CFG"
# Cron runs this every 10 minutes, also while the array is down. Never create folders or logs under
# /mnt/user then: that writes onto the root filesystem under the share mount. Skip and log to /var/log.
# NIX_MNT is the test override (the test machine has no array).
if [ -z "${NIX_MNT:-}" ] && ! mountpoint -q /mnt/user; then
  echo "$(date -Is) repo-sync: /mnt/user is not mounted, sync skipped" >> "${NIX_SKIP_LOG:-/var/log/nix-repo-sync.log}"
  exit 0
fi
FLASH=$(dirname "$NIX_CFG")
MIRROR=${MIRROR:-$NIX_HOME/mirror/nix.git}
LOGF=${REPO_SYNC_LOG:-$LOG/repo-sync.log}
mkdir -p "$(dirname "$LOGF")"
log() { echo "$(date -Is) $*" | tee -a "$LOGF"; }
# One sync at a time: cron and Start must not race. A second run waits up to 60 s, then gives up.
exec 9>"$(dirname "$LOGF")/repo-sync.lock"
flock -w 60 9 || { log "repo-sync: another sync is running"; exit 1; }

if [ -z "${REPO_URL:-}" ]; then log "repo-sync: no REPO_URL, mirror unchanged"; exit 0; fi
case "$REPO_URL" in
  file://*|https://*|ssh://*) ;;
  *) log "repo-sync: refused REPO_URL (only file://, https:// and ssh:// are allowed)"; exit 1 ;;
esac
case "$REPO_URL" in *[[:space:]]*|*\;*|*\`*|*\$*) log "repo-sync: refused REPO_URL with shell characters"; exit 1 ;; esac
branch=${REPO_BRANCH:-main}
subdir=${REPO_SUBDIR:-}
subdir=${subdir%/}
if [ -n "$subdir" ] && { ! [[ "$subdir" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]] || [[ "$subdir" == *..* ]]; }; then
  log "repo-sync: refused REPO_SUBDIR '$subdir'"; exit 1
fi
if ! [[ "$branch" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$ ]] || [[ "$branch" == *..* ]]; then
  log "repo-sync: refused branch '$branch'"; exit 1
fi
auth=${REPO_AUTH_FILE:-}
if [ -n "$auth" ]; then
  [ -f "$auth" ] || { log "repo-sync: auth file $auth missing"; exit 1; }
  mode=$(stat -c %a "$auth")
  case "$mode" in 400|600) ;; *) log "repo-sync: auth file mode $mode, need 600"; exit 1 ;; esac
fi

mkdir -p "$(dirname "$MIRROR")"
[ -d "$MIRROR" ] || git init -q --bare "$MIRROR" || { log "repo-sync: cannot create mirror $MIRROR"; exit 1; }
tmp=$(mktemp -d /tmp/nix-repo-sync.XXXX)
trap 'rm -rf "$tmp"' EXIT
export GIT_TERMINAL_PROMPT=0
# Only the credentials named in the auth file are used: no global git config or credential helper.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
case "$REPO_URL" in
  ssh://*)
    opts="-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$FLASH/known_hosts"
    [ -n "$auth" ] && opts="$opts -i $auth -o IdentitiesOnly=yes"
    export GIT_SSH_COMMAND="ssh $opts"
    ;;
  https://*)
    if [ -n "$auth" ]; then
      printf '#!/bin/sh\ncase "$1" in Username*) echo oauth2 ;; *) cat "%s" ;; esac\n' "$auth" > "$tmp/askpass"
      chmod 700 "$tmp/askpass"
      export GIT_ASKPASS="$tmp/askpass"
    fi
    ;;
esac

before=$(git --git-dir="$MIRROR" rev-parse -q --verify main 2>/dev/null || echo none)
# Fast path: the remote branch has not moved since the last good sync, so there is nothing to fetch or split.
# A branch name may contain "/" (test/x): keep it out of the file name.
stamp="$(dirname "$MIRROR")/.last-sync-${branch//\//_}-${subdir:-root}"
remote_sha=$(timeout 60 git ls-remote "$REPO_URL" "refs/heads/$branch" 2>>"$LOGF" | cut -f1)
# The stamp holds the remote sha and the mirror main it produced: the mirror may have moved since (another branch).
if [ -n "$remote_sha" ] && [ "$before" != none ] && [ "$(cat "$stamp" 2>/dev/null)" = "$remote_sha $before" ]; then
  log "repo-sync: unchanged ($branch at ${remote_sha:0:7}), mirror main ${before:0:7}"
  exit 0
fi
src="$tmp/src.git"
git init -q "$src" || { log "repo-sync: cannot create work repo"; exit 1; }   # not bare: git subtree needs a work tree
if ! timeout 300 git -C "$src" fetch -q --no-tags --force "$REPO_URL" "+refs/heads/$branch:refs/heads/src" 2>>"$LOGF"; then
  log "repo-sync: fetch failed for $REPO_URL $branch, mirror kept at $before"; exit 1
fi
target=$(git -C "$src" rev-parse src)
if [ -n "$subdir" ]; then
  # Keep only this host's folder: its history becomes the mirror's main.
  if ! git -C "$src" cat-file -e "src:$subdir" 2>/dev/null; then
    log "repo-sync: folder '$subdir' not found on $branch, mirror kept at $before"; exit 1
  fi
  target=$(git -C "$src" subtree split -q --prefix="$subdir" src 2>>"$LOGF") \
    || { log "repo-sync: subtree split of '$subdir' failed, mirror kept at $before"; exit 1; }
fi
git -C "$src" update-ref refs/heads/out "$target"
if git --git-dir="$MIRROR" fetch -q --no-tags --force "$src" "+refs/heads/out:refs/heads/main" 2>>"$LOGF"; then
  after=$(git --git-dir="$MIRROR" rev-parse main)
  [ -n "$remote_sha" ] && echo "$remote_sha $after" > "$stamp"
  log "repo-sync: main $before -> $after ($REPO_URL $branch${subdir:+ folder $subdir})"
  exit 0
fi
log "repo-sync: could not update mirror main, kept at $before"
exit 1
