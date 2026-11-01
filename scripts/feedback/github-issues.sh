#!/usr/bin/env bash
# github-issues.sh — files a report as an issue on the harness's public intake.
#
# @feedback-adapter: github-issues
# @feedback-contract: 1.0.0
# @auth-capability: user-session
# @auth-least-authority: the reporter's own stored gh login, able to open an issue on the harness's pinned public intake repository (any signed-in GitHub account can); no repository write, no admin, no organisation scope
# @auth-fallback-var: none
# @failure-vocabulary: strict
# @delivery: remote
#
# The block above is this adapter's machine-readable declaration against the
# feedback-port contract (docs/feedback-port.md § Adapters). It is read WITHOUT
# sourcing this file.
#
# WHERE a report goes is pinned HERE, by the harness, and nowhere else: the
# constant below. feedback.env cannot name a destination (the loader refuses
# one), an inherited variable of the same name has no effect (the constant is
# assigned every time this file is sourced), and an approval is bound to the
# destination preview showed. That guards against a value inherited by
# accident, not against whoever controls the environment the port runs in
# (docs/feedback-port.md § Trust assumptions).
#
# Authority is the REPORTER's: the identity their own stored `gh` login holds at
# send time. gh runs with every token variable removed from its environment
# (GH_TOKEN, GITHUB_TOKEN and their enterprise forms), so a token exported into
# a consuming environment is never what files a report. There is no
# harness-shipped token, so a report is filed as the person who approved it, or
# not at all.
#
# The host is pinned to github.com on every call, so an inherited GH_HOST cannot
# redirect a report to another server. gh is told never to prompt. The variables
# that would hand gh another configuration (GH_CONFIG_DIR, XDG_CONFIG_HOME: a
# hosts.yml carrying someone else's token, or aliases), another default
# repository (GH_REPO) or HTTP tracing to the terminal (GH_DEBUG, DEBUG) are
# removed too: gh reads the reporter's own login from its default location.
#
# When there is no intake, gh is missing or not signed in, or the create fails,
# this adapter reports it and the PORT falls back to the bundle transport — the
# adapter never improvises a delivery of its own.
#
# Sourced by the port in a subshell; defines the contract hooks only.

# The harness's public intake: <owner>/<repo> on github.com. A report filed
# here is a PUBLIC issue, opened as the reporter's own gh login. Changing it is
# a reviewed change to the harness, never a per-project setting. Creating,
# configuring and moderating that repository is the maintainer's job
# (docs/feedback-port.md § Intake repository setup); this adapter only ever
# opens an issue there.
FEEDBACK_INTAKE_GITHUB_REPO="pokerslice/harness-feedback"

# _fb_gh <args> — gh as the reporter's stored login, pinned to github.com.
_fb_gh() {
  env -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN \
      -u GH_CONFIG_DIR -u XDG_CONFIG_HOME -u GH_REPO -u GH_DEBUG -u DEBUG \
      GH_HOST=github.com GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 gh "$@"
}

# _fb_intake_repo — the pinned intake, validated. 1 (reason on stdout) when
# there is none or it is malformed. The empty branch is defensive: the harness
# ships a pinned intake, but a build that unpins it must still fail closed. Its
# reason carries the stable token "(no-intake)", which the maintainer-side
# intake importer matches to tell "no intake" from a broken constant; change
# both together (docs/feedback-port.md § Destination).
_fb_intake_repo() {
  local re='^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$'
  if [ -z "$FEEDBACK_INTAKE_GITHUB_REPO" ]; then
    # "(no-intake)" is matched as "1:"*"(no-intake)"* by the maintainer-side
    # intake importer's main(); docs/feedback-port.md § Destination says which
    # script. This comment leaves that script unnamed only because a test greps
    # every adapter for its name, to show no adapter is the importer. The
    # Reporter also sees the token, in the port's "unavailable" note; that is
    # harmless. Keep it out of the malformed reason below, which must never
    # match.
    printf 'the harness has no public intake repository pinned (no-intake)\n'
    return 1
  fi
  if ! [[ "$FEEDBACK_INTAKE_GITHUB_REPO" =~ $re ]]; then
    printf 'the harness intake constant is not an owner/repo name\n'
    return 1
  fi
  printf '%s\n' "$FEEDBACK_INTAKE_GITHUB_REPO"
}

# _feedback_adapter_destination — the destination identifier an approval is
# bound to: github.com/<owner>/<repo>. 1 with the reason on stdout when there is
# no intake.
_feedback_adapter_destination() {
  local repo
  repo="$(_fb_intake_repo)" || { printf '%s\n' "$repo"; return 1; }
  printf 'github.com/%s\n' "$repo"
}

# _feedback_adapter_preflight — 0 when a send can be attempted. On 1 the reason
# is on stdout. Read-only: asks gh about its session, writes nothing.
_feedback_adapter_preflight() {
  local why
  why="$(_fb_intake_repo)" || { printf '%s\n' "$why"; return 1; }
  if ! command -v gh >/dev/null 2>&1; then
    printf 'the gh CLI is not installed\n'
    return 1
  fi
  if ! _fb_gh auth status --hostname github.com >/dev/null 2>&1; then
    printf 'gh is not signed in to github.com (gh auth login)\n'
    return 1
  fi
  return 0
}

# _feedback_adapter_send <title> <body> <payload-sha256> — file the issue.
# stdout: the issue URL. 0 PERFORMED (gh created the issue and returned its
# URL), 3 FAILED (anything else — the port then preserves the report locally).
_feedback_adapter_send() {
  local title="$1" body="$2" out rc=0 url repo
  repo="$(_fb_intake_repo)" || { echo "ERROR: $repo" >&2; return 3; }
  local url_re="^https://github\\.com/[A-Za-z0-9-]+/[A-Za-z0-9._-]+/issues/[0-9]+$"
  # Body on stdin (--body-file -): no temporary file, and the body, which holds
  # the whole report, never becomes an argv element anyone else on the machine
  # can read. The title IS an argument (gh takes it no other way): one line, at
  # most 72 characters of the text's first line, redacted like the rest.
  # The marker on the next line: this files on the harness's PUBLIC feedback
  # intake, never a work board, so it is not board access (validate-config.sh).
  out="$(printf '%s\n' "$body" | _fb_gh issue create --repo "github.com/${repo}" --title "$title" --body-file -)" || rc=$?  # board-port-access-ok: public feedback intake (AB#654)
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: gh could not create the issue (exit $rc)" >&2
    return 3
  fi
  url="$(printf '%s\n' "$out" | grep -E "$url_re" | tail -n 1 || true)"
  if [ -z "$url" ]; then
    echo "ERROR: gh reported success but returned no issue URL; the report may or may not have been filed." >&2
    echo "       Check the issues of github.com/${repo} before delivering the local copy, to avoid a duplicate." >&2
    return 3
  fi
  printf '%s\n' "$url"
}
