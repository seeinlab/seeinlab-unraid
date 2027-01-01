#!/usr/bin/env bash
# Tests for scripts/repo-sync.sh (the repo settings). Offline: upstream repos are local file:// repos.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
script="$here/src/usr/local/emhttp/plugins/nix/scripts/repo-sync.sh"
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }
work=$(mktemp -d /tmp/nix-repo-sync-test.XXXX); trap 'rm -rf "$work"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# upstream: main with commit A, branch dev with commit B
up=$work/upstream; git init -q -b main "$up"
echo a > "$up/f"; git -C "$up" add f; git -C "$up" commit -qm A; A=$(git -C "$up" rev-parse HEAD)
git -C "$up" checkout -qb dev; echo b > "$up/f"; git -C "$up" commit -qam B; B=$(git -C "$up" rev-parse HEAD)
git -C "$up" checkout -q main

# config for the script: every path under $work
mkcfg() { # mkcfg <REPO_URL> <REPO_BRANCH> <REPO_AUTH_FILE>
  cat > "$work/nix.cfg" <<CFG
NIX_HOME=$work/home
STATE=$work/home/state
LOG=$work/home/log
REPO_URL="$1"
REPO_BRANCH="$2"
REPO_AUTH_FILE="$3"
CFG
}
mirror=$work/home/state/comin/nix.git
run() { NIX_MNT=1 NIX_CFG=$work/nix.cfg REPO_SYNC_LOG=$work/sync.log MIRROR=$mirror bash "$script" > "$work/out" 2>&1; echo $? > "$work/rc"; }
rc() { cat "$work/rc"; }
main_of() { git --git-dir="$mirror" rev-parse -q --verify main 2>/dev/null || echo none; }

# S1 empty REPO_URL: nothing happens, exit 0
mkcfg "" "" ""; run
[ "$(rc)" = 0 ] && ok "S1 empty REPO_URL: no-op, exit 0" || bad "S1 empty REPO_URL"

# S2 first sync from file:// on main
mkcfg "file://$up" main ""; run
[ "$(rc)" = 0 ] && [ "$(main_of)" = "$A" ] && ok "S2 first sync: mirror main = upstream main" || bad "S2 first sync"

# S3 a new commit upstream is picked up
echo c > "$up/f"; git -C "$up" commit -qam C; C=$(git -C "$up" rev-parse HEAD)
run; [ "$(rc)" = 0 ] && [ "$(main_of)" = "$C" ] && ok "S3 new upstream commit synced" || bad "S3 new commit"

# S4 another branch: REPO_BRANCH=dev is written to the mirror's main
mkcfg "file://$up" dev ""; run
[ "$(rc)" = 0 ] && [ "$(main_of)" = "$B" ] && ok "S4 REPO_BRANCH=dev: mirror main = dev" || bad "S4 branch dev"

# S5 missing branch: fails, mirror keeps its last good main
mkcfg "file://$up" nope ""; run
[ "$(rc)" != 0 ] && [ "$(main_of)" = "$B" ] && grep -q "mirror kept" "$work/out" && ok "S5 missing branch: fails, mirror kept" || bad "S5 missing branch"

# S6 unreachable repo: fails, mirror kept
mkcfg "file://$work/does-not-exist" main ""; run
[ "$(rc)" != 0 ] && [ "$(main_of)" = "$B" ] && ok "S6 unreachable repo: fails, mirror kept" || bad "S6 unreachable"

# S7 force push upstream (history rewritten): mirror follows
git -C "$up" checkout -q dev && git -C "$up" reset -q --hard "$A" && echo d > "$up/f" && git -C "$up" commit -qam D && D=$(git -C "$up" rev-parse HEAD) && git -C "$up" checkout -q main
mkcfg "file://$up" dev ""; run
[ "$(rc)" = 0 ] && [ "$(main_of)" = "$D" ] && ok "S7 rewritten history: mirror follows (forced)" || bad "S7 force push"

# S8 refused URL schemes and shell characters: no fetch at all
for u in "git@example.com:repo.git" "http://example.com/r.git" "file://$up; rm -rf /" "https://x.example/r.git\$(id)"; do
  mkcfg "$u" main ""; run
  [ "$(rc)" != 0 ] && grep -q "refused REPO_URL" "$work/out" && ok "S8 refused URL: $u" || bad "S8 refused URL: $u"
done

# S9 refused branch names
mkcfg "file://$up" "feat/../x" ""; run
[ "$(rc)" != 0 ] && grep -q "refused branch" "$work/out" && ok "S9 branch with .. refused" || bad "S9 branch"

# S10 auth file: missing, and too open (644), are refused; 600 is accepted for file://
mkcfg "file://$up" main "$work/no.key"; run
[ "$(rc)" != 0 ] && grep -q "missing" "$work/out" && ok "S10a auth file missing: refused" || bad "S10a missing auth"
echo "secret" > "$work/open.key"; chmod 644 "$work/open.key"
mkcfg "file://$up" main "$work/open.key"; run
[ "$(rc)" != 0 ] && grep -q "need 600" "$work/out" && ok "S10b auth file mode 644: refused" || bad "S10b mode"
chmod 600 "$work/open.key"
mkcfg "file://$up" main "$work/open.key"; run
[ "$(rc)" = 0 ] && ok "S10c auth file mode 600: accepted" || bad "S10c mode 600"

# S11 the log records each run
grep -q "repo-sync: main" "$work/sync.log" && grep -q "mirror kept" "$work/sync.log" && ok "S11 log has success and failure lines" || bad "S11 log"

# S12 the mirror is the whole repo: both folders are in its main, at the top level
sub=$work/shared; git init -q -b main "$sub"; mkdir -p "$sub/unraid" "$sub/otherhost"
echo u1 > "$sub/unraid/flake.nix"; echo h1 > "$sub/otherhost/flake.nix"; git -C "$sub" add -A; git -C "$sub" commit -qm s1
mkcfg "file://$sub" main ""; run
[ "$(rc)" = 0 ] && [ "$(git --git-dir="$mirror" show main:unraid/flake.nix 2>/dev/null)" = "u1" ] && [ "$(git --git-dir="$mirror" show main:otherhost/flake.nix 2>/dev/null)" = "h1" ] \
  && ok "S12 whole repo: mirror main has every folder" || bad "S12 whole repo"

# S13 a change in another folder now changes the mirror main (no folder filter)
before=$(main_of); echo h2 > "$sub/otherhost/flake.nix"; git -C "$sub" commit -qam s2; run
[ "$(rc)" = 0 ] && [ "$(main_of)" != "$before" ] && [ "$(git --git-dir="$mirror" show main:otherhost/flake.nix)" = "h2" ] && ok "S13 change in any folder: mirror updated" || bad "S13 whole repo update"

# S14 a change in the unraid folder updates the mirror
echo u2 > "$sub/unraid/flake.nix"; git -C "$sub" commit -qam s3; run
[ "$(rc)" = 0 ] && [ "$(git --git-dir="$mirror" show main:unraid/flake.nix)" = "u2" ] && ok "S14 change in unraid folder: mirror updated" || bad "S14 folder update"

# S15 a branch that does not exist: fails, mirror kept
mkcfg "file://$sub" nobranch ""; before=$(main_of); run
[ "$(rc)" != 0 ] && [ "$(main_of)" = "$before" ] && ok "S15 missing branch: fails, mirror kept" || bad "S15 missing branch"

# S16 an old config with REPO_SUBDIR still set is ignored: the mirror is still the whole repo
mkcfg "file://$sub" main ""; printf 'REPO_SUBDIR="unraid"\n' >> "$work/nix.cfg"; run
[ "$(rc)" = 0 ] && [ -n "$(git --git-dir="$mirror" ls-tree --name-only main otherhost 2>/dev/null)" ] && ok "S16 REPO_SUBDIR in an old config is ignored" || bad "S16 REPO_SUBDIR ignored"

# S17 nothing new upstream: the fast path reports unchanged and keeps the mirror
mkcfg "file://$sub" main ""; run; before=$(main_of)
run; [ "$(rc)" = 0 ] && grep -q "repo-sync: unchanged" "$work/sync.log" && [ "$(main_of)" = "$before" ] && ok "S17 nothing new: fast path, mirror unchanged" || bad "S17 fast path"

# S18 a new commit is picked up after the fast path was taken
echo u3 > "$sub/unraid/flake.nix"; git -C "$sub" commit -qam s4; run
[ "$(rc)" = 0 ] && [ "$(git --git-dir="$mirror" show main:unraid/flake.nix)" = "u3" ] && ok "S18 new commit: fast path lets it through" || bad "S18 new commit after fast path"

# S19 remote unreachable on the fast path: fails, mirror kept
mkcfg "file://$work/gone" main ""; before=$(main_of); run
[ "$(rc)" != 0 ] && [ "$(main_of)" = "$before" ] && ok "S19 unreachable remote: fails, mirror kept" || bad "S19 unreachable"

# S20 the array is down (no NIX_MNT): the sync is skipped, nothing is created under /mnt/user
skip=$work/skip.log; rm -f "$skip"
env -u NIX_MNT NIX_CFG=$work/nix.cfg NIX_SKIP_LOG=$skip MIRROR=$work/never/nix.git REPO_SYNC_LOG=$work/sync2.log bash "$script" > "$work/out20" 2>&1; rc20=$?
[ "$rc20" = 0 ] && grep -q "sync skipped" "$skip" && [ ! -e "$work/never" ] && ok "S20 array down: sync skipped, nothing created" || bad "S20 array down guard"

# S21 a branch with "/" in its name syncs, and its fast-path stamp is written
git -C "$up" branch -q feat/x main
mkcfg "file://$up" feat/x ""; run
[ "$(rc)" = 0 ] && ls "$work/home/state/comin/" -a | grep -q "last-sync-feat_x" && ok "S21 branch with slash: synced, stamp written" || bad "S21 branch with slash"

# S22 the mirror moved by another branch: the next sync of main brings it back (no stale fast path)
mkcfg "file://$up" main ""; run; m_main=$(main_of)
git -C "$up" checkout -q feat/x && echo fx > "$up/g" && git -C "$up" add g && git -C "$up" commit -qm fx && git -C "$up" checkout -q main
mkcfg "file://$up" feat/x ""; run
mkcfg "file://$up" main ""; run
[ "$(rc)" = 0 ] && [ "$(main_of)" = "$(git -C "$up" rev-parse main)" ] && [ "$(main_of)" != "$(git -C "$up" rev-parse feat/x)" ] && ok "S22 mirror moved by another branch: main is restored" || bad "S22 stale fast path"

echo "---"; echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
