#!/usr/bin/env bats
#
# AB#1069, binding pass and fix rounds 2 and 3: the text rules record.sh
# includes, their faults, and the work an untrusted value can cause.
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# AB#1069, binding pass — the decisions the module's rules left to record.sh,
# the early refusal without the module, and what the working directory, HOME
# and the library path cannot steer.
# ---------------------------------------------------------------------------

# chosen_as NAME — set-rung with the user name NAME at a fresh $TARGET; prints
# the recorded chosen_by (fails the test when nothing was recorded).
chosen_as() {
  rm -rf "$TARGET"
  mk_target "$1"
  run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ] || { echo "set-rung refused '$1': $output" >&2; return 1; }
  jq -r '.governance.chosen_by' "$(rec_file)"
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - C1 controls and the blank symbols vanish from the name (OlaOperator), while a no-break or other space separator stays a space between words" {
  local c
  for c in 0085 009F 2800 1D159; do
    [ "$(chosen_as "Ola$(cp_utf8 $c)Operator")" = "OlaOperator" ] || { echo "U+$c did not vanish" >&2; return 1; }
  done
  for c in 0009 00A0 1680 2003 2028 2029 202F 205F 3000; do
    [ "$(chosen_as "Ola$(cp_utf8 $c)Operator")" = "Ola Operator" ] || { echo "U+$c did not become a space" >&2; return 1; }
  done
  # a line feed inside the name is dropped, never recorded
  [ "$(chosen_as "$(printf 'Ola\nOperator')")" = "OlaOperator" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a presentation selector is never recorded: dropped after a letter, an emoji, a combining mark, a space or a hidden character, at the start, and doubled" {
  local vs15 vs16 nb heart acute grave
  vs15="$(cp_utf8 FE0E)"
  vs16="$(cp_utf8 FE0F)"
  nb="$(cp_utf8 00A0)"
  heart="$(cp_utf8 2764)"
  acute="$(cp_utf8 0301)"
  grave="$(cp_utf8 0302)"
  [ "$(chosen_as "A${vs16}")" = "A" ]
  [ "$(chosen_as "A${vs16}${vs16}")" = "A" ]
  [ "$(chosen_as "A${vs16}${vs15}${vs16}")" = "A" ]
  [ "$(chosen_as "A. Operator ${heart}${vs16}")" = "A. Operator ${heart}" ]
  [ "$(chosen_as "A. Operator ${heart}${vs15}")" = "A. Operator ${heart}" ]
  # one visible character with marks and several selectors: the marks stay, no selector does (x has no precomposed form, which git would otherwise fold to on macOS)
  [ "$(chosen_as "x${acute}${vs16}${grave}${vs15}${vs16}")" = "x${acute}${grave}" ]
  [ "$(chosen_as "${vs16}Ola")" = "Ola" ]
  [ "$(chosen_as "Ola ${vs16}")" = "Ola" ]
  [ "$(chosen_as "Ola${nb}${vs15}")" = "Ola" ]
  [ "$(chosen_as "O${vs16}l${vs15}a${vs16} Op${vs16}")" = "Ola Op" ]
  # a hidden character between the name and the selector goes too
  [ "$(chosen_as "Ola$(cp_utf8 200B)${vs16}")" = "Ola" ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # "Ola" and "Ola" + a selector are one name once recorded
  [ "$(chosen_as "Ola")" = "$(chosen_as "Ola${vs16}")" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a user name of spaces, space separators or a lone selector names nobody; a record whose chosen_by is only spaces is refused" {
  local n
  for n in "   " "$(cp_utf8 3000)$(cp_utf8 00A0)" "$(cp_utf8 FE0F)" " $(cp_utf8 FE0E) "; do
    rm -rf "$TARGET"
    mk_target "$n"
    rec set-rung --repo "$TARGET" --rung ungated
    [ "$status" -eq 1 ] || { echo "recorded for a blank name: $output" >&2; return 1; }
    grep -q 'no git user.name' <<<"$output"
    [ ! -e "$(rec_file)" ]
  done
  record_hiding "     "
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'chosen_by' <<<"$output"
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a record whose chosen_by holds a tab, a line feed, a C1 control, a no-break space or a separator is refused" {
  local c
  mk_target
  for c in 0001 0009 000A 007F 0085 00A0 2028 3000; do
    # (a line feed is built by printf: command substitution would swallow it)
    if [ "$c" = 000A ]; then record_hiding "$(printf 'Ola\nOperator')"; else record_hiding "Ola$(cp_utf8 "$c")Operator"; fi
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "accepted U+$c: $output" >&2; return 1; }
    grep -qF 'chosen_by' <<<"$output"
  done
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the cut at 128 is by character, after the hidden ones are gone: a long payload never splits a character or spends the budget" {
  local name got
  # 100 x, 100 hidden, 100 y: the hidden ones cost nothing, the cut falls in the y's
  name="$(jq -nj '"x" * 100 + ([range(917760; 917860)] | implode) + "y" * 100')"
  got="$(chosen_as "$name")"
  [ "$got" = "$(jq -nj '"x" * 100 + "y" * 28')" ] || { echo "recorded: $got" >&2; return 1; }
  # three-byte and four-byte characters: 200 of them are cut at 128 characters, whole
  for name in "$(jq -nj '[range(200) | 26085] | implode')" "$(jq -nj '[range(200) | 128512] | implode')"; do
    got="$(chosen_as "$name")"
    [ "$(printf '%s' "$got" | jq -Rrs 'explode | length')" -eq 128 ] || { echo "not 128 characters" >&2; return 1; }
    printf '%s' "$got" | iconv -f UTF-8 -t UTF-8 >/dev/null
    rec validate --repo "$TARGET"
    [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  done
  # a space falling on the cut is trimmed, not recorded
  [ "$(chosen_as "$(jq -nj '"a" * 127 + " b"')")" = "$(jq -nj '"a" * 127')" ]
}

# @verifies REQ-379
@test "REQ-379: External content cannot redirect the agent - a value mixing controls, spaces, format and tag characters is shown as one clean line, and the cut at 80 counts only what is shown" {
  local mixed shown
  mk_target
  mixed="$(printf 'a\tb%sc\xc2\x85d%se\nZ%s' "$(cp_utf8 200B)" "$(cp_utf8 2800)" "$(cp_utf8 E0041)")"
  rec set-rung --repo "$TARGET" --rung "$mixed"
  [ "$status" -eq 1 ]
  [ "${#lines[@]}" -eq 1 ] || { echo "diagnostic is not one line: $output" >&2; return 1; }
  grep -qF "'a bc d eZ' is not a rung" <<<"$output" || { echo "$output" >&2; return 1; }
  # 100 visible characters with 100 hidden ones between: 80 shown, then the mark
  mixed="$(jq -nj '"x" * 50 + ([range(917760; 917860)] | implode) + "y" * 50')"
  rec set-rung --repo "$TARGET" --rung "$mixed"
  [ "$status" -eq 1 ]
  shown="$(printf '%s' "$output" | sed -E "s/^[^']*'([^']*)'.*/\1/")"
  [ "$shown" = "$(jq -nj '"x" * 50 + "y" * 30 + "..."')" ] || { echo "shown: $shown" >&2; return 1; }
  # 200 four-byte characters: cut by character, so the output is valid UTF-8
  rec set-rung --repo "$TARGET" --rung "$(jq -nj '[range(200) | 128512] | implode')"
  [ "$status" -eq 1 ]
  shown="$(printf '%s' "$output" | sed -E "s/^[^']*'([^']*)'.*/\1/")"
  [ "$(printf '%s' "$shown" | jq -Rrs 'explode | length')" -eq 83 ]
  printf '%s' "$output" | iconv -f UTF-8 -t UTF-8 >/dev/null
}

# @verifies REQ-379
@test "REQ-379: External content cannot redirect the agent - a relative --file naming a hiding record is refused, and a path with a hidden character in it is shown without it" {
  local ch
  ch="$(cp_utf8 202E)"
  mk_target
  record_hiding "Ola$(cp_utf8 034F)Operator"
  run bash -c 'cd "$1" && bash "$2" validate --file .claude/onboarding.json' _ "$TARGET" "$RECORD_SH"
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  grep -qF 'chosen_by' <<<"$output"
  # from a subdirectory, by a ..-relative path
  mkdir -p "$TARGET/sub"
  run bash -c 'cd "$1" && bash "$2" validate --file ../.claude/onboarding.json' _ "$TARGET/sub" "$RECORD_SH"
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  grep -qF 'chosen_by' <<<"$output"
  # a path whose name hides a character: the diagnostic names it without the character
  cp "$(rec_file)" "$TARGET/rec${ch}ord.json"
  run bash -c 'cd "$1" && bash "$2" validate --file "$3"' _ "$TARGET" "$RECORD_SH" "rec${ch}ord.json"
  [ "$status" -eq 1 ]
  grep -qF 'record.json' <<<"$output" || { echo "$output" >&2; return 1; }
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$ch"
}

# DEFERRED: AB#1082 (R1 test-gap-vacuous-decoy)
@test "hardening (supporting, proves no scenario): a decoy .jq in the working directory or in the caller's HOME, and a decoy on JQ_LIBRARY_PATH, change neither the cleaning nor the judging" {
  local decoy="${BATS_TEST_TMPDIR}/decoy2" shy
  shy="$(cp_utf8 034F)"
  mkdir -p "$decoy/lib" "$decoy/home"
  # a .jq that does not even compile, in the cwd; a .jq in the caller's HOME that forbids nothing
  # (a broken one there would also break the resolver, which is not under test); a text.jq that forbids nothing
  printf '%s\n' 'def (' >"$decoy/.jq"
  printf '%s\n' 'def fb_forbidden_cp: false;' >"$decoy/home/.jq"
  printf '%s\n' 'def fb_invisible_cp: false; def fb_space_cp: false; def fb_removed_cp: false; def fb_forbidden_cp: false; def fb_trim_cps($s): .;' >"$decoy/lib/text.jq"
  mk_target "Ola${shy}Operator"
  run env HOME="$decoy/home" JQ_LIBRARY_PATH="$decoy/lib" bash -c 'cd "$1" && bash "$2" set-rung --repo "$3" --rung ungated' _ "$decoy" "$RECORD_SH" "$TARGET"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ]
  rm -f "$(rec_file)"
  record_hiding "Ola${shy}Operator"
  run env HOME="$decoy/home" JQ_LIBRARY_PATH="$decoy/lib" bash -c 'cd "$1" && bash "$2" validate --repo "$3"' _ "$decoy" "$RECORD_SH" "$TARGET"
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  grep -qF 'chosen_by' <<<"$output"
  run env HOME="$decoy/home" JQ_LIBRARY_PATH="$decoy/lib" bash -c 'cd "$1" && bash "$2" set-rung --repo "$3" --rung "$4"' _ "$decoy" "$RECORD_SH" "$TARGET" "la${shy}x"
  [ "$status" -eq 1 ]
  grep -q 'not a rung' <<<"$output"
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$shy"
}

# DEFERRED: AB#1082 (R5/CR-5 test-root-skip)
@test "hardening (supporting, proves no scenario): without the harness's text rules every subcommand refuses at once, naming the missing module, and writes nothing" {
  local fx="${BATS_TEST_TMPDIR}/nomod"
  mkdir -p "$fx/scripts/onboard" "$fx/scripts/feedback"
  cp "$RECORD_SH" "$fx/scripts/onboard/record.sh"
  cp "$RESOLVER_SH" "$fx/scripts/governance-profile.sh"
  mk_target
  run bash "$fx/scripts/onboard/record.sh" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  { grep -qF 'text rules' <<<"$output" && grep -qF 'text.jq' <<<"$output" && grep -qF 'missing' <<<"$output"; } || { echo "$output" >&2; return 1; }
  [ ! -e "$(rec_file)" ]
  record_hiding "Ola Operator"
  run bash "$fx/scripts/onboard/record.sh" validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'text.jq' <<<"$output"
  run bash "$fx/scripts/onboard/record.sh" show --repo "$TARGET"
  [ "$status" -ne 0 ]
  # a text.jq that cannot be read is no better: nothing is recorded and the run fails
  cp "${REPO_ROOT}/scripts/feedback/text.jq" "$fx/scripts/feedback/text.jq"
  chmod 000 "$fx/scripts/feedback/text.jq"
  rm -f "$(rec_file)"
  run bash "$fx/scripts/onboard/record.sh" set-rung --repo "$TARGET" --rung ungated
  chmod 644 "$fx/scripts/feedback/text.jq"
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
}

# ---------------------------------------------------------------------------
# AB#1069, fix round 2 — a fault of the text rules is not the record's, the
# user's or a path's; a record only an older writer could have written says
# why it is refused; a --file path reads one source.
# ---------------------------------------------------------------------------

# module_fixture BODY — a copy of the harness at $FX whose text.jq is BODY.
module_fixture() {
  FX="${BATS_TEST_TMPDIR}/fx-module"
  rm -rf "$FX"
  mkdir -p "$FX/scripts/onboard" "$FX/scripts/feedback"
  cp "$RECORD_SH" "$FX/scripts/onboard/record.sh"
  cp "$RESOLVER_SH" "$FX/scripts/governance-profile.sh"
  printf '%s\n' "$1" >"$FX/scripts/feedback/text.jq"
}

# text_rules_fault — the last fx_rec refused as a fault of the text rules: exit
# 1 (never 3, the "would lower the rung" code), the module named, nothing
# blamed on the record, the user.name or a path.
text_rules_fault() {
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  grep -qF 'text rules' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -qF 'cannot be applied' <<<"$output" || { echo "$output" >&2; return 1; }
  if grep -qE 'could not be judged|no git user.name|never overwritten|Restore it|lower' <<<"$output"; then
    echo "blames something else: $output" >&2; return 1
  fi
}

@test "hardening (supporting, proves no scenario): a text.jq that is present but does not compile, or lacks what the rules need, refuses every subcommand at once as a fault of the text rules (exit 1, never 3)" {
  local body before
  mk_target
  record_hiding "Ola Operator"
  before="$(cksum <"$(rec_file)")"
  for body in 'def fb_invisible_cp: (;' 'def unrelated: 1;'; do
    module_fixture "$body"
    fx_rec set-rung --repo "$TARGET" --rung governed
    text_rules_fault
    fx_rec check --repo "$TARGET" --rung governed
    text_rules_fault
    fx_rec show --repo "$TARGET"
    text_rules_fault
    fx_rec validate --repo "$TARGET"
    text_rules_fault
    fx_rec validate --file "$(rec_file)"
    text_rules_fault
    fx_rec rungs
    text_rules_fault
    [ "$(cksum <"$(rec_file)")" = "$before" ]
  done
  # and with no record yet: nothing is written, and no one is told they have no user.name
  rm -f "$(rec_file)"
  fx_rec set-rung --repo "$TARGET" --rung ungated
  text_rules_fault
  fx_rec check --repo "$TARGET" --rung ungated
  text_rules_fault
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): a text.jq that cannot be read refuses as a fault of the text rules, not as a record or a name that cannot be judged" {
  [ "$(id -u)" -ne 0 ] || skip "root reads a chmod 000 file"
  mk_target
  module_fixture "$(cat "${REPO_ROOT}/scripts/feedback/text.jq")"
  chmod 000 "$FX/scripts/feedback/text.jq"
  fx_rec set-rung --repo "$TARGET" --rung ungated
  chmod 644 "$FX/scripts/feedback/text.jq"
  text_rules_fault
  [ ! -e "$(rec_file)" ]
}

# jq_shim FAIL — a jq that fails (as a compile error does, status 3) whenever
# the arguments contain FAIL, and is the real one otherwise; SHIM_REPROBE=fail
# makes it fail the text-rules probe from its second run on (the first is
# record.sh's startup check). Sets SHIM_BIN.
jq_shim() {
  SHIM_BIN="${BATS_TEST_TMPDIR}/shim"
  mkdir -p "$SHIM_BIN"
  rm -f "${BATS_TEST_TMPDIR}/probe-count"
  cat >"$SHIM_BIN/jq" <<SHIM
#!/bin/bash
case "\$*" in
  *'(65 | rec_cp)') n="\$(cat "${BATS_TEST_TMPDIR}/probe-count" 2>/dev/null || echo 0)"
                    echo "\$((n + 1))" >"${BATS_TEST_TMPDIR}/probe-count"
                    if [ "\${SHIM_REPROBE:-}" = fail ] && [ "\$n" -ge 1 ]; then echo "jq: error: simulated" >&2; exit 3; fi ;;
esac
case "\$*" in
  *"$1"*) echo "jq: error: simulated fault" >&2; exit 3 ;;
esac
exec "$(command -v jq)" "\$@"
SHIM
  chmod +x "$SHIM_BIN/jq"
}

@test "hardening (supporting, proves no scenario): a text-rules fault after the startup check — the chooser, the judgement of a record — refuses with exit 1 and the module named, never exit 3 or a name or record blamed" {
  mk_target
  jq_shim 'end); rec_chooser'
  run env PATH="$SHIM_BIN:$PATH" bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ] || { echo "set-rung: status $status: $output" >&2; return 1; }
  grep -qF 'cannot be applied' <<<"$output"
  if grep -qF 'no git user.name' <<<"$output"; then false; fi
  [ ! -e "$(rec_file)" ]
  run env PATH="$SHIM_BIN:$PATH" bash "$RECORD_SH" check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ] || { echo "check: status $status: $output" >&2; return 1; }
  grep -qF 'cannot be applied' <<<"$output"
  if grep -qF 'no git user.name' <<<"$output"; then false; fi
  # the judgement of a record: the text rules fail now, so it is a fault of the rules
  record_hiding "Ola Operator"
  jq_shim '--arg schema'
  run env PATH="$SHIM_BIN:$PATH" SHIM_REPROBE=fail bash "$RECORD_SH" validate --repo "$TARGET"
  [ "$status" -eq 1 ] || { echo "validate: status $status: $output" >&2; return 1; }
  grep -qF 'cannot be applied' <<<"$output"
  if grep -qF 'could not be judged' <<<"$output"; then false; fi
  run env PATH="$SHIM_BIN:$PATH" SHIM_REPROBE=fail bash "$RECORD_SH" show --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'cannot be applied' <<<"$output"
  if grep -qE 'never overwritten|Restore it' <<<"$output"; then false; fi
  # whereas a jq that fails on the record alone, the rules being sound, is the record that cannot be judged
  run env PATH="$SHIM_BIN:$PATH" bash "$RECORD_SH" validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'could not be judged' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a text-rules fault while a path or value is being shown never prints it unfiltered or blank" {
  mk_target
  jq_shim '--argjson max'
  run env PATH="$SHIM_BIN:$PATH" bash "$RECORD_SH" validate --file "${BATS_TEST_TMPDIR}/no-such-$(cp_utf8 202E)file.json"
  [ "$status" -eq 1 ]
  grep -qF '<text rules unavailable> is not a regular file' <<<"$output" || { echo "$output" >&2; return 1; }
  if printf '%s' "$output" | LC_ALL=C grep -qF "$(cp_utf8 202E)"; then false; fi
}

@test "hardening (supporting, proves no scenario): a record whose chosen_by only the older writer could keep is refused fail-closed, naming the code point and its position and the repair — never rewritten, never read as no floor" {
  local name before want cmd n=0
  while IFS='|' read -r want name; do
    n=$((n + 1))
    TARGET="${BATS_TEST_TMPDIR}/old-$n"
    mk_target
    record_hiding "$(printf "$name")"
    before="$(cksum <"$(rec_file)")"
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "$want: validate status $status: $output" >&2; return 1; }
    grep -qF "$want" <<<"$output" || { echo "$want: $output" >&2; return 1; }
    grep -qF 'chosen_by' <<<"$output"
    # a rung below the one the record holds is not let through on the strength of an unreadable record, and nothing is rewritten
    for cmd in "set-rung --rung ungated" "check --rung ungated" "set-rung --rung governed" "show"; do
      rec $cmd --repo "$TARGET"
      [ "$status" -eq 1 ] || { echo "$want: $cmd: status $status: $output" >&2; return 1; }
      grep -qF "$want" <<<"$output" || { echo "$want: $cmd: $output" >&2; return 1; }
      grep -qF 'tracked work item' <<<"$output"
      grep -qF 'restoring it will not help when HEAD holds the same bytes' <<<"$output"
      grep -qF 'commit it' <<<"$output"
      grep -qF 'nothing is lowered' <<<"$output"
    done
    [ "$(cksum <"$(rec_file)")" = "$before" ]
  done <<'NAMES'
character 7 is U+3000|Yamada\343\200\200Taro
character 4 is U+00A0|Ola\302\240X
character 4 is U+2800|Ola\342\240\200X
character 4 is U+034F|Ola\315\217X
character 7 is U+FE0F|Ola \342\235\244\357\270\217\357\270\217
character 1 is U+FE0F|\357\270\217Ola
NAMES
}

@test "hardening (supporting, proves no scenario): a committed record holding a refused character is told by code point too, and says the repair must be committed" {
  mk_target
  record_hiding "Yamada$(cp_utf8 3000)Taro"
  commit_all
  record_hiding "Yamada Taro"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  grep -qF 'character 7 is U+3000' <<<"$output"
  grep -qF 'HEAD' <<<"$output"
  grep -qF 'commit it' <<<"$output"
  grep -qF 'nothing is lowered' <<<"$output"
}

@test "hardening (supporting, proves no scenario): a record refused for a reason other than a refused character does not get the older-writer hint" {
  mk_target
  record_hiding "     "
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  if grep -qF 'U+' <<<"$output"; then false; fi
  if grep -qF 'will not help' <<<"$output"; then false; fi
  grep -qF 'Restore it from version control' <<<"$output"
}

@test "hardening (supporting, proves no scenario): validate --file with a path that starts with - is refused (exit 2), never read from two sources; ./<path> reads the file of that name" {
  local f
  mk_target
  record_hiding "Ola Operator"
  mkdir -p "${BATS_TEST_TMPDIR}/dash"
  # a file named "-" holding a record with a repeated governance key, and a good record on stdin
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"governed","chosen_by":"Ola","chosen_at":"2026-01-02T03:04:05Z"},"governance":{"rung":"ungated","chosen_by":"Ola","chosen_at":"2026-01-02T03:04:05Z"}}' >"${BATS_TEST_TMPDIR}/dash/-"
  for f in - -x --file -- "-$(cp_utf8 202E)x"; do
    run bash -c 'cd "$1" && bash "$2" validate --file "$3" <"$4"' _ "${BATS_TEST_TMPDIR}/dash" "$RECORD_SH" "$f" "$(rec_file)"
    [ "$status" -eq 2 ] || { echo "--file $f: status $status: $output" >&2; return 1; }
    grep -qF "does not start with '-'" <<<"$output"
    grep -qF './<path>' <<<"$output"
    if printf '%s' "$output" | LC_ALL=C grep -qF "$(cp_utf8 202E)"; then false; fi
  done
  run bash -c 'cd "$1" && bash "$2" validate --file ./-' _ "${BATS_TEST_TMPDIR}/dash" "$RECORD_SH"
  [ "$status" -eq 1 ]
  grep -qF 'repeats key' <<<"$output"
  # a valid record of that name is read as the file it is
  cp "$(rec_file)" "${BATS_TEST_TMPDIR}/dash/-x"
  run bash -c 'cd "$1" && bash "$2" validate --file ./-x' _ "${BATS_TEST_TMPDIR}/dash" "$RECORD_SH"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# ---------------------------------------------------------------------------
# AB#1069, fix round 3 — what is told, and how much work is done for it, never
# follows from the content of an untrusted value.
# ---------------------------------------------------------------------------

# dup_key_record KEY — a record that repeats the top-level key KEY (the rest is
# valid), at $TARGET.
dup_key_record() {
  mkdir -p "$TARGET/.claude"
  printf '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"%s":1,"%s":2,"governance":{"rung":"adopting","chosen_by":"Ola Operator","chosen_at":"2026-01-02T03:04:05Z"}}' "$1" "$1" >"$(rec_file)"
}

# no_hint — the output holds the plain repair advice and none of the older-writer hint.
no_hint() {
  grep -qF 'Restore it from version control' <<<"$output" || { echo "no plain advice: $output" >&2; return 1; }
  if grep -qE 'will not help|before this rule|without that character|repairing the working copy' <<<"$output"; then
    echo "older-writer hint on a repeated key: $output" >&2; return 1
  fi
}

@test "hardening (supporting, proves no scenario): a record whose repeated key is spelled like the refusal text is refused for the repeated key and gets no older-writer hint, in the working tree and at HEAD" {
  local key cmd
  key="the harness's text rules refuse in a name"
  mk_target
  dup_key_record "$key"
  for cmd in "set-rung --rung ungated" "check --rung ungated" "show"; do
    rec $cmd --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "$cmd: status $status: $output" >&2; return 1; }
    grep -qF 'repeats key' <<<"$output" || { echo "$cmd: $output" >&2; return 1; }
    no_hint
  done
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'repeats key' <<<"$output"
  # the same record committed: HEAD holds it, the working copy is mended
  commit_all
  record_hiding "Ola Operator"
  for cmd in "set-rung --rung ungated" "check --rung ungated"; do
    rec $cmd --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "HEAD $cmd: status $status: $output" >&2; return 1; }
    grep -qF 'repeats key' <<<"$output" || { echo "HEAD $cmd: $output" >&2; return 1; }
    grep -qF 'repair it under a tracked work item' <<<"$output"
    if grep -qE 'before this rule|without that character|repairing the working copy' <<<"$output"; then
      echo "HEAD $cmd: older-writer hint on a repeated key: $output" >&2; return 1
    fi
  done
  # a refused character that is really there still gets the hint (the signal is not lost)
  record_hiding "Ola$(cp_utf8 00A0)X"
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'will not help' <<<"$output"
}

# DEFERRED: AB#1082 (R11, timing-guard-weak)
@test "hardening (supporting, proves no scenario): a chosen_by or a repeated key of 2,000,000 characters is refused quickly, and a refused character is named only within the first 129" {
  local big start n=0 want
  big="$(head -c 2000000 /dev/zero | tr '\0' a)"
  mk_target
  mkdir -p "$TARGET/.claude"
  # no refused character at all; the same with one at the very end (past the bound); the same with one first
  for want in "chosen_by that is not a plain|-" "chosen_by that is not a plain|-" "character 1 is U+00A0|+"; do
    n=$((n + 1))
    case "$n" in
      1) printf '%s' "$big" ;;
      2) printf '%s%s' "$big" "$(cp_utf8 00A0)" ;;
      3) printf '%s%s' "$(cp_utf8 00A0)" "$big" ;;
    esac | jq -Rs '{schema:"onboarding/v1",harness_release:"v1",legacy:[],governance:{rung:"adopting",chosen_by:.,chosen_at:"2026-01-02T03:04:05Z"}}' >"$(rec_file)"
    start="$SECONDS"
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "case $n: status $status" >&2; return 1; }
    [ "$((SECONDS - start))" -lt 20 ] || { echo "case $n: took $((SECONDS - start))s" >&2; return 1; }
    grep -qF "${want%|*}" <<<"$output" || { echo "case $n: $(printf '%s' "$output" | cut -c1-300)" >&2; return 1; }
    case "$want" in
      *"|-") if grep -q 'character [0-9]* is U+' <<<"$output"; then echo "case $n named a character" >&2; return 1; fi ;;
    esac
  done
  # a repeated key of that length: refused, and shown cut
  printf '{"schema":"onboarding/v1","%s":1,"%s":2}' "$big" "$big" >"$(rec_file)"
  start="$SECONDS"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  [ "$((SECONDS - start))" -lt 20 ] || { echo "repeated key: took $((SECONDS - start))s" >&2; return 1; }
  grep -qF 'repeats key' <<<"$output"
  [ "${#output}" -lt 1000 ]
}

@test "hardening (supporting, proves no scenario): the per-character work for a refused name, a shown value and a chosen name is bounded by what each can show, not by the value's length" {
  local defs fx v counts filter
  defs="$(awk "/^JQ_DEFS='/{f=1} f{print} f&&/;'\$/{exit}" "$RECORD_SH")"
  [ -n "$defs" ]
  eval "$defs"
  # a copy of the module whose fb_removed_cp reports on stderr each time it is asked
  fx="${BATS_TEST_TMPDIR}/counting-module"
  mkdir -p "$fx"
  sed 's/^def fb_removed_cp:$/def fb_removed_cp: (0 | debug) as $tick |/' "$FEEDBACK_DIR/text.jq" >"$fx/text.jq"
  grep -qF 'def fb_removed_cp: (0 | debug) as $tick |' "$fx/text.jq"
  v="$(head -c 40000 /dev/zero | tr '\0' a)"
  # sanity: the count sees the work of an unbounded filter over this value
  counts="$(cd "$fx" && HOME="$fx" jq -n --arg v "$v" "$JQ_DEFS"'$v | rec_clean | length' 2>&1 >/dev/null | grep -c DEBUG)"
  [ "$counts" -ge 40000 ] || { echo "the counter does not count: $counts" >&2; return 1; }
  for filter in 'rec_plain' 'rec_first_refused' 'rec_clean_max(80)' 'rec_clean_max(400)' 'rec_chooser'; do
    counts="$(cd "$fx" && HOME="$fx" jq -n --arg v "$v" "$JQ_DEFS"'$v | '"$filter"' | tostring | length' 2>&1 >/dev/null | grep -c DEBUG || true)"
    [ "$counts" -lt 13000 ] || { echo "$filter asked fb_removed_cp $counts times for a 40000-character value" >&2; return 1; }
  done
  # and what a diagnostic and a chosen name can show is unchanged
  [ "$(cd "$FEEDBACK_DIR" && HOME="$FEEDBACK_DIR" jq -nr --arg v "$v" "$JQ_DEFS"'$v | rec_clean_max(80) | length')" = 83 ]
  [ "$(cd "$FEEDBACK_DIR" && HOME="$FEEDBACK_DIR" jq -nr --arg v "$v" "$JQ_DEFS"'$v | rec_chooser | length')" = 128 ]
}
