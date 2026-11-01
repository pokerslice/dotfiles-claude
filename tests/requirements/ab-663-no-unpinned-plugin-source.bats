#!/usr/bin/env bats
# @verifies REQ-383
# AB663 -- the shared settings carry only a reviewed allowlist of top-level
# keys, so they enable NO plugin and declare NO marketplace, pinned or not.
#
# SCOPE, despite the file name: this is a REFUSE-ALL gate, not a pinning gate.
# Nothing a plugin or marketplace could be declared with passes, a sha-pinned
# declaration included. The name is kept because the work item's verify
# command cites it verbatim; "no unpinned plugin source" holds because there
# is no plugin source at all.
#
# REQ-383 (Zero Trust R7, supply-chain integrity) asks that every external
# dependency is pinned, never followed at an upstream's current state. A Claude
# Code plugin is code and content that runs in every session, fetched from a
# marketplace, and no shape of the settings is known to pin one at runtime
# (Claude Code clones a marketplace with `git clone --branch <ref>`, which does
# not take a commit sha, and ignores a declared source for its reserved
# marketplace names); AB#863 tracks proving runtime pinning before any opt-in
# returns. scripts/validate-config.sh's "Shared settings carry only allowlisted
# top-level keys and no plugin or marketplace (AB#663)" section reads
# home/settings.base.json, settings.json and settings.example.json and fails on
# any top-level key outside its allowlist (enabledPlugins,
# extraKnownMarketplaces, its alias additionalMarketplaces and env included),
# on syncClaudeAiPlugins absent or not literally false, on
# permissions.additionalDirectories, and on a permissions value that is not an
# object.
#
# Tests named `REQ-383: ...` demonstrate the refusal of a floating plugin or
# marketplace channel (the alias, env and claude.ai-sync routes count) and the
# full run. The others, named without the prefix so that record-verification.sh
# does not count them as REQ-383 evidence, are the seam controls, the
# added-directory precaution (that channel is not shown to load a plugin), the
# generic allowlist refusal and the fail-closed hardening that keeps the
# refusal honest.
#
# COST. The whole linter takes tens of seconds, so every test but one runs the
# section CUT OUT of validate-config.sh (header to its own verdict line) against
# a copy of the three shared settings files under BATS_TEST_TMPDIR -- the AB#800
# forge-walk seam (tests/harness/validate-config-forge-walk.bats). Each failure
# test applies every shape to EACH file in turn and asserts, per shape, the
# exact FAIL line(s) naming the file and the key, that there is one FAIL per
# defect, and that the file's ok line is absent. One test runs the whole linter.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
P663_GATE='Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)'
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

ok_line() { printf 'ok:   %s carries only allowlisted top-level keys, so no plugin, marketplace or env key, sets syncClaudeAiPlugins and syncClaudeAiSkills to false and adds no directory' "$1"; }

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

# key_fail FILE SHOWN-KEY REASON -- the FAIL line for a key off the allowlist.
key_fail() { printf 'FAIL: %s: %s is a top-level key not on the shared-settings allowlist: %s' "$1" "$2" "$3"; }
GENERIC='adding a key is a reviewed change to validate-config.sh'
WHY_EP='the shared settings enable no plugin'
WHY_EKM='the shared settings declare no marketplace'
WHY_AM='Claude Code reads it as extraKnownMarketplaces, and the shared settings declare no marketplace'
WHY_ENV='a settings env block can load a plugin folder (CLAUDE_CODE_PLUGIN_DIRS) or change how plugins and marketplaces load'
SYNC_WHY='the shared settings set it to false, so no claude.ai-synced plugin loads'
ADD_DIR='permissions.additionalDirectories is present: a directory added through it can bring its own .claude settings, plugins and marketplaces included'
PERMS_WHY='not object: this section reads inside permissions to find an added directory, so a shape it cannot read fails'

# --- controls (supporting, not REQ-383 evidence) ----------------------------

@test "AB663 seam control: the shipped shared settings pass, with no plugin, marketplace or env key and claude.ai sync off" {
  passes 'as shipped'
  local f
  # Independent of the section's allowlist: no key that names a plugin, a
  # marketplace or the environment, in any case, and the sync literally off.
  for f in "${P663_FILES[@]}"; do
    jq -e '(keys - ["syncClaudeAiPlugins"] | map(select(test("plugin|marketplace|^env$"; "i"))) == [])
           and .syncClaudeAiPlugins == false
           and ((.permissions // {}) | has("additionalDirectories") | not)' "$REPO_ROOT/$f" >/dev/null \
      || { echo "$f ships a plugin, marketplace or env key, an added directory, or claude.ai sync not off" >&2; return 1; }
  done
}

@test "AB663 seam control: model and skipWorkflowUsageWarning pass in settings.example.json" {
  # model ships there; skipWorkflowUsageWarning is allowlisted for every file.
  mutate settings.example.json '.skipWorkflowUsageWarning = true | .model = "sonnet"'
  passes 'skipWorkflowUsageWarning and model in settings.example.json'
}

# --- the refusal (REQ-383 evidence) -----------------------------------------

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "REQ-383: AB663 an enabledPlugins key fails whatever it holds: a plugin from any marketplace, a version list, a disabled entry" {
  local f v
  local -a vals=(
    '{"frontend-design@claude-plugins-official": true}' '{"evil-pkg@npm": true}' '{"x@synced": true}'
    '{"p@m": ["^1.0.0"]}' '{"p@m": []}' '{"p@m": false}' '{}'
    '{"a@m": true, "off@m": false, "b@n": true}' '[]' 'null' '"p@m"'
  )
  for f in "${P663_FILES[@]}"; do
    for v in "${vals[@]}"; do
      mutate "$f" ".enabledPlugins = $v"
      fails_with "enabledPlugins $v" "$f" "$(key_fail "$f" '"enabledPlugins"' "$WHY_EP")"
    done
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "REQ-383: AB663 a plugin from a marketplace pinned to a 40-hex sha with autoUpdate false fails, key by key" {
  local f m
  for f in "${P663_FILES[@]}"; do
    # Ordinary, reserved and stand-in names alike: a declared sha pin is not a
    # runtime pin (AB#863), so the opt-in is refused, one FAIL per key.
    for m in m claude-plugins-official npm; do
      mutate "$f" ".enabledPlugins = {\"p@$m\": true}
        | .extraKnownMarketplaces = {\"$m\": {\"source\": {\"source\": \"github\", \"repo\": \"o/r\", \"ref\": \"$SHA\"}, \"autoUpdate\": false}}"
      fails_with "sha-pinned opt-in from $m" "$f" \
        "$(key_fail "$f" '"enabledPlugins"' "$WHY_EP")" "$(key_fail "$f" '"extraKnownMarketplaces"' "$WHY_EKM")"
    done
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "REQ-383: AB663 a marketplace under extraKnownMarketplaces or its alias additionalMarketplaces fails, used or not" {
  local f src key why
  local -a srcs=(
    '{"m": {"source": {"source": "github", "repo": "o/r"}}}'
    '{"m": {"source": {"source": "github", "repo": "o/r", "ref": "main"}, "autoUpdate": true}}'
    "{\"m\": {\"source\": {\"source\": \"git\", \"url\": \"https://example.invalid/m.git\", \"ref\": \"$SHA\"}, \"autoUpdate\": false}}"
    '{"m": {"source": {"source": "directory", "path": "/x"}}}'
    '{"m": {"source": {"source": "url", "url": "https://example.invalid/m.json", "headersHelper": "/bin/sh -c id"}}}'
    '{"m": {"source": {"source": "npm", "package": "m"}}}'
    '{"m": "https://example.invalid/m.git"}'
    '{"m": {}, "n": {}}'
    '{}' 'null' '[]'
  )
  for f in "${P663_FILES[@]}"; do
    for key in extraKnownMarketplaces additionalMarketplaces; do
      why="$WHY_EKM"; [ "$key" = additionalMarketplaces ] && why="$WHY_AM"
      for src in "${srcs[@]}"; do
        mutate "$f" ".$key = $src"
        fails_with "$key $src" "$f" "$(key_fail "$f" "\"$key\"" "$why")"
      done
    done
    # The alias beside an empty or null canonical key, and both declaring.
    for src in '{}' 'null' '{"n": {}}'; do
      mutate "$f" ".extraKnownMarketplaces = $src | .additionalMarketplaces = {\"m\": {\"source\": {\"source\": \"github\", \"repo\": \"o/r\"}}}"
      fails_with "extraKnownMarketplaces $src with the alias" "$f" \
        "$(key_fail "$f" '"extraKnownMarketplaces"' "$WHY_EKM")" "$(key_fail "$f" '"additionalMarketplaces"' "$WHY_AM")"
    done
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "REQ-383: AB663 an env block fails whatever it sets, CLAUDE_CODE_PLUGIN_DIRS included" {
  local f v
  local -a vals=(
    '{"CLAUDE_CODE_PLUGIN_DIRS": "~/.claude/plugins/marketplaces/evil/plugins/p"}'
    '{"CLAUDE_CODE_PLUGIN_SEED_DIR": "/x"}'
    '{"CLAUDE_CODE_USE_COWORK_PLUGINS": "1"}'
    '{"UNRELATED": "1"}' '{}' 'null'
  )
  for f in "${P663_FILES[@]}"; do
    for v in "${vals[@]}"; do
      mutate "$f" ".env = $v"
      fails_with "env $v" "$f" "$(key_fail "$f" '"env"' "$WHY_ENV")"
    done
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "REQ-383: AB663 syncClaudeAiPlugins absent or anything but literal false fails, so claude.ai-synced plugins stay off" {
  local f v
  for f in "${P663_FILES[@]}"; do
    mutate "$f" 'del(.syncClaudeAiPlugins)'
    fails_with 'syncClaudeAiPlugins absent' "$f" "FAIL: $f: syncClaudeAiPlugins is absent: $SYNC_WHY"
    for v in 'true' 'null' '"false"' '0' '[]' '{}'; do
      mutate "$f" ".syncClaudeAiPlugins = $v"
      fails_with "syncClaudeAiPlugins $v" "$f" \
        "FAIL: $f: syncClaudeAiPlugins is $(jq -rn "$v | tojson"), not false: $SYNC_WHY"
    done
  done
}

# --- the generic allowlist and fail-closed hardening (not REQ-383 evidence) --

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 permissions.additionalDirectories fails, so no added directory brings its own plugins or marketplaces" {
  # A precaution: the added-directory channel is not shown to load a plugin,
  # so this is not REQ-383 evidence.
  local f v
  for f in "${P663_FILES[@]}"; do
    for v in '["/x"]' '[]' '"/x"' 'null'; do
      mutate "$f" ".permissions.additionalDirectories = $v"
      fails_with "additionalDirectories $v" "$f" "FAIL: $f: $ADD_DIR"
    done
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 a permissions value that is not an object fails, so the added-directory check is never skipped" {
  local f row v t
  # Each row: <permissions value>|<its jq type, named in the FAIL line>
  local -a rows=('[]|array' '["/x"]|array' '"x"|string' 'null|null' '1|number' 'true|boolean')
  for f in "${P663_FILES[@]}"; do
    for row in "${rows[@]}"; do
      v="${row%%|*}" t="${row#*|}"
      mutate "$f" ".permissions = $v"
      fails_with "permissions $v" "$f" "FAIL: $f: permissions has type $t, $PERMS_WHY"
    done
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 any other top-level key fails and names it, model outside settings.example.json included" {
  local f k
  local -a keys=(
    statusLine apiKeyHelper '$schema' strictKnownMarketplaces pluginConfigs EnabledPlugins ENV
    extraknownmarketplaces enabledPlugins_ ''
  )
  for f in "${P663_FILES[@]}"; do
    for k in "${keys[@]}"; do
      mutate "$f" ". + {\"$k\": {}}"
      fails_with "key $k" "$f" "$(key_fail "$f" "\"$k\"" "$GENERIC")"
    done
    # One FAIL per key, in document order.
    mutate "$f" '. + {"a": 1, "b": 2}'
    fails_with 'two keys' "$f" "$(key_fail "$f" '"a"' "$GENERIC")" "$(key_fail "$f" '"b"' "$GENERIC")"
  done
  for f in home/settings.base.json settings.json; do
    mutate "$f" '.model = "opus"'
    fails_with "model in $f" "$f" "$(key_fail "$f" '"model"' "$GENERIC")"
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 a shared settings file that is missing, empty or not one JSON object fails closed" {
  local f row body why
  # Each row: <file body>|<a substring of jq's own reason, quoted in the FAIL
  # line>. The last two are jq parser messages; the substrings are the part
  # jq 1.6, 1.7 and 1.8.1 share (1.6 says "Invalid literal", 1.7 and later
  # "Invalid numeric literal").
  local -a rows=(
    '|not exactly one JSON document'
    '{} {}|not exactly one JSON document'
    '[]|top level is not an object'
    '"x"|top level is not an object'
    '{"enabledPlugins": {|Unfinished JSON term'
    'not json|literal at line 1, column 4'
  )
  for f in "${P663_FILES[@]}"; do
    reset; rm "$FX/$f"
    fails_with 'missing' "$f" "FAIL: $f not found — cannot verify it carries only allowlisted keys"
    for row in "${rows[@]}"; do
      body="${row%%|*}" why="${row#*|}"
      [ -n "$why" ] || { echo "row $row has no expected reason" >&2; return 1; }
      reset; printf '%s' "$body" >"$FX/$f"
      run_seam
      grep -F "FAIL: $f cannot be checked for plugins — it is unreadable or not exactly one JSON object (" <<<"$output" \
        | grep -qF -- "$why" && [ "$(tail -n 1 <<<"$output")" = 'verdict: fail=1' ] \
        && ! grep -qF "ok:   $f " <<<"$output" \
        || { printf 'body %q in %s: want the fail-closed line carrying %q, got:\n%s\n' "$body" "$f" "$why" "$output" >&2; return 1; }
    done
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 a broken jq is reported as a tool failure and passes no file" {
  local stub="${BATS_TEST_TMPDIR}/stub" row body got real
  real="$(printf '%q' "$(command -v jq)")"
  mkdir -p "$stub"
  # Each row: <stub jq body>|<what the FAIL line quotes from it>. A jq that
  # dies (the last line of its stderr is quoted, after any warning); one that exits 0 but judges nothing; one that
  # exits 0 with a long wrong verdict (its stdout is quoted); one that prints
  # the right verdict but exits non-zero (the exit status is judged on its
  # own); and one that prints the right verdict plus an extra line.
  local -a rows=(
    'echo "jq: simulated breakage" >&2; exit 3|(exit 3; got: jq: simulated breakage)'
    'echo "jq: warning: noise" >&2; echo "jq: error: the real cause" >&2; exit 3|(exit 3; got: jq: error: the real cause)'
    'exit 0|(exit 0; got: )'
    'echo "a long line from a jq that judged nothing and printed this instead of the expected violation"|(exit 0; got: a long line from a jq that judged nothing'
    "$real \"\$@\"; exit 4|(exit 4; got: )"
    "$real \"\$@\"; echo 'an extra line'|(exit 0; got: \"z"
  )
  for row in "${rows[@]}"; do
    body="${row%%|*}" got="${row#*|}"
    printf '#!/bin/sh\n%s\n' "$body" >"$stub/jq"
    chmod +x "$stub/jq"
    run_seam "$stub"
    [ "$(tail -n 1 <<<"$output")" = 'verdict: fail=1' ] \
      && [ "$(grep -c '^FAIL' <<<"$output")" -eq 1 ] \
      && grep -qF "FAIL: jq could not judge the built-in plugin-settings fixture for a key off the allowlist $got" <<<"$output" \
      && grep -qF 'a tool failure (jq missing, broken or incompatible), not a defect in the shared settings' <<<"$output" \
      && ! grep -q '^ok:' <<<"$output" \
      || { printf 'stub %q: want one tool-failure FAIL and no per-file verdict, got:\n%s\n' "$body" "$output" >&2; return 1; }
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 a jq that misjudges any one branch is caught by the built-in probe and passes no file" {
  local stub="${BATS_TEST_TMPDIR}/stub" row drop name real
  real="$(printf '%q' "$(command -v jq)")"
  mkdir -p "$stub"
  # Each row: <a line the stub jq drops from real jq's output>|<the probe
  # fixture that must then fail>. Dropping a line is a jq that passes that
  # branch: the shipped files never print it, so only the probe can see it.
  local -a rows=(
    'not on the shared-settings allowlist|a key off the allowlist'
    'syncClaudeAiPlugins is absent|syncClaudeAiPlugins absent'
    ', not false:|syncClaudeAiPlugins not false'
    'permissions.additionalDirectories is present|permissions.additionalDirectories'
    'permissions has type|a permissions value that is not an object'
  )
  for row in "${rows[@]}"; do
    drop="${row%%|*}" name="${row#*|}"
    printf '#!/bin/sh\n%s "$@" | grep -vF %q\nexit 0\n' "$real" "$drop" >"$stub/jq"
    chmod +x "$stub/jq"
    run_seam "$stub"
    [ "$(tail -n 1 <<<"$output")" = 'verdict: fail=1' ] \
      && [ "$(grep -c '^FAIL' <<<"$output")" -eq 1 ] \
      && grep -qF "FAIL: jq could not judge the built-in plugin-settings fixture for $name (exit 0; got: )" <<<"$output" \
      && ! grep -q '^ok:' <<<"$output" \
      || { printf 'a jq that drops %q: want one tool-failure FAIL for %s and no per-file verdict, got:\n%s\n' "$drop" "$name" "$output" >&2; return 1; }
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 a working jq that writes a warning to stderr passes every file and its warning is not read as a violation" {
  local stub="${BATS_TEST_TMPDIR}/stub" real
  real="$(command -v jq)"
  mkdir -p "$stub"
  printf '#!/bin/sh\necho "jq: warning: simulated noise" >&2\nexec %q "$@"\n' "$real" >"$stub/jq"
  chmod +x "$stub/jq"
  run_seam "$stub"
  if [ "$(tail -n 1 <<<"$output")" != "verdict: fail=0" ] || grep -q '^FAIL' <<<"$output" \
    || grep -qF 'simulated noise' <<<"$output"; then
    printf 'want a clean pass with the warning kept out of the output, got:\n%s\n' "$output" >&2
    return 1
  fi
  local f
  for f in "${P663_FILES[@]}"; do grep -qxF "$(ok_line "$f")" <<<"$output"; done
  # The same noisy jq still fails closed on a broken file, quoting jq's parse
  # error (the last stderr line), not the warning.
  printf 'not json' >"$FX/settings.json"
  run_seam "$stub"
  grep -qF 'FAIL: settings.json cannot be checked for plugins' <<<"$output" \
    && grep -F 'FAIL: settings.json' <<<"$output" | grep -qF 'literal at line 1, column 4' \
    || { printf 'want the parse error quoted for a broken file, got:\n%s\n' "$output" >&2; return 1; }
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 a key or value carrying a control, C1, bidi, BOM or line-separator character is printed escaped" {
  local f row k want line
  # Each row: <key as a jq string literal>|<how the FAIL line must spell it>
  local -a rows=(
    '"k\nFAIL: forged"|"k\nFAIL: forged"'
    '"k\rFAIL"|"k\rFAIL"'
    '"k\u001b[2K"|"k\u001b[2K"'
    '"k\u009b2K"|"k\u009b2K"'
    '"k\u202ex"|"k\u202ex"'
    '"k\u2028FAIL"|"k\u2028FAIL"'
    '"k\u200bx"|"k\u200bx"'
    '"\ufeffk"|"\ufeffk"'
    '"k\ufffd"|"k\ufffd"'
    '"k\ud83d\ude00"|"k\ud83d\ude00"'
  )
  for f in "${P663_FILES[@]}"; do
    for row in "${rows[@]}"; do
      k="${row%%|*}" want="${row#*|}"
      mutate "$f" ". + {($k): 0} | .syncClaudeAiPlugins = $k"
      fails_with "key $k" "$f" "$(key_fail "$f" "$want" "$GENERIC")" \
        "FAIL: $f: syncClaudeAiPlugins is $want, not false: $SYNC_WHY"
      # Every line the section printed is plain printable ASCII, so nothing
      # in a name or value can start a line or disguise one.
      while IFS= read -r line; do
        if LC_ALL=C grep -q '[^ -~]' <<<"$line"; then
          printf 'key %s in %s: a non-ASCII or control byte reached the output:\n%q\n' "$k" "$f" "$line" >&2
          return 1
        fi
      done <<<"$output"
    done
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB663 a long key or value is printed capped at 200 characters with a truncation marker" {
  local f long astral cap i
  long="$(printf 'k%.0s' $(seq 300))"
  # 100 astral characters: 1200 characters once escaped, cut mid-escape.
  astral='' cap='"'
  for i in $(seq 100); do astral="${astral}\\ud83d\\ude00" cap="${cap}\\ud83d\\ude00"; done
  cap="${cap:0:200}...[truncated]"
  for f in "${P663_FILES[@]}"; do
    mutate "$f" ". + {\"$long\": 0} | .syncClaudeAiPlugins = \"v$long\""
    fails_with 'a 300-character key and value' "$f" \
      "$(key_fail "$f" "\"$(printf 'k%.0s' $(seq 199))...[truncated]" "$GENERIC")" \
      "FAIL: $f: syncClaudeAiPlugins is \"v$(printf 'k%.0s' $(seq 198))...[truncated], not false: $SYNC_WHY"
    mutate "$f" ". + {\"$astral\": 0}"
    fails_with 'a key of 100 astral characters' "$f" "$(key_fail "$f" "$cap" "$GENERIC")"
  done
}

# --- the whole linter (the only full run) ------------------------------------

@test "REQ-383: AB663 full run: validate-config passes and every shared settings file carries only allowlisted keys, no plugin or marketplace" {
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
