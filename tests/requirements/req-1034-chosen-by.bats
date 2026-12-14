#!/usr/bin/env bats
#
# AB#1069: the recorded chosen_by stays readable, against the harness's one
# list of invisible characters (REQ-1034, REQ-379).
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# AB#1069 — the "who chose it" of the record stays READABLE: a name made of
# invisible, look-alike-hiding characters the filter lists do not yet cover is
# not recorded or shown as if it were plain (REQ-1034 / REQ-379).
# ---------------------------------------------------------------------------

# Invisible characters, as UTF-8 bytes (bash 3.2 has no \u): combining grapheme
# joiner, Khmer inherent vowels, Mongolian free variation selectors, blank braille.
hidden_chars() {
  printf '%s\n' '\315\217' '\341\236\264' '\341\236\265' '\341\240\213' '\341\240\214' '\341\240\215' '\342\240\200'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the record names who chose it, never with an invisible character inside the name" {
  local esc
  while IFS= read -r esc; do
    TARGET="${BATS_TEST_TMPDIR}/t-$(printf '%s' "$esc" | tr -d '\\')"
    mk_target "$(printf "Ola${esc}Operator")"
    rec set-rung --repo "$TARGET" --rung ungated
    [ "$status" -eq 0 ] || { echo "name with $esc: status $status: $output" >&2; return 1; }
    [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ] || { echo "name with $esc was recorded as: $(jq -r '.governance.chosen_by' "$(rec_file)")" >&2; return 1; }
  done < <(hidden_chars)
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a name of nothing but invisible characters names nobody, so nothing is recorded" {
  local esc
  while IFS= read -r esc; do
    TARGET="${BATS_TEST_TMPDIR}/n-$(printf '%s' "$esc" | tr -d '\\')"
    mk_target "$(printf "${esc}")"
    rec set-rung --repo "$TARGET" --rung ungated
    [ "$status" -eq 1 ] || { echo "name of only $esc: status $status: $output" >&2; return 1; }
    grep -q 'no git user.name' <<<"$output" || { echo "name of only $esc: $output" >&2; return 1; }
    [ ! -e "$(rec_file)" ]
  done < <(hidden_chars)
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a record whose chosen_by hides such a character is not a valid record" {
  local esc name
  while IFS= read -r esc; do
    name="$(printf "Ola${esc}Operator")"
    TARGET="${BATS_TEST_TMPDIR}/v-$(printf '%s' "$esc" | tr -d '\\')"
    mk_target
    mkdir -p "$TARGET/.claude"
    jq -n --arg n "$name" '{schema:"onboarding/v1",harness_release:"v1",legacy:[],governance:{rung:"adopting",chosen_by:$n,chosen_at:"2026-01-02T03:04:05Z"}}' >"$(rec_file)"
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "record hiding $esc: validate status $status: $output" >&2; return 1; }
    grep -qF 'chosen_by' <<<"$output"
  done < <(hidden_chars)
}

# @verifies REQ-379
@test "REQ-379: External content cannot redirect the agent - an untrusted value is shown as data, with no invisible character carried into the diagnostic" {
  local esc
  while IFS= read -r esc; do
    TARGET="${BATS_TEST_TMPDIR}/d-$(printf '%s' "$esc" | tr -d '\\')"
    mk_target
    rec set-rung --repo "$TARGET" --rung "$(printf "la${esc}x")"
    [ "$status" -eq 1 ]
    grep -q 'not a rung' <<<"$output"
    ! printf '%s' "$output" | LC_ALL=C grep -qF "$(printf "${esc}")" || { echo "diagnostic carries $esc: $output" >&2; return 1; }
  done < <(hidden_chars)
}

# ---------------------------------------------------------------------------
# AB#1069 — ONE reviewable list of invisible characters. record.sh no longer
# keeps its own: it includes the harness's code-point module
# (scripts/feedback/text.jq), and these tests enumerate the same fixed range
# list tests/harness/feedback-port.bats checks that module against.
# ---------------------------------------------------------------------------

FEEDBACK_BATS="${REPO_ROOT}/tests/harness/feedback-port.bats"

# hidden_ranges — the "lo-hi" (hex) ranges of the Default_Ignorable_Code_Point
# row and of the blank-symbol row of feedback-port.bats's fixed Unicode 16
# list: every code point there renders as nothing. The reviewers' reproductions
# (U+FE00-FE0D, U+E0100-E01EF, U+E0080-E00FF, U+E01F0-E0FFF, U+FFF0-FFF8,
# U+034F, U+17B4/17B5, U+180B-180F, U+2800) are inside it.
hidden_ranges() {
  awk "/^UNICODE16_SANITIZED='/{f=1;next} f&&/^'/{exit} f" "$FEEDBACK_BATS" \
    | awk '$1 == "DI" || $1 == "blank" { for (i = 2; i <= NF; i++) print $i }'
}

# hidden_ranges_json — the same, as a JSON array of [lo, hi] pairs.
hidden_ranges_json() {
  local r lo hi out=""
  for r in $(hidden_ranges); do
    lo="${r%-*}"
    hi="${r#*-}"
    out="${out}[$((16#$lo)),$((16#$hi))],"
  done
  printf '[%s]' "${out%,}"
}

# DEFERRED: AB#1082 (R6 test-name-overclaim)
# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - every code point of the harness's invisible list is refused in chosen_by and stripped from the chosen name, the list read from the feedback port's fixed ranges" {
  local defs result
  defs="$(awk "/^JQ_DEFS='/{f=1} f{print} f&&/;'\$/{exit}" "$RECORD_SH")"
  [ -n "$defs" ]
  eval "$defs"
  result="$(cd "$FEEDBACK_DIR" && HOME="$FEEDBACK_DIR" jq -nc --argjson r "$(hidden_ranges_json)" "$JQ_DEFS"'
    ([$r[] | range(.[0]; .[1] + 1)] | unique) as $cps
    | {n: ($cps | length),
       accepted: [$cps[] | select(("Ola " + ([.] | implode) + "x") | rec_plain)][0:20],
       accepted_alone: [$cps[] | select(([.] | implode) | rec_plain)][0:20],
       kept: [$cps[] | ("Ola" + ([.] | implode) + "Operator") as $n
                      | select(($n | rec_chooser) != "OlaOperator" or (($n | rec_chooser) | rec_plain | not))][0:20],
       after_space: [$cps[] | select(("Ola " + ([.] | implode) + "x" | rec_chooser) != "Ola x")][0:20],
       named: [$cps[] | select(([.] | implode) | rec_chooser != "")][0:20],
       shown: [$cps[] | select(("la" + ([.] | implode) + "x" | rec_clean | explode | any(.[]; . == 847 or (. >= 65024 and . <= 65039) or . >= 917504)))][0:20]}')"
  [ "$(jq -r .n <<<"$result")" -gt 4000 ] || { echo "too few code points: $result" >&2; return 1; }
  [ "$(jq -c .accepted <<<"$result")" = "[]" ] || { echo "validator accepts: $result" >&2; return 1; }
  [ "$(jq -c .accepted_alone <<<"$result")" = "[]" ] || { echo "validator accepts alone: $result" >&2; return 1; }
  [ "$(jq -c .kept <<<"$result")" = "[]" ] || { echo "chooser keeps: $result" >&2; return 1; }
  [ "$(jq -c .after_space <<<"$result")" = "[]" ] || { echo "chooser keeps after a space: $result" >&2; return 1; }
  [ "$(jq -c .named <<<"$result")" = "[]" ] || { echo "chooser names nobody by: $result" >&2; return 1; }
  [ "$(jq -c .shown <<<"$result")" = "[]" ] || { echo "diagnostic keeps: $result" >&2; return 1; }
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the first and last code point of every range of the invisible list is refused by validate and stripped by set-rung, end to end" {
  local r lo hi hex ch want
  for r in $(hidden_ranges); do
    lo="${r%-*}"
    hi="${r#*-}"
    for hex in "$lo" "$hi"; do
      ch="$(cp_utf8 "$hex")"
      TARGET="${BATS_TEST_TMPDIR}/e-$hex"
      mk_target
      record_hiding "Ola ${ch}x"
      rec validate --repo "$TARGET"
      [ "$status" -eq 1 ] || { echo "U+$hex: validate status $status: $output" >&2; return 1; }
      grep -qF 'chosen_by' <<<"$output"
      rm -f "$(rec_file)"
      git -C "$TARGET" config user.name "Ola${ch}Operator"
      rec set-rung --repo "$TARGET" --rung ungated
      [ "$status" -eq 0 ] || { echo "U+$hex: set-rung status $status: $output" >&2; return 1; }
      # no exception, the presentation selectors U+FE0E/FE0F included: the chooser drops them
      want="OlaOperator"
      [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "$want" ] || { echo "U+$hex recorded as $(jq -r '.governance.chosen_by' "$(rec_file)")" >&2; return 1; }
    done
  done
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - 64 hidden variation selectors after a name do not travel into the record, and a record holding them is refused" {
  local tail name
  tail="$(jq -nj '[range(917760; 917824)] | implode')"
  [ "$(printf '%s' "$tail" | jq -Rrs 'explode | length')" -eq 64 ]
  name="Ola${tail}"
  mk_target
  record_hiding "$name"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'chosen_by' <<<"$output"
  rm -f "$(rec_file)"
  git -C "$TARGET" config user.name "$name"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "Ola" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a user.name made only of U+2800 (with spaces) names nobody, and validate refuses it too" {
  local braille
  braille="$(cp_utf8 2800)"
  mk_target "${braille}${braille} ${braille}"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$(rec_file)" ]
  record_hiding "$braille"
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  grep -qF 'chosen_by' <<<"$output"
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a record with an emoji and U+FE0F stays valid, a selector at the start, doubled, after a space or after a hidden character is refused, and the chooser records the emoji without its selector" {
  local heart vs15 vs16 n
  heart="$(cp_utf8 2764)"
  vs15="$(cp_utf8 FE0E)"
  vs16="$(cp_utf8 FE0F)"
  mk_target
  for n in "A. Operator ${heart}${vs16}" "A. Operator ${heart}${vs15}" "${heart}${vs16}"; do
    record_hiding "$n"
    rec validate --repo "$TARGET"
    [ "$status" -eq 0 ] || { echo "refused '$n': $output" >&2; return 1; }
  done
  for n in "${vs16}Ola" "${vs15}Ola" "Ola ${vs16}" "Ola${vs16}${vs16}" "Ola${vs16}${vs15}" "Ola$(cp_utf8 200B)${vs16}" "Ola$(cp_utf8 2800)${vs16}"; do
    record_hiding "$n"
    rec validate --repo "$TARGET"
    [ "$status" -eq 1 ] || { echo "accepted '$n': $output" >&2; return 1; }
  done
  # the chosen name itself: the emoji is recorded without its presentation selector
  rm -f "$(rec_file)"
  git -C "$TARGET" config user.name "A. Operator ${heart}${vs16}"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "A. Operator ${heart}" ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
}

@test "hardening (supporting, proves no scenario): a text.jq in the working directory cannot replace the harness's invisible list, and a relative --file still validates" {
  local decoy="${BATS_TEST_TMPDIR}/decoy" shy
  shy="$(cp_utf8 034F)"
  mkdir -p "$decoy"
  printf '%s\n' 'def fb_invisible_cp: false;' 'def fb_space_cp: false;' 'def fb_removed_cp: false;' 'def fb_forbidden_cp: false;' \
    'def fb_trim_cps($set): .;' >"$decoy/text.jq"
  mk_target "Ola${shy}Operator"
  run bash -c 'cd "$1" && bash "$2" set-rung --repo "$3" --rung ungated' _ "$decoy" "$RECORD_SH" "$TARGET"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ]
  # a relative --file is read from where it was given, not from the module's directory
  run bash -c 'cd "$1" && bash "$2" validate --file .claude/onboarding.json' _ "$TARGET" "$RECORD_SH"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): record.sh keeps no invisible character list of its own, and carries none of the retired deferrals" {
  local defs
  defs="$(awk "/^JQ_DEFS='/{f=1} f{print} f&&/;'\$/{exit}" "$RECORD_SH")"
  [ -n "$defs" ]
  # no raw character, no \u escape: the list is the module's, by code point
  if printf '%s\n' "$defs" | LC_ALL=C grep -q '[^ -~]'; then false; fi
  if printf '%s\n' "$defs" | grep -qE '\\u[0-9a-fA-F]{4}|unsafe_re|vs_re|ws_re'; then false; fi
  grep -qF 'include "text" {search: "./"};' <<<"$defs"
  if grep -qE 'DEFERRED: AB#1055 \((R26|SR-20|SR-22/CR-29/R33|R39)' "$RECORD_SH"; then false; fi
}
