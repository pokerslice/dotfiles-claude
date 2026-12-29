#!/usr/bin/env bats
#
# Hardening of check and set-rung: the floor gate.json sets, the paths and
# the lock, the chosen_by name, the legacy list (supporting, proves no
# scenario).
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# Hardening — supporting tests, prove no scenario.
# ---------------------------------------------------------------------------

@test "hardening (supporting, proves no scenario): set-rung never edits gate.json itself" {
  mk_target
  put_gate '{"governance":"governed","protected":["src/**"]}'
  local before; before="$(cksum <"$TARGET/.claude/gate.json")"
  choose governed
  [ "$status" -eq 0 ]
  rung_is governed
  [ "$(cksum <"$TARGET/.claude/gate.json")" = "$before" ]
}

@test "hardening (supporting, proves no scenario): a rung outside the vocabulary is refused and writes nothing" {
  mk_target
  rec set-rung --repo "$TARGET" --rung lax
  [ "$status" -eq 1 ]
  grep -q 'not a rung' <<<"$output"
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  rec check --repo "$TARGET" --rung lax
  [ "$status" -eq 1 ]
  choose ungated
  [ "$status" -eq 0 ]
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung "R3"
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): the record never runs ahead of the declaration — set-rung refuses a rung gate.json does not declare yet" {
  mk_target
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'declare the posture first' <<<"$output"
  [ ! -e "$(rec_file)" ]
  [ ! -d "$TARGET/.claude" ]
  put_gate '{"governance":"adopting","protected":["src/**"]}'
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  grep -q "declares 'adopting', not 'governed'" <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): an explicit governance profile in gate.json sets the floor; at or above it check passes and set-rung waits for the declaration" {
  mk_target
  put_gate '{"governance":"governed","protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$(rec_file)" ]
  choose governed
  [ "$status" -eq 0 ]
  rung_is governed
  # A rung still to be declared will be protected: check wants the marker.
  rec check --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  grep -q 'set-rung would be refused' <<<"$output"
  mark
  rec check --repo "$TARGET" --rung regulated
  [ "$status" -eq 0 ]
  rec set-rung --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  rung_is governed
}

@test "hardening (supporting, proves no scenario): a gated gate.json without a governance key enforces its default — a rung below it is refused, naming the effective rung" {
  mk_target
  put_gate '{"protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec show --repo "$TARGET"
  [ "$(jq -c '.posture | [.declared_rung, .effective_rung, .effective_level, .source]' <<<"$output")" = '[null,"regulated","R3","default-most-governed"]' ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -qF "effective 'regulated' (R3, by default) -> chosen 'adopting' (R1)" <<<"$output"
  grep -q 'Demotion and promotion' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ "$(snapshot)" = "$before" ]
  mark
  rec check --repo "$TARGET" --rung regulated
  [ "$status" -eq 0 ]
  # Once a reviewed work item has declared the lower profile, it is recorded
  # like any other rung.
  put_gate '{"governance":"adopting","protected":["src/**"]}'
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a gate.json the resolver cannot read refuses even the recorded rung, and names the resolver command in full" {
  mk_target
  put_record adopting
  printf '%s' '{not json' >"$TARGET/.claude/gate.json"
  local before resolver; before="$(snapshot)"
  resolver="$(cd "$REPO_ROOT" && pwd -P)/scripts/governance-profile.sh"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -qF "bash $resolver --repo" <<<"$output"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  [ "$(snapshot)" = "$before" ]
}

@test "hardening (supporting, proves no scenario): once a committed gate.json protects the record, rewriting it needs the work-item marker" {
  mk_target
  onboard adopting                    # under the onboarding's marker, removed again
  [ "$status" -eq 0 ]
  commit_all
  declare_posture governed            # the tracked promotion's declaration
  local before; before="$(cksum <"$(rec_file)")"
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  grep -q 'no work-item context' <<<"$output"
  [ "$(cksum <"$(rec_file)")" = "$before" ]
  # A marker that is a symlink, or names no work item, is no marker.
  printf '%s' '{"id":"AB#1"}' >"${BATS_TEST_TMPDIR}/m.json"
  ln -s "${BATS_TEST_TMPDIR}/m.json" "$TARGET/.claude/wi-context.json"
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  rm "$TARGET/.claude/wi-context.json"
  printf '%s' '{"title":"x"}' >"$TARGET/.claude/wi-context.json"
  rec set-rung --repo "$TARGET" --rung governed
  [ "$status" -eq 1 ]
  [ "$(cksum <"$(rec_file)")" = "$before" ]
  mark
  choose governed
  [ "$status" -eq 0 ]
  rung_is governed
}

@test "hardening (supporting, proves no scenario): the first record of an already-committed protecting gate.json needs the marker; a gate.json that does not protect the record does not" {
  mk_target
  declare_posture adopting
  commit_all
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  TARGET="${BATS_TEST_TMPDIR}/target-unprotected"
  mk_target
  put_gate '{"governance":"adopting","protected":["src/**",".claude/gate.json"]}'
  commit_all
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a symlinked .claude is refused — nothing is read or written through it" {
  mk_target
  mkdir -p "${BATS_TEST_TMPDIR}/outside"
  ln -s ../outside "$TARGET/.claude"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'symlink' <<<"$output"
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  rec show --repo "$TARGET"
  [ "$status" -eq 1 ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 1 ]
  [ -z "$(ls -A "${BATS_TEST_TMPDIR}/outside")" ]
}

@test "hardening (supporting, proves no scenario): --repo must be the git toplevel; a symlink to the toplevel is followed to it" {
  mk_target
  mkdir -p "$TARGET/sub"
  rec show --repo "$TARGET/sub"
  [ "$status" -eq 1 ]
  grep -q 'toplevel' <<<"$output"
  rec set-rung --repo "$TARGET/sub" --rung ungated
  [ "$status" -eq 1 ]
  [ ! -e "$TARGET/sub/.claude" ]
  mkdir -p "${BATS_TEST_TMPDIR}/plain"
  rec show --repo "${BATS_TEST_TMPDIR}/plain"
  [ "$status" -eq 1 ]
  ln -s "$TARGET" "${BATS_TEST_TMPDIR}/link"
  rec set-rung --repo "${BATS_TEST_TMPDIR}/link" --rung ungated
  [ "$status" -eq 0 ]
  [ -f "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): the record is written beside itself and renamed — an unborn repository needs no TMPDIR, a committed one is refused without it; no temporary file or lock left behind" {
  mk_target
  TMPDIR="${BATS_TEST_TMPDIR}/no-such-dir" choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
  [ "$(ls -A "$TARGET/.claude")" = "onboarding.json" ]
  # With a commit, the committed versions are read into a scratch directory:
  # without a TMPDIR to make it in, nothing is judged and nothing written.
  TARGET="${BATS_TEST_TMPDIR}/t-committed"
  mk_target
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init
  TMPDIR="${BATS_TEST_TMPDIR}/no-such-dir" choose ungated
  [ "$status" -eq 1 ]
  grep -q 'cannot create a scratch directory' <<<"$output"
  [ ! -e "$TARGET/.claude" ]
}

@test "hardening (supporting, proves no scenario): a held lock refuses the write and writes nothing; a refused choice releases the lock" {
  mk_target
  # Held by a live process (this test's own): the lock names a PID that is
  # running, so it is held however long the run takes to reach it. An EMPTY
  # lock directory is only "held" for LOCK_EMPTY_STALE_SECONDS and then broken
  # as a holder killed before it wrote its PID — a race against the machine's
  # load, not a held lock.
  mkdir -p "$TARGET/.claude/.onboarding.json.lock"
  printf '%s\n' "$$" >"$TARGET/.claude/.onboarding.json.lock/pid"
  ONBOARD_RECORD_LOCK_TRIES=2 rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'another onboarding holds' <<<"$output"
  [ ! -e "$(rec_file)" ]
  [ -d "$TARGET/.claude/.onboarding.json.lock" ]
  [ "$(cat "$TARGET/.claude/.onboarding.json.lock/pid")" = "$$" ]
  rm -rf "$TARGET/.claude/.onboarding.json.lock"
  put_record governed
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  [ ! -e "$TARGET/.claude/.onboarding.json.lock" ]
}

@test "hardening (supporting, proves no scenario): a repo with no git user.name is refused and nothing is written" {
  mk_target ""
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  [ ! -d "$TARGET/.claude" ]
}

@test "hardening (supporting, proves no scenario): chosen_by is the target repo's user.name, not a global one" {
  printf '[user]\n\tname = Wrong Person\n' >"${BATS_TEST_TMPDIR}/global.gitconfig"
  export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/global.gitconfig"
  mk_target "Target Person"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "Target Person" ]
}

@test "hardening (supporting, proves no scenario): a user.name carrying control, C1 or bidirectional characters is recorded without them" {
  mk_target ""
  git -C "$TARGET" config user.name "$(printf 'Ola\r\342\200\256Op\302\233erator')"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "OlaOperator" ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
}

@test "hardening (supporting, proves no scenario): a long user.name is cut by character, never through a multi-byte one" {
  local name i
  name=""; for i in $(seq 127); do name="${name}x"; done
  mk_target "$(printf '%s\303\266zz' "$name")"
  LC_ALL=C rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "$(printf '%s\303\266' "$name")" ]
  [ "$(jq -r '.governance.chosen_by | length' "$(rec_file)")" -eq 128 ]
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
}

@test "hardening (supporting, proves no scenario): an untrusted value in a diagnostic loses its bidirectional and C1 characters" {
  mk_target
  rec set-rung --repo "$TARGET" --rung "$(printf 'la\342\200\256x\302\233y')"
  [ "$status" -eq 1 ]
  grep -q 'not a rung' <<<"$output"
  # `! cmd` alone never fails a bats test (errexit ignores it); `|| false` does.
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$(printf '\342\200\256')" || false
  ! printf '%s' "$output" | LC_ALL=C grep -qF "$(printf '\302\233')" || false
}

@test "hardening (supporting, proves no scenario): a new record carries an empty legacy list, the harness release and only the four known keys" {
  mk_target
  choose ungated
  [ "$(jq -c '.legacy' "$(rec_file)")" = "[]" ]
  [[ "$(jq -r '.harness_release' "$(rec_file)")" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$ ]]
  [ "$(jq -S -c 'keys' "$(rec_file)")" = '["governance","harness_release","legacy","schema"]' ]
  [ "$(jq -S -c '.governance | keys' "$(rec_file)")" = '["chosen_at","chosen_by","rung"]' ]
}

# (AB#1037, SR-31) A release in the store has no .git of its own. fx_outer: the
# harness copy at $FX is moved into a tagged repository that encloses it. Its
# edit gate and evidence log are stubs that say yes: these tests judge only the
# release a record names (the gate and the log have their own tests in
# req-1034-edit-gate.bats), so they also run where a sandbox forbids the log.
fx_outer() {
  OUTER="${BATS_TEST_TMPDIR}/outer"
  fx_commit "$OUTER" enclosing-tag
  obr_fixture
  printf 'echo "VERDICT: allow not-protected" >&2\n' >"$FX/home/hooks/gate-tracked-edit.sh"
  printf 'hook_log_event_checked() { return 0; }\n' >"$FX/home/hooks/lib.sh"
  mv "$FX" "$OUTER/release"
  FX="$OUTER/release"
}

# fx_commit REPO TAG — a repository at REPO with one empty commit, tagged TAG.
fx_commit() {
  mkdir -p "$1"
  git -C "$1" init -q
  git -C "$1" -c user.email=t@example.invalid -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m "$2"
  git -C "$1" -c tag.gpgsign=false tag "$2"
}

# installer_const NAME — a constant of scripts/install.sh, the manifest's writer.
installer_const() { sed -n "s/^$1='\(.*\)'\$/\1/p" "${REPO_ROOT}/scripts/install.sh"; }

# fx_manifest SCHEMA TAG COMMIT — a release manifest of that content.
fx_manifest() { jq -n --arg s "$1" --arg t "$2" --arg c "$3" '{schema: $s, tag: $t, commit: $c, tree: "t", files: [], links: []}'; }

# fx_release_is VALUE — a record made now by the harness copy names that release.
fx_release_is() {
  rm -f "$(rec_file)"
  fx_rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(jq -r '.harness_release' "$(rec_file)")" = "$1" ] \
    || { echo "want '$1', got: $(jq -c '.harness_release' "$(rec_file)")" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a harness release inside an enclosing tagged repository records its own manifest's tag" {
  local name schema sha=0123456789abcdef0123456789abcdef01234567
  name="$(installer_const RELEASE_MANIFEST)"; schema="$(installer_const RELEASE_SCHEMA)"
  [ -n "$name" ]; [ -n "$schema" ]
  mk_target
  fx_outer
  fx_manifest "$schema" v9.8.7 "$sha" >"$FX/$name"
  # with a ~/.jq that replaces what the read relies on
  printf 'def test($re): true;\ndef error($m): "hijacked";\n' >"$HOME/.jq"
  fx_release_is v9.8.7
}

@test "hardening (supporting, proves no scenario): a harness release whose manifest is missing, linked, unreadable or malformed records unknown, never the enclosing repository's tag" {
  local name schema sha=0123456789abcdef0123456789abcdef01234567 m bad good="${BATS_TEST_TMPDIR}/good.json"
  name="$(installer_const RELEASE_MANIFEST)"; schema="$(installer_const RELEASE_SCHEMA)"
  [ -n "$name" ]; [ -n "$schema" ]
  mk_target
  fx_outer
  m="$FX/$name"
  [ "$(git -C "$FX" describe --tags --always)" = enclosing-tag ]   # what git would say
  fx_release_is unknown
  fx_manifest "$schema" v9.8.7 "$sha" >"$good"
  ln -s "$good" "$m"
  fx_release_is unknown
  rm -f "$m"
  if [ "$(id -u)" -ne 0 ]; then   # root reads a file of any mode
    cp "$good" "$m"; chmod 000 "$m"
    fx_release_is unknown
    rm -f "$m"
  fi
  for bad in '' '{not json' '[]' \
             "$(fx_manifest other/v1 v9.8.7 "$sha")" \
             "$(fx_manifest "$schema" $'v9.8.7\n' "$sha")" \
             "$(fx_manifest "$schema" -v9.8.7 "$sha")" \
             "$(fx_manifest "$schema" v9.8.7 abc)" \
             "$(cat "$good" "$good")"; do
    printf '%s' "$bad" >"$m"
    fx_release_is unknown || { echo "with the manifest: $bad" >&2; return 1; }
  done
  # The control: the good manifest is read.
  cp "$good" "$m"
  fx_release_is v9.8.7
}

@test "hardening (supporting, proves no scenario): a clone and a worktree of the harness still record git's answer, whatever a manifest beside it says; a broken .git records unknown, never the enclosing repository's tag" {
  local name schema wt
  name="$(installer_const RELEASE_MANIFEST)"; schema="$(installer_const RELEASE_SCHEMA)"
  [ -n "$name" ]; [ -n "$schema" ]
  mk_target
  fx_outer
  fx_manifest "$schema" v9.8.7 0123456789abcdef0123456789abcdef01234567 >"$FX/$name"
  fx_commit "$FX" v1.2.3
  fx_release_is v1.2.3
  # the same copy, its .git a worktree's file
  wt="$OUTER/wt"
  git -C "$FX" worktree add -q --detach "$wt"
  cp -R "$FX/scripts" "$FX/home" "$FX/templates" "$FX/$name" "$wt/"
  [ -f "$wt/.git" ]
  mv "$FX" "$OUTER/clone"
  git -C "$OUTER/clone" worktree repair "$wt" >/dev/null 2>&1
  FX="$wt"
  fx_release_is v1.2.3
  # git skips a .git directory that is no repository and searches on upwards.
  rm -f "$wt/.git"; mkdir "$wt/.git"
  [ "$(git -C "$wt" describe --tags --always)" = enclosing-tag ]
  fx_release_is unknown
}

@test "hardening (supporting, proves no scenario): a changed rung keeps the legacy list it found" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[{"a":1}]}' >"$(rec_file)"
  choose ungated
  [ "$status" -eq 0 ]
  [ "$(jq -c '.legacy' "$(rec_file)")" = '[{"a":1}]' ]
}

@test "hardening (supporting, proves no scenario): an undecided record (no governance key) is reported undecided and may be chosen into" {
  mk_target
  mkdir -p "$TARGET/.claude"
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]}' >"$(rec_file)"
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  [ "$(jq -r '.present' <<<"$output")" = "true" ]
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): validate judges several files in one run and names only the refused one" {
  mk_target
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]}' >"${BATS_TEST_TMPDIR}/good.json"
  printf '%s' '{"schema":"onboarding/v0","harness_release":"v1","legacy":[]}' >"${BATS_TEST_TMPDIR}/bad.json"
  ln -s "${BATS_TEST_TMPDIR}/good.json" "${BATS_TEST_TMPDIR}/link.json"
  rec validate --file "${BATS_TEST_TMPDIR}/good.json" --file "${BATS_TEST_TMPDIR}/bad.json" --file "${BATS_TEST_TMPDIR}/link.json"
  [ "$status" -eq 1 ]
  [ "$(grep -c '^onboard-record:' <<<"$output")" -eq 2 ]
  grep -qF "onboard-record: ${BATS_TEST_TMPDIR}/bad.json does not declare schema" <<<"$output"
  grep -qF "onboard-record: ${BATS_TEST_TMPDIR}/link.json is a symlink" <<<"$output"
  ! grep -qF "good.json" <<<"$output" || false
  rec validate --file "${BATS_TEST_TMPDIR}/good.json"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "hardening (supporting, proves no scenario): protects judges a gate.json with the edit gate's matcher" {
  rec protects --gate-file "$TEMPLATE"
  [ "$status" -eq 0 ]
  printf '%s' '{"protected":["src/**",".claude/gate.json"]}' >"${BATS_TEST_TMPDIR}/g1.json"
  rec protects --gate-file "${BATS_TEST_TMPDIR}/g1.json"
  [ "$status" -eq 1 ]
  grep -q 'declares no protected pattern' <<<"$output"
  printf '%s' '{"protected":[".claude/**"]}' >"${BATS_TEST_TMPDIR}/g2.json"
  rec protects --gate-file "${BATS_TEST_TMPDIR}/g2.json"
  [ "$status" -eq 0 ]
  printf '%s' '{"protected":[".CLAUDE/Onboarding.JSON"]}' >"${BATS_TEST_TMPDIR}/g3.json"
  rec protects --gate-file "${BATS_TEST_TMPDIR}/g3.json"
  [ "$status" -eq 0 ]
  printf '%s' '{"protected":"x"}' >"${BATS_TEST_TMPDIR}/g4.json"
  rec protects --gate-file "${BATS_TEST_TMPDIR}/g4.json"
  [ "$status" -eq 1 ]
  grep -q 'cannot judge' <<<"$output"
}
