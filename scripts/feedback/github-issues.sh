#!/usr/bin/env bash
# github-issues.sh — files a report as an issue on the harness's public tracker.
#
# @feedback-adapter: github-issues
# @feedback-contract: 1.0.0
# @auth-capability: user-session
# @auth-least-authority: the reporter's own gh session, able to open an issue on the configured public repository (any signed-in GitHub account can); no repository write, no admin, no organisation scope
# @auth-fallback-var: none
# @failure-vocabulary: strict
# @delivery: remote
#
# The block above is this adapter's machine-readable declaration against the
# feedback-port contract (docs/feedback-port.md § Adapters). It is read WITHOUT
# sourcing this file.
#
# Authority is the REPORTER's: whatever identity their own `gh` session holds at
# send time. This adapter reads no credential, passes none to gh, and the
# configuration it reads (feedback.env) cannot carry one — the loader refuses a
# credential-named key or a credential-shaped value. There is no harness-shipped
# token, so a report is filed as the person who approved it, or not at all.
#
# The host is pinned to github.com on every call, so an inherited GH_HOST cannot
# redirect a report to another server. gh is told never to prompt.
#
# When gh is missing, not signed in, or the create fails, this adapter reports
# it and the PORT falls back to the bundle transport — the adapter never
# improvises a delivery of its own.
#
# Sourced by the port in a subshell; defines the contract hooks only.

_feedback_adapter_destination() {
  printf 'an issue on github.com/%s/%s, filed as your own gh identity\n' \
    "${FEEDBACK_GITHUB_OWNER:-?}" "${FEEDBACK_GITHUB_REPO:-?}"
}

# _feedback_adapter_preflight — 0 when a send can be attempted. On 1 the reason
# is on stdout. Read-only: asks gh about its session, writes nothing.
_feedback_adapter_preflight() {
  if [ -z "${FEEDBACK_GITHUB_OWNER:-}" ] || [ -z "${FEEDBACK_GITHUB_REPO:-}" ]; then
    printf 'no FEEDBACK_GITHUB_OWNER/FEEDBACK_GITHUB_REPO configured\n'
    return 1
  fi
  if ! command -v gh >/dev/null 2>&1; then
    printf 'the gh CLI is not installed\n'
    return 1
  fi
  if ! GH_HOST=github.com GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 \
       gh auth status --hostname github.com >/dev/null 2>&1; then
    printf 'gh is not signed in to github.com (gh auth login)\n'
    return 1
  fi
  return 0
}

# _feedback_adapter_send <title> <body> <payload-sha256> — file the issue.
# stdout: the issue URL. 0 PERFORMED (gh created the issue and returned its
# URL), 3 FAILED (anything else — the port then preserves the report locally).
_feedback_adapter_send() {
  local title="$1" body="$2" out rc=0 url
  local repo="github.com/${FEEDBACK_GITHUB_OWNER}/${FEEDBACK_GITHUB_REPO}"
  local url_re="^https://github\\.com/[A-Za-z0-9-]+/[A-Za-z0-9._-]+/issues/[0-9]+$"
  # Body on stdin (--body-file -): no temporary file, and the text never
  # becomes an argv element anyone else on the machine can read.
  # The marker on the next line: this files on the harness's PUBLIC feedback
  # tracker, never a work board, so it is not board access (validate-config.sh).
  out="$(printf '%s\n' "$body" | GH_HOST=github.com GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 gh issue create --repo "$repo" --title "$title" --body-file -)" || rc=$?  # board-port-access-ok: public feedback tracker (AB#654)
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: gh could not create the issue (exit $rc)" >&2
    return 3
  fi
  url="$(printf '%s\n' "$out" | grep -E "$url_re" | tail -n 1 || true)"
  if [ -z "$url" ]; then
    echo "ERROR: gh reported success but returned no issue URL; the report may or may not have been filed." >&2
    echo "       Check https://github.com/${FEEDBACK_GITHUB_OWNER}/${FEEDBACK_GITHUB_REPO}/issues before delivering the local copy, to avoid a duplicate." >&2
    return 3
  fi
  printf '%s\n' "$url"
}
