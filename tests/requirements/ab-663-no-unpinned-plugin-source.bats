#!/usr/bin/env bats
# @verifies REQ-383
# AB663 -- the shared settings ship no plugin, and refuse any plugin or
# marketplace source that is not pinned to an immutable revision.
#
# REQ-383 (Zero Trust R7, supply-chain integrity) asks that every external
# dependency is pinned, never followed at HEAD. A Claude Code plugin is code and
# content that runs in every session, fetched from a marketplace; a marketplace
# with no pinned revision serves whatever its upstream holds at the next fetch.
# scripts/validate-config.sh's "Shared settings enable no unpinned plugin source
# (AB#663)" section holds home/settings.base.json and settings.example.json to
# that: a plugin may be enabled only from a marketplace declared in
# extraKnownMarketplaces with a github/git source, a `ref` of exactly 40
# lowercase hex characters, and `autoUpdate: false` -- and every declared
# marketplace must be pinned that way, used or not.
#
# COST. The whole linter takes tens of seconds, so every test but one runs the
# section CUT OUT of validate-config.sh (header to its own verdict line) against
# a copy of the two shared settings files under BATS_TEST_TMPDIR -- the AB#800
# forge-walk seam (tests/harness/validate-config-forge-walk.bats). Each failure
# arm is a table-driven test that applies every shape to BOTH files in turn and
# asserts, per shape, the arm's own FAIL line naming the file and the plugin or
# marketplace (not just a non-zero verdict), and that the file's ok line is
# absent. One test runs the whole linter on the repository as it stands.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
P663_HEADER='echo "== Shared settings enable no unpinned plugin source (AB#663) =="'
P663_END='[ "$p663_fail" -eq 0 ] || fail=1'
P663_FILES=(home/settings.base.json settings.example.json)
SHA=0123456789abcdef0123456789abcdef01234567
SHA_UPPER=0123456789ABCDEF0123456789ABCDEF01234567

setup_file() {
  local vc="${REPO_ROOT}/scripts/validate-config.sh" seam="${BATS_FILE_TMPDIR}/seam.sh"
  {
    printf '%s\n' 'set -uo pipefail' 'fail=0'
    P663_H="$P663_HEADER" P663_E="$P663_END" \
      awk '$0 == ENVIRON["P663_H"] { on = 1 } on { print } on && $0 == ENVIRON["P663_E"] { on = 0 }' "$vc"
    # shellcheck disable=SC2016  # expanded by the seam, not here
    printf '%s\n' 'echo "verdict: fail=$fail"'
  } >"$seam"
  grep -qxF "$P663_HEADER" "$seam" && grep -qxF "$P663_END" "$seam" \
    && grep -q '^plugin_source_violations() {$' "$seam" \
    || { echo "could not cut the AB#663 section out of $vc" >&2; return 1; }
}

setup() {
  SEAM="${BATS_FILE_TMPDIR}/seam.sh"
  FX="${BATS_TEST_TMPDIR}/fx"
  ORIG="${BATS_TEST_TMPDIR}/orig"
  mkdir -p "$FX/home" "$ORIG/home"
  local f
  for f in "${P663_FILES[@]}"; do
    cp "${REPO_ROOT}/$f" "$ORIG/$f"
  done
  reset
}

# reset -- both fixture settings files back to as shipped.
reset() {
  local f
  for f in "${P663_FILES[@]}"; do cp "$ORIG/$f" "$FX/$f"; done
}

# mutate FILE JQ-FILTER -- reset, then apply JQ-FILTER to the shipped FILE.
mutate() {
  reset
  jq "$2" "$ORIG/$1" >"$FX/$1" || { echo "fixture filter failed: $2" >&2; return 1; }
}

# run_seam -- run the cut-out section from the fixture root.
run_seam() {
  cd "$FX" || return 1
  run bash "$SEAM"
  cd "$BATS_TEST_DIRNAME" || return 1
}

# fails_naming SHAPE FILE WANT... -- the section fails, the file's ok line is
# absent, and for each WANT a FAIL line for FILE contains it.
fails_naming() {
  local shape="$1" file="$2" want
  shift 2
  run_seam
  if [ "$(tail -n 1 <<<"$output")" != "verdict: fail=1" ] || grep -qF "ok:   $file " <<<"$output"; then
    printf 'shape %q in %s: want the section to fail without its ok line, got (status %s):\n%s\n' \
      "$shape" "$file" "$status" "$output" >&2
    return 1
  fi
  for want in "$@"; do
    if ! grep -F "FAIL: $file" <<<"$output" | grep -qF -- "$want"; then
      printf 'shape %q in %s: want a FAIL line containing\n  %s\ngot:\n%s\n' "$shape" "$file" "$want" "$output" >&2
      return 1
    fi
  done
}

# passes SHAPE WANT-OK... -- the section passes, prints no FAIL, and prints
# each WANT-OK as an ok line.
passes() {
  local shape="$1" want
  shift
  run_seam
  if [ "$(tail -n 1 <<<"$output")" != "verdict: fail=0" ] || grep -q '^FAIL' <<<"$output"; then
    printf 'shape %q: want the section to pass, got (status %s):\n%s\n' "$shape" "$status" "$output" >&2
    return 1
  fi
  for want in "$@"; do
    grep -qxF -- "$want" <<<"$output" \
      || { printf 'shape %q: want the ok line\n  %s\ngot:\n%s\n' "$shape" "$want" "$output" >&2; return 1; }
  done
}

ok_line() { printf 'ok:   %s enables %s plugin(s); every enabled plugin and declared marketplace is pinned to a 40-hex commit sha with autoUpdate false' "$1" "$2"; }

# pinned_mkt [SOURCE-OBJECT] -- a marketplace entry pinned the way the gate
# requires, as a jq literal.
pinned_mkt() {
  local src="${1:-}"
  [ -n "$src" ] || src="{\"source\":\"github\",\"repo\":\"o/r\",\"ref\":\"$SHA\"}"
  printf '{"source": %s, "autoUpdate": false}' "$src"
}

# --- controls ---------------------------------------------------------------

@test "REQ-383: AB663 seam control: the shipped shared settings pass and enable no plugin" {
  passes 'as shipped' "$(ok_line home/settings.base.json 0)" "$(ok_line settings.example.json 0)"
  # The shipped files themselves carry no enabledPlugins key at all.
  local f
  for f in "${P663_FILES[@]}"; do
    jq -e 'has("enabledPlugins") | not' "$REPO_ROOT/$f" >/dev/null
  done
}

@test "REQ-383: AB663 a plugin from a marketplace pinned to a 40-hex sha with autoUpdate false passes" {
  local f
  for f in "${P663_FILES[@]}"; do
    mutate "$f" ".enabledPlugins = {\"a@gh\": true, \"b@g\": true, \"off@claude-plugins-official\": false}
      | .extraKnownMarketplaces = {\"gh\": $(pinned_mkt), \"g\": $(pinned_mkt "{\"source\":\"git\",\"url\":\"https://example.invalid/m.git\",\"ref\":\"$SHA\"}")}"
    if [ "$f" = home/settings.base.json ]; then
      passes "pinned opt-in in $f" "$(ok_line "$f" 2)" "$(ok_line settings.example.json 0)"
    else
      passes "pinned opt-in in $f" "$(ok_line home/settings.base.json 0)" "$(ok_line "$f" 2)"
    fi
  done
}

# --- plugins ----------------------------------------------------------------

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 a plugin from an undeclared or built-in marketplace fails and names the plugin" {
  local f
  for f in "${P663_FILES[@]}"; do
    mutate "$f" '.enabledPlugins = {"frontend-design@claude-plugins-official": true}'
    fails_naming 'built-in, no marketplaces' "$f" \
      'enabled plugin "frontend-design@claude-plugins-official" comes from marketplace "claude-plugins-official", which extraKnownMarketplaces does not declare'
    mutate "$f" ".enabledPlugins = {\"p@elsewhere\": true} | .extraKnownMarketplaces = {\"m\": $(pinned_mkt)}"
    fails_naming 'undeclared beside a pinned one' "$f" \
      'enabled plugin "p@elsewhere" comes from marketplace "elsewhere", which extraKnownMarketplaces does not declare'
  done
}

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 a plugin whose marketplace has no ref, or a branch, tag or short sha ref, fails and names both" {
  local f ref
  local -a refs=('"main"' '"v1.2.3"' '"0123456"' "\"$SHA_UPPER\"" "\"${SHA}0\"" "\"${SHA%?}\"" "\"$SHA\\n\"" '123' 'null')
  for f in "${P663_FILES[@]}"; do
    mutate "$f" '.enabledPlugins = {"p@m": true} | .extraKnownMarketplaces = {"m": {"source": {"source": "github", "repo": "o/r"}, "autoUpdate": false}}'
    fails_naming 'no ref' "$f" 'enabled plugin "p@m" comes from marketplace "m", which is not pinned' \
      'marketplace "m" source has no ref'
    for ref in "${refs[@]}"; do
      mutate "$f" ".enabledPlugins = {\"p@m\": true} | .extraKnownMarketplaces = {\"m\": {\"source\": {\"source\": \"github\", \"repo\": \"o/r\", \"ref\": $ref}, \"autoUpdate\": false}}"
      fails_naming "ref $ref" "$f" 'enabled plugin "p@m" comes from marketplace "m", which is not pinned' \
        'marketplace "m" ref ' 'is not a full 40-character lowercase commit sha'
    done
  done
}

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 an enabledPlugins value that is not a boolean fails and names the entry" {
  local f v
  for f in "${P663_FILES[@]}"; do
    for v in '"yes"' '1' 'null' '{}' '[]' '"true"'; do
      mutate "$f" ".enabledPlugins = {\"p@m\": $v} | .extraKnownMarketplaces = {\"m\": $(pinned_mkt)}"
      fails_naming "value $v" "$f" 'enabledPlugins entry "p@m" is ' 'not a boolean'
    done
  done
}

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 an enabled plugin key that is not name at marketplace fails and names the key" {
  local f k
  for f in "${P663_FILES[@]}"; do
    for k in 'noat' 'a@b@m' '@m' 'p@' 'p @m' 'p@m\nFAIL'; do
      mutate "$f" ".enabledPlugins = {\"$k\": true} | .extraKnownMarketplaces = {\"m\": $(pinned_mkt)}"
      fails_naming "key $k" "$f" "enabled plugin \"$k\" is not of the form <name>@<marketplace>"
    done
    # The control character arrives escaped, so it cannot start a line of its own.
    if grep -qx 'FAIL' <<<"$output"; then echo "an unescaped newline in a key reached the output" >&2; return 1; fi
  done
}

# --- marketplaces -----------------------------------------------------------

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 a declared marketplace with no 40-hex ref fails and names it even when no plugin uses it" {
  local f ref
  for f in "${P663_FILES[@]}"; do
    mutate "$f" '.extraKnownMarketplaces = {"m": {"source": {"source": "github", "repo": "o/r"}, "autoUpdate": false}}'
    fails_naming 'unused, no ref' "$f" 'marketplace "m" source has no ref'
    for ref in '"main"' '"v2.0"' '"0123abc"'; do
      mutate "$f" ".extraKnownMarketplaces = {\"m\": {\"source\": {\"source\": \"git\", \"url\": \"https://example.invalid/m.git\", \"ref\": $ref}, \"autoUpdate\": false}}"
      fails_naming "unused, ref $ref" "$f" "marketplace \"m\" ref $ref is not a full 40-character lowercase commit sha"
    done
  done
}

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 a marketplace whose autoUpdate is absent or not literally false fails and names it" {
  local f v
  for f in "${P663_FILES[@]}"; do
    mutate "$f" ".extraKnownMarketplaces = {\"m\": {\"source\": {\"source\": \"github\", \"repo\": \"o/r\", \"ref\": \"$SHA\"}}}"
    fails_naming 'autoUpdate absent' "$f" 'marketplace "m" does not set autoUpdate to false'
    for v in 'true' '"false"' '0' 'null'; do
      mutate "$f" ".extraKnownMarketplaces = {\"m\": {\"source\": {\"source\": \"github\", \"repo\": \"o/r\", \"ref\": \"$SHA\"}, \"autoUpdate\": $v}}"
      fails_naming "autoUpdate $v" "$f" "marketplace \"m\" autoUpdate is $v, not false"
    done
  done
}

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 a marketplace source that cannot carry a pinned git revision fails and names it" {
  local f row
  # Each row: <source jq literal>|<expected message fragment>
  local -a rows=(
    "{\"source\":\"directory\",\"path\":\"/x\",\"ref\":\"$SHA\"}|source type \"directory\" cannot carry a pinned git revision"
    "{\"source\":\"file\",\"path\":\"/x/m.json\",\"ref\":\"$SHA\"}|source type \"file\" cannot carry a pinned git revision"
    "{\"source\":\"url\",\"url\":\"https://x/m.json\",\"ref\":\"$SHA\"}|source type \"url\" cannot carry a pinned git revision"
    "{\"source\":\"npm\",\"package\":\"m\",\"ref\":\"$SHA\"}|source type \"npm\" cannot carry a pinned git revision"
    "{\"source\":\"s3\",\"ref\":\"$SHA\"}|source type \"s3\" cannot carry a pinned git revision"
    "{\"repo\":\"o/r\",\"ref\":\"$SHA\"}|source type null cannot carry a pinned git revision"
    "{\"source\":\"github\",\"ref\":\"$SHA\"}|github source has no repo"
    "{\"source\":\"github\",\"repo\":\"\",\"ref\":\"$SHA\"}|github source has no repo"
    "{\"source\":\"git\",\"repo\":\"o/r\",\"ref\":\"$SHA\"}|git source has no url"
    "\"github:o/r\"|has no source object"
  )
  for f in "${P663_FILES[@]}"; do
    for row in "${rows[@]}"; do
      mutate "$f" ".extraKnownMarketplaces = {\"m\": {\"source\": ${row%%|*}, \"autoUpdate\": false}}"
      fails_naming "source ${row%%|*}" "$f" "marketplace \"m\" ${row#*|}"
    done
    mutate "$f" '.extraKnownMarketplaces = {"m": {"autoUpdate": false}}'
    fails_naming 'no source key' "$f" 'marketplace "m" has no source object'
    mutate "$f" '.extraKnownMarketplaces = {"m": "https://example.invalid/m.git"}'
    fails_naming 'entry not an object' "$f" 'marketplace "m" is string, not an object'
  done
}

# --- containers and files ---------------------------------------------------

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 enabledPlugins or extraKnownMarketplaces of the wrong JSON type fails" {
  local f v
  for f in "${P663_FILES[@]}"; do
    for v in '[]' '"p@m"' 'null' 'true'; do
      mutate "$f" ".enabledPlugins = $v"
      fails_naming "enabledPlugins $v" "$f" 'enabledPlugins is ' ', not an object'
      mutate "$f" ".extraKnownMarketplaces = $v"
      fails_naming "extraKnownMarketplaces $v" "$f" 'extraKnownMarketplaces is ' ', not an object'
    done
    # A plugin cannot borrow a pin from a marketplace list that is not a map.
    mutate "$f" '.enabledPlugins = {"p@m": true} | .extraKnownMarketplaces = [{"m": {}}]'
    fails_naming 'plugin beside a non-object marketplace list' "$f" \
      'enabled plugin "p@m" comes from marketplace "m", which extraKnownMarketplaces does not declare'
  done
}

# @falsifies section:Shared settings enable no unpinned plugin source (AB#663)
@test "REQ-383: AB663 a shared settings file that is missing, empty or not one JSON object fails closed" {
  local f body
  for f in "${P663_FILES[@]}"; do
    reset; rm "$FX/$f"
    fails_naming 'missing' "$f" "FAIL: $f not found"
    for body in '' '{} {}' '[]' '"x"' '{"enabledPlugins": {' 'not json'; do
      reset; printf '%s' "$body" >"$FX/$f"
      fails_naming "body $body" "$f" "FAIL: $f cannot be checked for plugin sources"
    done
  done
}

# --- the whole linter (the only full run) ------------------------------------

@test "REQ-383: AB663 full run: validate-config passes on the repository and no shared settings file enables a plugin" {
  run bash "$REPO_ROOT/scripts/validate-config.sh"
  local sect
  sect="$(awk '$0 == "== Shared settings enable no unpinned plugin source (AB#663) ==" { p = 1; next } p && /^== / { exit } p' <<<"$output")"
  echo "$sect"
  [ "$status" -eq 0 ]
  if grep -q '^FAIL' <<<"$output"; then grep '^FAIL' <<<"$output" >&2; return 1; fi
  grep -qxF "$(ok_line home/settings.base.json 0)" <<<"$sect"
  grep -qxF "$(ok_line settings.example.json 0)" <<<"$sect"
  grep -qxF 'ok:   settings.json is byte-identical to home/settings.base.json' <<<"$output"
  # The root settings.json is held to the base by the mirror check; read it too.
  jq -e '[(.enabledPlugins // {}) | to_entries[] | select(.value == true)] | length == 0' "$REPO_ROOT/settings.json" >/dev/null
}
