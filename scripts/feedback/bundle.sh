#!/usr/bin/env bash
# bundle.sh — the local-bundle feedback transport: the always-works floor.
#
# @feedback-adapter: bundle
# @feedback-contract: 1.0.0
# @auth-capability: user-session
# @auth-least-authority: write access to the bundle directory ($FEEDBACK_BUNDLE_DIR, default ~/.claude/harness-feedback/outbox) and nothing else; makes no network call
# @auth-fallback-var: none
# @failure-vocabulary: strict
# @delivery: local
#
# The block above is this adapter's machine-readable declaration against the
# feedback-port contract (docs/feedback-port.md § Adapters). It is read WITHOUT
# sourcing this file.
#
# Writes one complete, sendable report file: a header naming the schema and the
# title, then the body exactly as a remote transport would send it (which
# carries the machine-readable report). Nothing is sent anywhere — delivery is
# the reporter's, and the port tells them where the file is and how to file it
# later. Because it needs no network, no identity and no configuration, it is
# the transport every other one falls back to: no report is ever lost for want
# of a reachable intake.
#
# Sourced by the port in a subshell; defines the contract hooks only.

_fb_bundle_dir() {
  printf '%s\n' "${FEEDBACK_BUNDLE_DIR:-${HOME}/.claude/harness-feedback/outbox}"
}

# _feedback_adapter_destination — the destination identifier an approval is
# bound to. Always "local": the report stays on this machine. (The directory is
# not part of it: where on this machine is not a question of consent.)
_feedback_adapter_destination() {
  printf 'local\n'
}

# _feedback_adapter_preflight — 0 when the bundle directory exists and is
# writable, or can be created. Mutates nothing (a dry run calls this too).
# An existing bundle directory must be private (_fb_private_dir): in one that
# others can write, they could plant a symlink where a bundle is about to be
# written, or replace a bundle before the reporter files it.
_feedback_adapter_preflight() {
  local d
  d="$(_fb_bundle_dir)"
  if [ -e "$d" ] || [ -L "$d" ]; then
    if ! _fb_private_dir "$d" bundle 2>/dev/null; then
      printf 'the bundle directory %s is not a private directory of yours (owned by you, writable only by you)\n' "$(_fb_flatten "$d")"
      return 1
    fi
  fi
  while [ ! -e "$d" ]; do
    d="$(dirname "$d")"
  done
  if [ -d "$d" ] && [ -w "$d" ]; then
    return 0
  fi
  printf 'the bundle directory %s cannot be written\n' "$(_fb_bundle_dir)"
  return 1
}

# _feedback_adapter_send <title> <body> <payload-sha256> — write the bundle.
# stdout: the bundle path. 0 PERFORMED (the file is complete on disk), 3 FAILED.
_feedback_adapter_send() {
  local title="$1" body="$2" sha="$3" dir path partial stamp
  dir="$(_fb_bundle_dir)"
  if ! (umask 077 && mkdir -p "$dir") 2>/dev/null; then
    echo "ERROR: cannot create the bundle directory $dir" >&2
    return 3
  fi
  _fb_private_dir "$dir" bundle || return 3
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  path="${dir}/harness-feedback-${stamp}-${sha:0:12}.md"
  partial="${path}.partial.$$"
  # Written beside its final name and renamed into place, so a reader (or an
  # interrupted run) never sees half a bundle under the final name.
  if ! (umask 077 && printf '<!-- harness-feedback-bundle/1 -->\nTitle: %s\n\n%s\n' "$title" "$body" >"$partial") 2>/dev/null; then
    rm -f "$partial" 2>/dev/null || true
    echo "ERROR: cannot write the bundle in $dir" >&2
    return 3
  fi
  if ! mv -f "$partial" "$path"; then
    rm -f "$partial" 2>/dev/null || true
    echo "ERROR: cannot move the bundle into place at $path" >&2
    return 3
  fi
  printf '%s\n' "$path"
}
