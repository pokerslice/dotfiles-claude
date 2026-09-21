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

**A branch may widen the rules it is judged by, never narrow them.** The globs
come from the **base's** `gate.json` unioned with the branch's — because the
branch's copy is itself editable *by the change under review*. A commit that
sets `{"protected": []}` and edits a hook would otherwise be judged by its own
emptied rules and report "nothing protected" about the very diff that disarmed
the gate.

```sh
# 1. the helper must actually be loaded — a missing lib.sh exits 127 and would
#    otherwise leave touched=0, i.e. "no security review needed", silently.
. ~/.claude/hooks/lib.sh 2>/dev/null || true
declare -F hook_path_matches >/dev/null \
  || { echo "[drain] hook_path_matches unavailable — STOP, cannot judge protected paths"; exit 1; }

# 2. the base must name a real commit. init.defaultBranch can name a branch that
#    does not exist locally, and `git diff nonexistent...HEAD` yields no files —
#    an empty diff reads identically to a clean one.
git -C "$WS" rev-parse --verify --quiet "$base^{commit}" >/dev/null \
  || { echo "[drain] base '$base' does not resolve to a commit — STOP"; exit 1; }

# 3. globs = base's gate.json UNION the branch's (widen-only), as an ARRAY —
#    read one per line, never held in a single word-split string.
globs=()
while IFS= read -r g; do
  [ -n "$g" ] && globs+=("$g")
done < <(
  { git -C "$WS" show "$base:.claude/gate.json" 2>/dev/null || true
    cat "$WS/.claude/gate.json" 2>/dev/null || true
  } | jq -r '.protected[]? | select(type == "string")' 2>/dev/null | sort -u
)

# 4. the diff itself must succeed; a failed diff is never "no files"
changed="$(git -C "$WS" diff --name-only --no-renames "$base"...HEAD)" \
  || { echo "[drain] could not compute the diff — STOP"; exit 1; }

touched=0
if [ "${#globs[@]}" -gt 0 ]; then
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if hook_path_matches "$f" "${globs[@]}"; then touched=1; break; fi
  done <<<"$changed"
fi
[ "$touched" -eq 1 ] && echo "security-reviewer REQUIRED"
```

`--no-renames` is load-bearing: with rename detection on, a file moved *into* a
protected path can be reported as its old path and escape the trigger.

**The array in step 3 is not style — an unquoted `$globs` is a live bug.** Word
splitting is only half of what the shell does to an unquoted expansion; the other
half is **pathname expansion**, and a protected glob is by construction a
pattern the shell is willing to expand. Run from the worktree, `home/**` never
reaches the matcher at all: the shell replaces it with the depth-1 entries that
happen to exist (`home/agents`, `home/CLAUDE.md`, …), so a changed file one level
deeper — `home/hooks/gate-tracked-edit.sh`, or this very skill — matches nothing
and the trigger reports `touched=0`. It silently "works" only for files exactly
one level deep, and only from a cwd where the pattern happens to expand.
Quoting the array expansion is what makes the glob arrive intact.

The irony is worth keeping: this section's whole premise is that the trigger must
reuse the gate's own matcher so the semantics cannot drift. That principle was
right — and the drift still happened one layer out, at the **call site**, where
the globs were mangled before the matcher ever saw them. Reusing the right
function is not enough if you hand it the wrong arguments; copy
`gate-tracked-edit.sh`'s array-building pattern too, not just its matcher.

Genuinely no `gate.json` on either side means no protected paths, and the trigger
is correctly silent.

**Every step above fails LOUD.** The three `STOP`s exist because each failure
mode's natural result is `touched=0` — "no security review needed" — which is
the one wrong answer that looks like a right one.

### Protect the gate file itself

The same reasoning applies one level down: `.claude/gate.json` must appear in
its own `protected` list, or a single ungated commit can empty it. This is safe
— `gate-tracked-edit.sh` exempts the marker *before* it tests the globs, so a
project can always still acquire the context that lets it edit its own gate:

```json
{ "protected": ["home/**", "scripts/**", ".github/**", ".claude/gate.json"] }
```

**`/onboard-project` must seed every new project's `gate.json` this way**, and
any repo adopting the drain should add the entry: a protected-path list that
does not protect itself is advisory.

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

**`create_branch` is not part of this path — it would fail.** `create_branch
<name> [--from <ref>]` creates a branch from an existing ref *and* publishes it:
the adapters implement it as `git checkout -b "$name" "$from"` followed by
`git push -u`. It is for starting a branch that does not exist yet. The drain's
branch already exists — `EnterWorktree` made it and the specialist committed to
it — so `create_branch` hits its own `ERROR: branch already exists` guard and
aborts the item. Publish with step 3; never call both.

**`--body-file`, not an inline body.** The body carries item prose, which is
untrusted; a file keeps it out of argv entirely. `--base` is required by the
port for the same reason it is required here: "merged" ≠ "landed", and a
proposal based on a stacked branch reads MERGED with nothing on the default
branch.

If any of this cannot run — the port is missing, exits 2 (unsupported), 64/65
(usage or fail-closed config), or 127 — **STOP and hand the PR step to the
operator.** Do not substitute the code host's own CLI: sanitization and the
capability check live in the port, and a raw call ships an unsanitized title.

## Verification tiers (AB#540)

Full 30-minute local bars per fix round do not scale: the item's own measured
baseline put ~25 full runs in one batch down to this policy alone. A fix
round driven by a 2e finding re-verifies only the file(s) tied to the
finding (SKILL.md § 2e); the full bar stays mandatory at 2d's first pass and
again at 2f, immediately before push — a red bar at 2f means back to 2c-2e,
never a silent patch on top of an already-reviewed diff.

**Why 2f still runs the full bar even though landing is gated.** Since the
`protect-main` ruleset (PR required, `quality` a required status check, no
bypass actors, squash-only), a red PR can no longer merge — but 2f runs
*before* the PR exists. Catching red there, in the worktree, is strictly
cheaper than opening a PR, waiting on the required check, and finding out on
GitHub's dime; the ruleset is the mechanical backstop for landing, not a
substitute for verifying before publishing.

**AB#529 coordination.** AB#529 (verification staggering across concurrent
worktrees) is not implemented by this policy — when it lands, the fix-round
scope and the "full bar at 2d/2f" rule above are the two points that may need
reconciling with whatever staggering scheme it introduces.
