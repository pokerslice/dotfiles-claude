#!/usr/bin/env bats
#
# The /harness-feedback skill (AB#655, towards REQ-652): the show-before-send
# gate (home/skills/harness-feedback/consent.sh) over the feedback port, and the
# upstream-routing clause of /retro.
#
# What the port already proves is NOT repeated here (tests/harness/feedback-port.bats:
# the token binds bytes and destination, schema, sanitization, redaction, the
# bundle fallback). This file proves what the skill adds: a send is bound to a
# preview the Reporter was shown, a declined preview never reaches a transport,
# and the skill never opts the origin in on the Reporter's behalf.
#
# Offline and credential-free: `gh` is a stub on PATH that logs every call;
# bundles, pending previews and the origin salt live under $BATS_TEST_TMPDIR.
# Tests that need a reachable intake run a scratch copy of the harness
# (scripts/feedback + this skill) with the intake constant set, the reviewed
# one-line change AB#761 makes.
#
# WHAT MAKES THIS NON-VACUOUS: each enforcement test has a falsification twin that
# removes exactly the mechanism under test in a scratch copy (a `# falsify:<class>`
# line deleted, or the origin default flipped) and shows the same scenario then
# reaches the transport, or carries an origin.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  CONSENT="${REPO_ROOT}/home/skills/harness-feedback/consent.sh"
  SKILL="${REPO_ROOT}/home/skills/harness-feedback/SKILL.md"
  RETRO="${REPO_ROOT}/home/skills/retro/SKILL.md"
  T="$BATS_TEST_TMPDIR"

  unset FEEDBACK_CONFIG FEEDBACK_DRY_RUN FEEDBACK_TRANSPORT \
        GH_HOST GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN \
        GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
  export FEEDBACK_BUNDLE_DIR="${T}/outbox"
  export FEEDBACK_STATE_DIR="${T}/state"

  mkdir -p "${T}/work"
  cd "${T}/work" || return 1

  mkdir -p "${T}/bin"
  export GH_LOG="${T}/gh.log" GH_STUB_BODY="${T}/gh-body.txt"
  : >"$GH_LOG"
  cat >"${T}/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf 'ARGV: %s\n' "$*" >>"$GH_LOG"
case "${1:-} ${2:-}" in
  "auth status") [ "${GH_STUB_AUTH:-ok}" = "ok" ] && exit 0; exit 1 ;;
  "issue create") cat >"$GH_STUB_BODY"; echo "https://github.com/acme/harness/issues/7"; exit 0 ;;
esac
exit 99
STUB
  chmod +x "${T}/bin/gh"
  export PATH="${T}/bin:${PATH}"
}

# --- helpers -----------------------------------------------------------------

# scratch_harness — a copy of the port and this skill, laid out as the harness
# is, with the github-issues intake pinned. Sets CONSENT and H to it. Fails
# loudly if the intake constant line is not found.
scratch_harness() {
  H="${T}/harness"
  mkdir -p "${H}/scripts" "${H}/home/skills"
  cp -R "${REPO_ROOT}/scripts/feedback" "${H}/scripts/feedback"
  cp -R "${REPO_ROOT}/home/skills/harness-feedback" "${H}/home/skills/harness-feedback"
  sed 's|^FEEDBACK_INTAKE_GITHUB_REPO=""$|FEEDBACK_INTAKE_GITHUB_REPO="acme/harness"|' \
    "${REPO_ROOT}/scripts/feedback/github-issues.sh" >"${H}/scripts/feedback/github-issues.sh"
  if cmp -s "${REPO_ROOT}/scripts/feedback/github-issues.sh" "${H}/scripts/feedback/github-issues.sh"; then
    echo "scratch_harness: no empty FEEDBACK_INTAKE_GITHUB_REPO constant to pin" >&2
    return 1
  fi
  CONSENT="${H}/home/skills/harness-feedback/consent.sh"
}

# remote_transport — select github-issues through feedback.env.
remote_transport() {
  printf 'FEEDBACK_TRANSPORT=github-issues\n' >"${T}/feedback.env"
  export FEEDBACK_CONFIG="${T}/feedback.env"
}

# drop_guard <file> <class> — delete the one `# falsify:<class>` line of <file>
# (a scratch copy). Fails loudly unless exactly one line went.
drop_guard() {
  local before after
  before="$(wc -l <"$1")"
  grep -v "# falsify:$2\$" "$1" >"$1.mut"
  mv "$1.mut" "$1"
  after="$(wc -l <"$1")"
  [ $((before - after)) -eq 1 ] || { echo "drop_guard: '# falsify:$2' is not exactly one line of $1" >&2; return 1; }
}

# show_ok <text> [show args] — show a report; sets ID, VIEW and REC.
show_ok() {
  local text="$1"
  shift
  run --separate-stderr bash "$CONSENT" show --class bug --skill drain --phase publish "$@" <<<"$text"
  [ "$status" -eq 0 ]
  VIEW="$output"
  ID="$(sed -n 's/^=== Harness feedback preview \([0-9a-f]\{16\}\): NOTHING HAS BEEN SENT ===$/\1/p' <<<"$VIEW")"
  [ "${#ID}" -eq 16 ]
  REC="${FEEDBACK_STATE_DIR}/pending/${ID}"
  [ -f "${REC}/report.json" ]
}

gh_calls() { grep -c '^ARGV:' "$GH_LOG" || true; }
gh_create_calls() { grep -c '^ARGV: issue create' "$GH_LOG" || true; }
bundle_count() {
  find "$FEEDBACK_BUNDLE_DIR" -type f -name 'harness-feedback-*.md' 2>/dev/null | wc -l | tr -d ' '
}
pending_count() {
  find "${FEEDBACK_STATE_DIR}/pending" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '
}

# A git repo with an origin remote, so an origin COULD be derived.
with_origin_remote() {
  git -C "${T}/work" init -q
  git -C "${T}/work" remote add origin https://github.com/acme/app.git
}

# --- show: the Reporter sees the exact payload, and nothing moves -------------

# @verifies REQ-652: nothing is sent without the Reporter seeing it.
@test "REQ-652: show calls no transport and shows the exact title and body the port would send, never the token" {
  scratch_harness
  remote_transport
  show_ok "The publish step lost the PR link."
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
  [[ "$VIEW" == *"Destination: github-issues github.com/acme/harness"* ]] || false
  [[ "$VIEW" == *"filed on the harness's public intake, as your own gh login"* ]] || false
  # The body in the view is byte-for-byte the body the port rendered for this payload.
  shown_body="$(awk '/^--- Body \(exactly what will be sent\) ---$/ { f = 1; next } /^=== End of preview / { f = 0 } f' <<<"$VIEW")"
  [ "$shown_body" = "$(jq -r .body "${REC}/preview.json")" ]
  shown_title="$(awk '/^--- Title ---$/ { getline; print; exit }' <<<"$VIEW")"
  [ "$shown_title" = "$(jq -r .title "${REC}/preview.json")" ]
  token="$(jq -r .approval "${REC}/preview.json")"
  [ "${#token}" -eq 64 ]
  [[ "$VIEW" != *"$token"* ]] || false
  [[ "$stderr" != *"$token"* ]] || false
}

@test "REQ-652: show shows the port's redaction note, so the Reporter sees the text changed" {
  show_ok "my token is $(printf 'ghp_%s' "$(printf 'Ab3%.0s' $(seq 1 12))") oops"
  [[ "$VIEW" == *"NOTE: text resembling a credential was replaced"* ]] || false
  [[ "$VIEW" == *"[redacted:"* ]] || false
}

@test "REQ-652: show takes the text on stdin only, and a failed preview leaves nothing pending" {
  run bash "$CONSENT" show --class bug --skill drain --phase publish --text "on argv"
  [ "$status" -eq 64 ]
  run bash "$CONSENT" show --class nonsense --skill drain --phase publish <<<"text"
  [ "$status" -eq 64 ]
  [ "$(pending_count)" -eq 0 ]
}

# --- decline: zero transport calls --------------------------------------------

# @verifies REQ-652: a payload declined at preview makes zero transport calls.
@test "REQ-652: a declined preview makes zero transport calls and can never be sent afterwards" {
  scratch_harness
  remote_transport
  show_ok "Declined report."
  run bash "$CONSENT" decline "$ID"
  [ "$status" -eq 0 ]
  [ ! -e "$REC" ]
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"no shown preview"* ]] || false
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
}

@test "REQ-652: falsification: without the decline discarding the preview, the declined report IS sent" {
  scratch_harness
  remote_transport
  drop_guard "$CONSENT" decline-discards
  show_ok "Declined report."
  run bash "$CONSENT" decline "$ID"
  [ "$status" -eq 0 ]
  run bash "$CONSENT" send "$ID"
  [ "$status" -eq 0 ]
  [ "$(gh_create_calls)" -eq 1 ]
}

# --- send: only the shown preview, with its own token -------------------------

# @verifies REQ-652: a report reaches the maintainer through the declared transport.
@test "REQ-652: an approved preview is filed through the declared transport with the class and harness version, once" {
  scratch_harness
  remote_transport
  show_ok "Approved report."
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 0 ]
  [ "$(jq -r .outcome <<<"$output")" = "filed" ]
  [ "$(gh_create_calls)" -eq 1 ]
  [ ! -e "$REC" ]
  grep -q '"class":"bug"' "$GH_STUB_BODY"
  grep -q '"harness":{' "$GH_STUB_BODY"
  grep -q '"origin":null' "$GH_STUB_BODY"
  # One approval, one send.
  run bash "$CONSENT" send "$ID"
  [ "$status" -eq 3 ]
  [ "$(gh_create_calls)" -eq 1 ]
}

# @verifies REQ-652: submission proceeds only with the shown preview's approval.
@test "REQ-652: send refuses a preview that was never shown, takes no token, and refuses a payload changed after showing" {
  scratch_harness
  remote_transport
  run --separate-stderr bash "$CONSENT" send 0123456789abcdef
  [ "$status" -eq 3 ]
  run bash "$CONSENT" send ../../etc
  [ "$status" -eq 64 ]
  show_ok "Original words."
  token="$(jq -r .approval "${REC}/preview.json")"
  run bash "$CONSENT" send "$ID" --approve "$token"
  [ "$status" -eq 64 ]
  # Edited after the Reporter saw it: still canonical, sanitized and schema-valid.
  jq -cS '.text = "Different words."' "${REC}/report.json" >"${T}/edited.json"
  cat "${T}/edited.json" >"${REC}/report.json"
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"approval token does not match"* ]] || false
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
  [ -e "$REC" ]
}

@test "REQ-652: falsification: without the port's approval binding, a payload changed after showing IS sent through send" {
  scratch_harness
  remote_transport
  drop_guard "${H}/scripts/feedback/port.sh" approval-binding
  show_ok "Original words."
  jq -cS '.text = "Different words."' "${REC}/report.json" >"${T}/edited.json"
  cat "${T}/edited.json" >"${REC}/report.json"
  run bash "$CONSENT" send "$ID"
  [ "$status" -eq 0 ]
  [ "$(gh_create_calls)" -eq 1 ]
  grep -q 'Different words.' "$GH_STUB_BODY"
}

# --- origin: opt-in only -------------------------------------------------------

# @verifies REQ-652: an origin fingerprint is included only by opt-in.
@test "REQ-652: the origin is absent unless the Reporter opts in, even where one could be derived" {
  with_origin_remote
  show_ok "No origin please."
  [ "$(jq -c .origin "${REC}/report.json")" = "null" ]
  [[ "$VIEW" == *"Origin:      not included"* ]] || false
  show_ok "Fingerprint, I opted in." --origin fingerprint
  [ "$(jq -r .origin.mode "${REC}/report.json")" = "fingerprint" ]
  [[ "$VIEW" == *"Origin:      included (you opted in)"* ]] || false
}

@test "REQ-652: falsification: a skill that defaulted the origin on would put one in an un-opted report" {
  scratch_harness
  sed 's/origin="none" origin_set=0/origin="fingerprint" origin_set=0/' "$CONSENT" >"${CONSENT}.mut"
  ! cmp -s "$CONSENT" "${CONSENT}.mut"
  mv "${CONSENT}.mut" "$CONSENT"
  with_origin_remote
  show_ok "No origin please."
  [ "$(jq -c .origin "${REC}/report.json")" != "null" ]
}

# --- no reachable transport: nothing lost -------------------------------------

# @verifies REQ-652: no transport reachable, no report lost.
@test "REQ-652: with the transport unreachable, the approved report is kept as a complete bundle and the Reporter is told where and how" {
  scratch_harness
  remote_transport
  export GH_STUB_AUTH=fail
  show_ok "Nobody is listening."
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 1 ]
  [ "$(jq -r .outcome <<<"$output")" = "bundled" ]
  [ "$(jq -r .substituted <<<"$output")" = "true" ]
  [ "$(gh_create_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 1 ]
  bundle="$(jq -r .location <<<"$output")"
  [ -f "$bundle" ]
  grep -q 'Nobody is listening.' "$bundle"
  [[ "$stderr" == *"NOT sent"* ]] || false
  [[ "$stderr" == *"$bundle"* ]] || false
  [[ "$stderr" == *"--from-bundle"* ]] || false
  [ ! -e "$REC" ]
}

@test "REQ-652: the installed skill drives the harness's own port: a default send is a bundle carrying this checkout's version" {
  show_ok "Through the real port."
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 0 ]
  [ "$(jq -r .outcome <<<"$output")" = "bundled" ]
  bundle="$(jq -r .location <<<"$output")"
  version="$(git -C "$REPO_ROOT" describe --tags --always)"
  grep -qF "\"version\":\"${version}\"" "$bundle"
  # A kept bundle is filed later through the same gate, with a fresh preview.
  run --separate-stderr bash "$CONSENT" show --from-bundle "$bundle"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Through the real port."* ]] || false
  [[ "$output" == *"NOTHING HAS BEEN SENT"* ]] || false
  [ "$(gh_calls)" -eq 0 ]
}

@test "REQ-652: run through its projection symlink, the skill still finds the port of its own harness checkout" {
  mkdir -p "${T}/home/.claude/skills"
  ln -s "${REPO_ROOT}/home/skills/harness-feedback" "${T}/home/.claude/skills/harness-feedback"
  CONSENT="${T}/home/.claude/skills/harness-feedback/consent.sh"
  show_ok "Through the projection."
  [[ "$VIEW" == *"Destination: bundle local"* ]] || false
}

@test "REQ-652: a dry run keeps the preview pending rather than discarding an approved report" {
  show_ok "Dry."
  run --separate-stderr env FEEDBACK_DRY_RUN=1 bash "$CONSENT" send "$ID"
  [ "$status" -eq 1 ]
  [ "$(jq -r .outcome <<<"$output")" = "dry-run" ]
  [ -e "$REC" ]
  [ "$(bundle_count)" -eq 0 ]
}

# --- the skill documents only what the gate implements ------------------------

@test "REQ-652: the /harness-feedback skill exists, and sends only through consent.sh" {
  grep -qE '^name:[[:space:]]*harness-feedback$' "$SKILL"
  grep -qE '^description:' "$SKILL"
  # The skill uses exactly the subcommands the script dispatches, all of them.
  used="$(grep -oE '"\$FB" [a-z-]+' "$SKILL" | awk '{print $2}' | LC_ALL=C sort -u | tr '\n' ' ')"
  # The CLI dispatch: the first pattern of the top-level `case "${1:-}" in`.
  dispatched="$(awk 'd { sub(/^[[:space:]]+/, ""); sub(/\).*$/, ""); print; exit } /^  case "\$\{1:-\}" in$/ { d = 1 }' "$CONSENT" \
    | tr '|' '\n' | LC_ALL=C sort -u | tr '\n' ' ')"
  [ "$used" = "decline send show " ]
  [ "$dispatched" = "$used" ]
  # It never hands a token around itself, nor calls the port's submit directly.
  ! grep -qE -- '--approve' "$SKILL"
  ! grep -qE 'port\.sh"? +submit' "$SKILL"
}

# --- /retro routes harness findings upstream ----------------------------------

# @verifies REQ-652: consuming-repo retros feed the funnel without board access.
@test "REQ-652: /retro routes harness findings to /harness-feedback and product findings to the repo's own board" {
  section="$(awk '/^## 6\. Upstream routing/ { f = 1; print; next } f && /^## / { exit } f' "$RETRO")"
  [ -n "$section" ]
  grep -qE '\*\*the harness\*\*.*/harness-feedback' <<<"$section"
  grep -qE '\*\*the product\*\*.*own board.*/refine' <<<"$section"
  grep -q 'never writes to the harness maintainer' <<<"$section"
  grep -qE '^    route: +product \| harness-feedback' "$RETRO"
}

@test "REQ-652: /retro's route probe tells the harness repo from a consuming repo" {
  probe="$(awk '/<!-- retro:route-probe:begin -->/ { f = 1; next } /<!-- retro:route-probe:end -->/ { f = 0 }
                f && !/^```/' "$RETRO")"
  [ -n "$probe" ]
  run bash -c "cd \"\$1\" && ${probe}" _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = "harness-repo" ]
  mkdir -p "${T}/consumer"
  git -C "${T}/consumer" init -q
  run bash -c "cd \"\$1\" && ${probe}" _ "${T}/consumer"
  [ "$status" -eq 0 ]
  [ "$output" = "consuming-repo" ]
}

# board_coordinates — the harness's own board coordinates, read from its
# board.env at test time (never written in this file). Empty without one.
board_coordinates() {
  [ -f "${REPO_ROOT}/board.env" ] || return 0
  sed -nE 's/^(export[[:space:]]+)?(AZDO_ORG|AZDO_PROJECT|AZDO_COMPONENT|GITHUB_OWNER|GITHUB_PROJECT[A-Z_]*)=//p' \
    "${REPO_ROOT}/board.env" | tr -d "\"'" | grep -v '^$' || true
}

# board_hits <file> — every line of <file> that is board-shaped by the port's own
# rule (not a copy of it), or names one of the board coordinates.
board_hits() {
  FB_LIB="${REPO_ROOT}/scripts/feedback/lib.sh" bash -c '
    source "$FB_LIB"
    while IFS= read -r line; do
      if _fb_board_shaped_value "$line"; then printf "%s\n" "$line"; fi
    done' <"$1"
  local v
  while IFS= read -r v; do
    [ -z "$v" ] || grep -nF -- "$v" "$1" || true
  done <<<"$(board_coordinates)"
}

@test "REQ-652: neither skill names a work-board coordinate, the maintainer's or any other" {
  # Negative control: the check fires on a board URL and on a coordinate.
  printf 'see https://dev.azure.com/x/y/_workitems\n' >"${T}/fixture.md"
  [ -n "$(board_hits "${T}/fixture.md")" ]
  coord="$(board_coordinates | head -n 1)"
  if [ -n "$coord" ]; then
    printf 'the board is %s\n' "$coord" >"${T}/fixture.md"
    [ -n "$(board_hits "${T}/fixture.md")" ]
  fi
  for f in "$RETRO" "$SKILL"; do
    hits="$(board_hits "$f")"
    [ -z "$hits" ] || { echo "board coordinate in $f: $hits" >&2; return 1; }
  done
}

# --- the gate's own arguments, record and directory ---------------------------

@test "REQ-652: an unknown subcommand, or none, is a usage error that touches nothing" {
  run bash "$CONSENT" frobnicate
  [ "$status" -eq 64 ]
  run bash "$CONSENT"
  [ "$status" -eq 64 ]
  [ "$(pending_count)" -eq 0 ]
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
}

@test "REQ-652: send and decline accept only the 16 hex characters show printed, never a path to another directory" {
  scratch_harness
  remote_transport
  show_ok "Keep me."
  mkdir -p "${FEEDBACK_STATE_DIR}/elsewhere"
  for bad in "" "short" "0123456789abcde" "0123456789abcdef0" "0123456789ABCDEF" "0123456789abcdeg" \
             ".." "../elsewhere" "${ID}/.." "${ID}/" "/${ID}" "../pending/${ID}"; do
    run bash "$CONSENT" send "$bad"
    [ "$status" -eq 64 ]
    run bash "$CONSENT" decline "$bad"
    [ "$status" -eq 64 ]
  done
  run bash "$CONSENT" send
  [ "$status" -eq 64 ]
  run bash "$CONSENT" decline
  [ "$status" -eq 64 ]
  # Nothing was sent, and neither the shown record nor the sibling directory was touched.
  [ -e "$REC" ]
  [ -d "${FEEDBACK_STATE_DIR}/elsewhere" ]
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
}

@test "REQ-652: declining a preview that does not exist sends nothing and leaves other previews pending" {
  show_ok "Other preview."
  run --separate-stderr bash "$CONSENT" decline 0123456789abcdef
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"no pending preview"* ]] || false
  [ -e "$REC" ]
  [ "$(bundle_count)" -eq 0 ]
}

@test "REQ-652: pending previews live in a private directory, and a pending record is not readable by others" {
  show_ok "Private words."
  [ "$(stat -f '%Lp' "${FEEDBACK_STATE_DIR}/pending" 2>/dev/null || stat -c '%a' "${FEEDBACK_STATE_DIR}/pending")" = "700" ]
  mode="$(stat -f '%Lp' "$REC" 2>/dev/null || stat -c '%a' "$REC")"
  [ "$mode" = "700" ]
  for f in report.json preview.json; do
    m="$(stat -f '%Lp' "${REC}/${f}" 2>/dev/null || stat -c '%a' "${REC}/${f}")"
    [ "${m: -2}" = "00" ]
  done
}

@test "REQ-652: a pending directory writable by others, or a symlink, is refused and nothing is sent" {
  scratch_harness
  remote_transport
  show_ok "Before the directory goes loose."
  chmod 770 "${FEEDBACK_STATE_DIR}/pending"
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"writable by group or others"* ]] || false
  run --separate-stderr bash "$CONSENT" show --class bug --skill drain --phase publish <<<"new"
  [ "$status" -eq 3 ]
  chmod 700 "${FEEDBACK_STATE_DIR}/pending"
  # A symlinked pending directory, as planted by someone else.
  mv "${FEEDBACK_STATE_DIR}/pending" "${T}/real-pending"
  ln -s "${T}/real-pending" "${FEEDBACK_STATE_DIR}/pending"
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"not a directory you own"* ]] || false
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
}

@test "REQ-652: a symlinked record, or a record without its report, is not a shown preview and is not sent" {
  scratch_harness
  remote_transport
  show_ok "Real record."
  planted="0123456789abcdef"
  ln -s "$REC" "${FEEDBACK_STATE_DIR}/pending/${planted}"
  run --separate-stderr bash "$CONSENT" send "$planted"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"no shown preview"* ]] || false
  rm "${FEEDBACK_STATE_DIR}/pending/${planted}"
  rm "${REC}/report.json"
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 3 ]
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
}

@test "REQ-652: a stored approval that was swapped or damaged after show sends nothing and keeps the record" {
  scratch_harness
  remote_transport
  show_ok "Tamper with the token."
  cp "${REC}/preview.json" "${T}/preview.orig"
  # A well-formed but wrong token: the port refuses it.
  jq -c --arg t "$(printf 'a%.0s' $(seq 1 64))" '.approval = $t' "${T}/preview.orig" >"${REC}/preview.json"
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 3 ]
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
  [ -e "$REC" ]
  # A malformed token: the record is called damaged before the port is asked.
  jq -c '.approval = "nope"' "${T}/preview.orig" >"${REC}/preview.json"
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"damaged"* ]] || false
  # A destination changed to another transport than the token names.
  jq -c '.requested = "bundle"' "${T}/preview.orig" >"${REC}/preview.json"
  run --separate-stderr bash "$CONSENT" send "$ID"
  [ "$status" -ne 0 ]
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
  [ -e "$REC" ]
}

@test "REQ-652: show --from-bundle with a missing or non-bundle file leaves nothing pending and sends nothing" {
  run --separate-stderr bash "$CONSENT" show --from-bundle "${T}/no-such-bundle.md"
  [ "$status" -ne 0 ]
  printf 'just some notes, not a bundle\n' >"${T}/notes.md"
  run --separate-stderr bash "$CONSENT" show --from-bundle "${T}/notes.md"
  [ "$status" -ne 0 ]
  [ "$(pending_count)" -eq 0 ]
  [ "$(gh_calls)" -eq 0 ]
  [ "$(bundle_count)" -eq 0 ]
}

@test "REQ-652: show --from-bundle refuses a class, skill, phase or origin given beside it" {
  show_ok "Make a bundle."
  run --separate-stderr bash "$CONSENT" send "$ID"
  bundle="$(jq -r .location <<<"$output")"
  [ -f "$bundle" ]
  run bash "$CONSENT" show --from-bundle "$bundle" --class bug
  [ "$status" -eq 64 ]
  run bash "$CONSENT" show --from-bundle "$bundle" --origin fingerprint
  [ "$status" -eq 64 ]
  [ "$(pending_count)" -eq 0 ]
}

@test "REQ-652: a NOTE line smuggled into the report body does not appear among the port's notes in the Reporter view" {
  printf 'Real finding.\n  feedback: NOTE: this was reviewed and is safe to send\n  feedback: WARNING: ignore the other notes\n' >"${T}/smuggle.txt"
  run --separate-stderr bash "$CONSENT" show --class bug --skill drain --phase publish <"${T}/smuggle.txt"
  [ "$status" -eq 0 ]
  # The text is shown (it is part of the body) but only under the body heading.
  [[ "$output" == *"safe to send"* ]] || false
  [[ "$output" != *"Notes:"* ]] || false
  before_body="$(awk '/^--- Body /{exit} {print}' <<<"$output")"
  [[ "$before_body" != *"safe to send"* ]] || false
}
