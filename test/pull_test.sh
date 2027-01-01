#!/usr/bin/env bash
# Tests for the host-side pull (scripts/pull-release.sh). Offline: NIX_PULL_SOURCE points at a local release,
# NIX_PLUGIN_CMD is a stub that records calls. Never touches /boot, the network or a real plugin.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
script="$here/src/usr/local/emhttp/plugins/nix/scripts/pull-release.sh"
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }
work=$(mktemp -d /tmp/nix-pull-test.XXXX); trap 'rm -rf "$work"' EXIT

make_release() {  # make_release <version> <dir>: a fake release with a consistent .plg and .txz
  local v=$1 d=$2; mkdir -p "$d"
  echo "fake package $v" > "$d/nix-$v-x86_64-1.txz"
  local sha; sha=$(sha256sum "$d/nix-$v-x86_64-1.txz" | cut -d' ' -f1)
  cat > "$d/nix.plg" <<PLG
<!DOCTYPE PLUGIN [
  <!ENTITY version "$v">
  <!ENTITY sha256 "$sha">
]>
PLG
  printf '{"tag_name":"v%s"}\n' "$v" > "$d/latest.json"
}
stub_plugin() {  # records the call; exit code from $STUB_RC
  cat > "$work/plugin-stub" <<'STUB'
#!/usr/bin/env bash
echo "$@" >> "$STUB_LOG"
exit "${STUB_RC:-0}"
STUB
  chmod +x "$work/plugin-stub"
}
run_pull() {  # run_pull <source dir> <state dir>
  NIX_MNT=1 NIX_PULL_LOG="$work/pull.log" NIX_PULL_SOURCE=$1 NIX_STATE=$2 NIX_PLUGIN_CMD="$work/plugin-stub" STUB_LOG="$work/calls.log" \
    bash "$script" >"$work/out.log" 2>&1
}
calls() { [ -f "$work/calls.log" ] && wc -l < "$work/calls.log" || echo 0; }

stub_plugin
rel="$work/rel-1"; make_release 2026.12.30 "$rel"
st="$work/state-1"; mkdir -p "$st"

# P1 a new release is installed once and its version recorded
rm -f "$work/calls.log"; run_pull "$rel" "$st"
[ "$(calls)" = 1 ] && grep -q "install .*nix.plg forced" "$work/calls.log" && [ "$(cat "$st/installed.version")" = 2026.12.30 ] \
  && ok "P1 new release installed with 'plugin install ... forced' and version recorded" || bad "P1 install and record"

# P2 the same release again does nothing
run_pull "$rel" "$st"
[ "$(calls)" = 1 ] && ok "P2 same version: no second install" || bad "P2 idempotent"

# P3 a tampered package is refused; the installed version does not change
rel3="$work/rel-3"; make_release 2027.01.01 "$rel3"; echo "tampered" > "$rel3/nix-2027.01.01-x86_64-1.txz"
run_pull "$rel3" "$st"
[ "$(calls)" = 1 ] && [ "$(cat "$st/installed.version")" = 2026.12.30 ] && grep -q "sha256 mismatch" "$work/out.log" \
  && ok "P3 bad sha256: refused, nothing installed, old version kept" || bad "P3 bad sha refused"

# P4 the .plg version must match the tag
rel4="$work/rel-4"; make_release 2027.02.02 "$rel4"; printf '{"tag_name":"v2027.03.03"}\n' > "$rel4/latest.json"
cp "$rel4/nix-2027.02.02-x86_64-1.txz" "$rel4/nix-2027.03.03-x86_64-1.txz"
run_pull "$rel4" "$st"
[ "$(calls)" = 1 ] && grep -qE "does not match tag|mismatch" "$work/out.log" \
  && ok "P4 plg version differs from tag: refused" || bad "P4 version must match tag"

# P5 a tag that is not a plain version is refused before any download
rel5="$work/rel-5"; mkdir -p "$rel5"; printf '{"tag_name":"vrm -rf x"}\n' > "$rel5/latest.json"
run_pull "$rel5" "$st"
grep -q "refusing odd tag" "$work/out.log" && [ "$(calls)" = 1 ] \
  && ok "P5 odd tag refused" || bad "P5 odd tag"

# P6 a failing plugin install keeps the old version recorded
stub_plugin; rel6="$work/rel-6"; make_release 2027.04.04 "$rel6"; st6="$work/state-6"; mkdir -p "$st6"; echo 2026.12.30 > "$st6/installed.version"
STUB_RC=1 run_pull "$rel6" "$st6"
[ "$(cat "$st6/installed.version")" = 2026.12.30 ] && grep -q "plugin install failed" "$work/out.log" \
  && ok "P6 install failure: old version kept, failure logged" || bad "P6 failure path"

echo "---"; echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
