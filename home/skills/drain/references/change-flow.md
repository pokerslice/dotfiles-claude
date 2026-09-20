# Change flow — branch, marker, base, review trigger, PR

Everything between "the item is claimed" and "the PR exists". `$WS` is the
handoff's `workspace`: the **absolute path of this item's worktree**. Every git
command below is `git -C "$WS"`, never a bare `git` that trusts the cwd.

## Branch names

An item title is untrusted input. Unconstrained it reaches `git` as a refspec
and the shell as arguments, so derive the slug mechanically:

```sh
slug="$(printf '%s' "$title" \
  | tr '[:upper:]' '[:lower:]' \
  | tr -c 'a-z0-9' '-' \
  | tr -s '-' \
  | sed -e 's/^-*//' -e 's/-*$//' \
  | cut -c1-40 \
  | sed -e 's/-*$//')"
[ -n "$slug" ] || slug="ab-${id}"       # a title of only punctuation slugs to empty
branch="${type}/${slug}"
```

Lowercase, `[a-z0-9-]` only, runs collapsed, trimmed, truncated to 40, re-trimmed
after truncation (so it cannot end in `-`). `printf '%s'` not `echo` — no
trailing newline for `tr -c` to convert. `$type` comes from the classification
(`feat`, `fix`, `chore`, `docs`), never from the item text.

**Always quote `"$branch"`** in every command that takes it.

## The work-item marker

Built with `jq -n --arg`, never string interpolation: a title containing a quote
would otherwise produce invalid JSON or inject shell. An invalid marker is worse
than none — the gate denies the edit, and the cheapest recovery from a denial is
the logged override this design exists to prevent.

```sh
[ "$(git -C "$WS" rev-parse --show-toplevel)" = "$WS" ] || exit 1   # wrong worktree: STOP
mkdir -p "$WS/.claude"
jq -n --arg id "AB#${id}" --arg title "$title" --arg branch "$branch" --arg runner "$RUNNER_ID" \
  '{id:$id, title:$title, branch:$branch, runner:$runner}' \
  > "$WS/.claude/wi-context.json"
jq -e 'type == "object" and (.id | type == "string") and (.id | length > 0)' \
  "$WS/.claude/wi-context.json" >/dev/null || exit 1
```

The hook requires only a non-empty string `.id`; the rest is for a human reading
a stalled worktree. **Never write the marker to `$(git rev-parse
--show-toplevel)`** without `-C "$WS"`: run from the wrong cwd, that plants a
live protected-path grant at the main checkout, where no drain is watching it.

Removing it is a step of both the success path (SKILL.md § 2g) and the blocked
path (§ 3): `rm "$WS/.claude/wi-context.json"`, then `ExitWorktree`.

## The base branch

Derive it — never hard-code `main`, and never let it be empty. An empty base
silently produces an empty diff (so the security trigger below never fires) and
`--base ""` (so the PR targets the wrong branch). This ladder mirrors
`hook_default_branch` in `home/hooks/lib.sh`, so the drain and the hooks agree
on what the default branch is:

```sh
base="$(git -C "$WS" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)"
base="${base#origin/}"
[ -n "$base" ] || base="$(git -C "$WS" config --get init.defaultBranch 2>/dev/null || true)"
[ -n "$base" ] || { echo "[drain] cannot determine the default branch — STOP"; exit 1; }
```

`origin/HEAD` is unset in plenty of clones (it is not created by every fetch
path). Repair it once with `git -C "$WS" remote set-head origin --auto` rather
than guessing a name.

## Protected-path trigger

Whether `security-reviewer` runs is decided **mechanically**, using the gate's
own glob code — a hand-rolled matcher drifts from the gate, and the direction it
drifts is "fewer security reviews".

```sh
. ~/.claude/hooks/lib.sh                      # hook_path_matches, same code the gate runs
gate="$WS/.claude/gate.json"
touched=0
if [ -f "$gate" ]; then
  globs="$(jq -r '.protected[]? | select(type == "string")' "$gate")"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if hook_path_matches "$f" $globs; then touched=1; break; fi   # unquoted: one glob per word
  done < <(git -C "$WS" diff --name-only --no-renames "$base"...HEAD)
fi
[ "$touched" -eq 1 ] && echo "security-reviewer REQUIRED"
```

`--no-renames` is load-bearing: with rename detection on, a file moved *into* a
protected path can be reported as its old path and escape the trigger. `$globs`
is deliberately unquoted so each glob becomes one argument — protected globs
never contain whitespace. No `gate.json` means no protected paths, and the
trigger is correctly silent.

## Publishing

Strict order. `propose_change` reads the **remote** branch; it cannot see commits
that exist only in the worktree, so a proposal opened before the push describes
an empty or stale branch.

```sh
# 1. everything committed in the worktree
[ -z "$(git -C "$WS" status --porcelain)" ] || exit 1

# 2. the diff is exactly this item's scope
git -C "$WS" diff --name-only --no-renames "$base"...HEAD

# 3. publish the local branch (plain git — see the note below)
git -C "$WS" push -u origin "$branch"

# 4. propose, with an explicit base and the body in a FILE
bash "$FORGE" propose_change "$branch" --base "$base" --title "$title" --body-file "$body_file"

# 5. gates green before landing
bash "$FORGE" get_checks  "$proposal_id"
bash "$FORGE" get_reviews "$proposal_id"

# 6. land the way the platform actually supports
if bash "$FORGE" get_capability merge_queue; then
  bash "$FORGE" land_proposal "$proposal_id" --strategy squash --enqueue
else
  bash "$FORGE" land_proposal "$proposal_id" --strategy squash
fi
```

**Why step 3 is plain `git` and not a port call.** The forge port abstracts the
**code host's API** (proposals, checks, reviews, landing). Pushing a branch is
the git protocol, not a host API, and `guard-default-branch.sh` already allows
pushes to non-default branches while denying pushes at the default branch. So
this is not a raw-CLI fallback; it is the layer the port does not own.

**`create_branch` is not part of this path.** `create_branch <name> [--from
<ref>]` makes a branch **at the host** from an existing ref — for when a remote
ref must exist before any local commits. The drain's branch is created locally by
`EnterWorktree` and published by step 3. Call one or the other, never both:
`create_branch` followed by a push of a locally-created branch of the same name
is how you get a non-fast-forward rejection mid-drain.

**`--body-file`, not an inline body.** The body carries item prose, which is
untrusted; a file keeps it out of argv entirely. `--base` is required by the
port for the same reason it is required here: "merged" ≠ "landed", and a
proposal based on a stacked branch reads MERGED with nothing on the default
branch.

If any of this cannot run — the port is missing, exits 2 (unsupported), 64/65
(usage or fail-closed config), or 127 — **STOP and hand the PR step to the
operator.** Do not substitute the code host's own CLI: sanitization and the
capability check live in the port, and a raw call ships an unsanitized title.
