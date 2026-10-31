#!/usr/bin/env bats
# @verifies REQ-383
# AB663 -- the shared settings ship no plugin and declare no marketplace, and
# validate-config.sh refuses any plugin enablement or marketplace declaration
# in them, pinned or not.
#
# REQ-383 (Zero Trust R7, supply-chain integrity) asks that every external
# dependency is pinned, never followed at an upstream's current state. A Claude
# Code plugin is code and content that runs in every session, fetched from a
# marketplace, and no shape of the settings is known to pin one at runtime
# (Claude Code clones a marketplace with `git clone --branch <ref>`, which does
# not take a commit sha, and ignores a declared source for its reserved
# marketplace names). So scripts/validate-config.sh's "Shared settings enable
# no plugin and declare no marketplace (AB#663)" section fails on ANY
# enabledPlugins entry set to true and ANY extraKnownMarketplaces entry in
# home/settings.base.json, settings.json and settings.example.json -- a
# sha-pinned opt-in included -- until a follow-up item proves runtime pinning.
#
# Tests named `REQ-383: ...` demonstrate the refusal of a floating plugin or
# marketplace channel. The others, named without the prefix so that
# record-verification.sh does not count them as REQ-383 evidence, are the seam
# controls and the fail-closed hardening that keeps the refusal honest.
#
# COST. The whole linter takes tens of seconds, so every test but one runs the
# section CUT OUT of validate-config.sh (header to its own verdict line) against
# a copy of the three shared settings files under BATS_TEST_TMPDIR -- the AB#800
# forge-walk seam (tests/harness/validate-config-forge-walk.bats). Each failure
# test applies every shape to EACH file in turn and asserts, per shape, the
# exact FAIL line(s) naming the file and the entry, that there is one FAIL per
# defect, and that the file's ok line is absent. One test runs the whole linter.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
P663_GATE='Shared settings enable no plugin and declare no marketplace (AB#663)'
P663_HEADER="echo \"== ${P663_GATE} ==\""
P663_END='[ "$p663_fail" -eq 0 ] || fail=1'
P663_FILES=(home/settings.base.json settings.json settings.example.json)
SHA=0123456789abcdef0123456789abcdef01234567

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
    && grep -q '^plugin_settings_violations() {$' "$seam" \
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

# reset -- every fixture settings file back to as shipped.
reset() {
  local f
  for f in "${P663_FILES[@]}"; do cp "$ORIG/$f" "$FX/$f"; done
}

# mutate FILE JQ-FILTER -- reset, then apply JQ-FILTER to the shipped FILE.
mutate() {
  reset
  jq "$2" "$ORIG/$1" >"$FX/$1" || { echo "fixture filter failed: $2" >&2; return 1; }
}

# run_seam [PATH-PREFIX] -- run the cut-out section from the fixture root.
run_seam() {
  cd "$FX" || return 1
  if [ -n "${1:-}" ]; then
    PATH="$1:$PATH" run bash "$SEAM"
  else
    run bash "$SEAM"
  fi
  cd "$BATS_TEST_DIRNAME" || return 1
}

ok_line() { printf 'ok:   %s enables no plugin and declares no marketplace (no enabledPlugins value is true; extraKnownMarketplaces is absent or empty)' "$1"; }

# fails_with SHAPE FILE LINE... -- the section fails, FILE's ok line is absent,
# the FAIL lines for FILE are EXACTLY the given LINEs (one per defect, in
# order), and every other shared settings file still prints its ok line.
fails_with() {
  local shape="$1" file="$2" want got other
  shift 2
  run_seam
  want="$(printf '%s\n' "$@")"
  got="$(grep -F "FAIL: $file" <<<"$output" || true)"
  if [ "$(tail -n 1 <<<"$output")" != "verdict: fail=1" ] || grep -qF "ok:   $file " <<<"$output" \
    || [ "$got" != "$want" ]; then
    printf 'shape %q in %s: want the section to fail with exactly\n%s\ngot (status %s):\n%s\n' \
      "$shape" "$file" "$want" "$status" "$output" >&2
    return 1
  fi
  for other in "${P663_FILES[@]}"; do
    [ "$other" = "$file" ] && continue
    grep -qxF "$(ok_line "$other")" <<<"$output" \
      || { printf 'shape %q in %s: want the ok line for %s, got:\n%s\n' "$shape" "$file" "$other" "$output" >&2; return 1; }
  done
}

# passes SHAPE -- the section passes, prints no FAIL, and prints an ok line for
# every shared settings file.
passes() {
  local shape="$1" f
  run_seam
  if [ "$(tail -n 1 <<<"$output")" != "verdict: fail=0" ] || grep -q '^FAIL' <<<"$output"; then
    printf 'shape %q: want the section to pass, got (status %s):\n%s\n' "$shape" "$status" "$output" >&2
    return 1
  fi
  for f in "${P663_FILES[@]}"; do
    grep -qxF "$(ok_line "$f")" <<<"$output" \
      || { printf 'shape %q: want the ok line for %s, got:\n%s\n' "$shape" "$f" "$output" >&2; return 1; }
  done
}

plugin_fail() { printf 'FAIL: %s: enabledPlugins entry %s is true: the shared settings enable no plugin' "$1" "$2"; }
mkt_fail() { printf 'FAIL: %s: extraKnownMarketplaces declares marketplace %s: the shared settings declare no marketplace' "$1" "$2"; }

# --- controls (supporting, not REQ-383 evidence) ----------------------------

@test "AB663 seam control: the shipped shared settings pass, with no plugin key at all" {
  passes 'as shipped'
  local f
  for f in "${P663_FILES[@]}"; do
    jq -e 'has("enabledPlugins") or has("extraKnownMarketplaces") | not' "$REPO_ROOT/$f" >/dev/null \
      || { echo "$f ships an enabledPlugins or extraKnownMarketplaces key" >&2; return 1; }
  done
}

@test "AB663 seam control: a disabled plugin entry and empty containers pass" {
  local f filter
  local -a filters=(
    '.enabledPlugins = {"frontend-design@claude-plugins-official": false, "p@m": false}'
    '.enabledPlugins = {} | .extraKnownMarketplaces = {}'
  )
  for f in "${P663_FILES[@]}"; do
    for filter in "${filters[@]}"; do
      mutate "$f" "$filter"
      passes "$filter in $f"
    done
  done
}

# --- the refusal (REQ-383 evidence) -----------------------------------------

# @falsifies section:Shared settings enable no plugin and declare no marketplace (AB#663)
@test "REQ-383: AB663 a plugin enabled from the built-in, a reserved or any other marketplace fails and names it" {
  local f k
  local -a keys=(
    frontend-design@claude-plugins-official evil-pkg@npm evil-pkg@NPM x@anthropic-plugin-directory
    x@synced y@claudeai-acme o/r@github p@m noat a@b@m
  )
  for f in "${P663_FILES[@]}"; do
    for k in "${keys[@]}"; do
      mutate "$f" ".enabledPlugins = {\"$k\": true}"
      fails_with "plugin $k" "$f" "$(plugin_fail "$f" "\"$k\"")"
    done
    # One FAIL per enabled plugin; a disabled one beside them stays silent.
    mutate "$f" '.enabledPlugins = {"a@m": true, "off@m": false, "b@n": true}'
    fails_with 'two enabled, one disabled' "$f" "$(plugin_fail "$f" '"a@m"')" "$(plugin_fail "$f" '"b@n"')"
  done
}

# @falsifies section:Shared settings enable no plugin and declare no marketplace (AB#663)
@test "REQ-383: AB663 a plugin from a marketplace pinned to a 40-hex sha with autoUpdate false fails and names it" {
  local f m
  for f in "${P663_FILES[@]}"; do
    # Ordinary, reserved and stand-in names alike: a declared sha pin is not a
    # runtime pin, so the opt-in is refused until a follow-up proves one.
    for m in m claude-plugins-official npm; do
      mutate "$f" ".enabledPlugins = {\"p@$m\": true}
        | .extraKnownMarketplaces = {\"$m\": {\"source\": {\"source\": \"github\", \"repo\": \"o/r\", \"ref\": \"$SHA\"}, \"autoUpdate\": false}}"
      fails_with "sha-pinned opt-in from $m" "$f" "$(plugin_fail "$f" "\"p@$m\"")" "$(mkt_fail "$f" "\"$m\"")"
    done
  done
}

# @falsifies section:Shared settings enable no plugin and declare no marketplace (AB#663)
@test "REQ-383: AB663 a declared marketplace fails and names it even when no plugin uses it" {
  local f src
  local -a srcs=(
    '{"source": {"source": "github", "repo": "o/r"}}'
    '{"source": {"source": "github", "repo": "o/r", "ref": "main"}, "autoUpdate": true}'
    "{\"source\": {\"source\": \"git\", \"url\": \"https://example.invalid/m.git\", \"ref\": \"$SHA\"}, \"autoUpdate\": false}"
    '{"source": {"source": "directory", "path": "/x"}}'
    '{"source": {"source": "url", "url": "https://example.invalid/m.json"}}'
    '{"source": {"source": "npm", "package": "m"}}'
    '"https://example.invalid/m.git"'
    '{}'
    'null'
  )
  for f in "${P663_FILES[@]}"; do
    for src in "${srcs[@]}"; do
      mutate "$f" ".extraKnownMarketplaces = {\"m\": $src}"
      fails_with "marketplace $src" "$f" "$(mkt_fail "$f" '"m"')"
    done
    # One FAIL per declared marketplace, a disabled plugin from one included.
    mutate "$f" ".enabledPlugins = {\"p@m\": false} | .extraKnownMarketplaces = {\"m\": {}, \"n\": {}}"
    fails_with 'two declared' "$f" "$(mkt_fail "$f" '"m"')" "$(mkt_fail "$f" '"n"')"
  done
}

# --- fail-closed hardening (supporting, not REQ-383 evidence) ---------------

# @falsifies section:Shared settings enable no plugin and declare no marketplace (AB#663)
@test "AB663 an enabledPlugins value that is not a boolean fails and names the entry" {
  local f v
  for f in "${P663_FILES[@]}"; do
    for v in '"yes"' '1' 'null' '{}' '[]' '"true"'; do
      mutate "$f" ".enabledPlugins = {\"p@m\": $v}"
      fails_with "value $v" "$f" "FAIL: $f: enabledPlugins entry \"p@m\" is $(jq -rn "$v | tojson"), not a boolean"
    done
  done
}

# @falsifies section:Shared settings enable no plugin and declare no marketplace (AB#663)
@test "AB663 enabledPlugins or extraKnownMarketplaces of the wrong JSON type fails" {
  local f v t
  for f in "${P663_FILES[@]}"; do
    for v in '[]' '"p@m"' 'null' 'true' '0'; do
      t="$(jq -rn "$v | type")"
      mutate "$f" ".enabledPlugins = $v"
      fails_with "enabledPlugins $v" "$f" "FAIL: $f: enabledPlugins is $t, not an object"
      mutate "$f" ".extraKnownMarketplaces = $v"
      fails_with "extraKnownMarketplaces $v" "$f" "FAIL: $f: extraKnownMarketplaces is $t, not an object"
    done
  done
}

# @falsifies section:Shared settings enable no plugin and declare no marketplace (AB#663)
@test "AB663 a shared settings file that is missing, empty or not one JSON object fails closed" {
  local f row body why
  # Each row: <file body>|<jq's own reason, quoted in the FAIL line>
  local -a rows=(
    '|not exactly one JSON document'
    '{} {}|not exactly one JSON document'
    '[]|top level is not an object'
    '"x"|top level is not an object'
    '{"enabledPlugins": {|'
    'not json|'
  )
  for f in "${P663_FILES[@]}"; do
    reset; rm "$FX/$f"
    fails_with 'missing' "$f" "FAIL: $f not found — cannot verify it enables no plugin and declares no marketplace"
    for row in "${rows[@]}"; do
      body="${row%%|*}" why="${row#*|}"
      reset; printf '%s' "$body" >"$FX/$f"
      run_seam
      grep -F "FAIL: $f cannot be checked for plugins — it is unreadable or not exactly one JSON object (" <<<"$output" \
        | grep -qF -- "$why" && [ "$(tail -n 1 <<<"$output")" = 'verdict: fail=1' ] \
        && ! grep -qF "ok:   $f " <<<"$output" \
        || { printf 'body %q in %s: want the fail-closed line carrying %q, got:\n%s\n' "$body" "$f" "$why" "$output" >&2; return 1; }
    done
  done
}

# @falsifies section:Shared settings enable no plugin and declare no marketplace (AB#663)
@test "AB663 a broken jq is reported as a tool failure and passes no file" {
  local stub="${BATS_TEST_TMPDIR}/stub" row body got
  mkdir -p "$stub"
  # Each row: <stub jq body>|<what the FAIL line quotes from it>. A jq that
  # dies, and one that exits 0 but judges nothing.
  local -a rows=(
    'echo "jq: simulated breakage" >&2; exit 3|(got: jq: simulated breakage)'
    'exit 0|(got: )'
  )
  for row in "${rows[@]}"; do
    body="${row%%|*}" got="${row#*|}"
    printf '#!/bin/sh\n%s\n' "$body" >"$stub/jq"
    chmod +x "$stub/jq"
    run_seam "$stub"
    [ "$(tail -n 1 <<<"$output")" = 'verdict: fail=1' ] \
      && [ "$(grep -c '^FAIL' <<<"$output")" -eq 1 ] \
      && grep -qF "FAIL: jq could not judge the built-in plugin-settings fixture $got" <<<"$output" \
      && grep -qF 'a tool failure (jq missing, broken or incompatible), not a defect in the shared settings' <<<"$output" \
      && ! grep -q '^ok:' <<<"$output" \
      || { printf 'stub %q: want one tool-failure FAIL and no per-file verdict, got:\n%s\n' "$body" "$output" >&2; return 1; }
  done
}

# @falsifies section:Shared settings enable no plugin and declare no marketplace (AB#663)
@test "AB663 a name carrying a control, C1, bidi or line-separator character is printed escaped" {
  local f row k want line
  # Each row: <key as a jq string literal>|<how the FAIL line must spell it>
  local -a rows=(
    '"p@m\nFAIL: forged"|"p@m\nFAIL: forged"'
    '"p@m\rFAIL"|"p@m\rFAIL"'
    '"p@m\u001b[2K"|"p@m\u001b[2K"'
    '"p@m\u009b2K"|"p@m\u009b2K"'
    '"p\u202e@m"|"p\u202e@m"'
    '"p@m\u2028FAIL"|"p@m\u2028FAIL"'
    '"p\u200b@m"|"p\u200b@m"'
    '"p@m\ud83d\ude00"|"p@m\ud83d\ude00"'
  )
  for f in "${P663_FILES[@]}"; do
    for row in "${rows[@]}"; do
      k="${row%%|*}" want="${row#*|}"
      mutate "$f" ".enabledPlugins = {($k): true} | .extraKnownMarketplaces = {($k): {}}"
      fails_with "key $k" "$f" "$(plugin_fail "$f" "$want")" "$(mkt_fail "$f" "$want")"
      # Every line the section printed is plain printable ASCII, so nothing
      # in a name can start a line or disguise one.
      while IFS= read -r line; do
        if LC_ALL=C grep -q '[^ -~]' <<<"$line"; then
          printf 'key %s in %s: a non-ASCII or control byte reached the output:\n%q\n' "$k" "$f" "$line" >&2
          return 1
        fi
      done <<<"$output"
    done
  done
}

# --- the whole linter (the only full run) ------------------------------------

@test "REQ-383: AB663 full run: validate-config passes and no shared settings file enables a plugin or declares a marketplace" {
  run bash "$REPO_ROOT/scripts/validate-config.sh"
  local sect f
  sect="$(P663_G="== ${P663_GATE} ==" awk '$0 == ENVIRON["P663_G"] { p = 1; next } p && /^== / { exit } p' <<<"$output")"
  echo "$sect"
  [ "$status" -eq 0 ]
  if grep -q '^FAIL' <<<"$output"; then grep '^FAIL' <<<"$output" >&2; return 1; fi
  for f in "${P663_FILES[@]}"; do
    grep -qxF "$(ok_line "$f")" <<<"$sect"
  done
}
