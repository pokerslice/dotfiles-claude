# Change flow — branch, marker, base, review trigger, PR

Everything between "the item is claimed" and "the PR exists". `$WS` is the
handoff's `workspace`: the **absolute path of this item's worktree**. Every git
command below is `git -C "$WS"`, never a bare `git` that trusts the cwd.

## Branch names

An item title is untrusted input. Unconstrained it reaches `git` as a refspec
and the shell as arguments, so derive the slug mechanically:

<!-- DEFERRED: AB#827 (SR-19) -->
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

`EnterWorktree` derives its branch from the worktree name and encodes the `/` as
`+` (e.g. `fix/x` → `worktree-fix+x`). That `+` is git-valid and the integration
queue **accepts** it (AB#598); no queue-safe rename is needed before enqueuing.

## The work-item marker

Built with `jq -n --arg`, never string interpolation: a title containing a quote
would otherwise produce invalid JSON or inject shell. An invalid marker is worse
than none — the gate denies the edit, and the cheapest recovery from a denial is
the logged override this design exists to prevent.

<!-- DEFERRED: AB#827 (SR-19) -->
```sh
# The drain skill as one git tree sha: SKILL.md AND references/**, as on disk in
# $HARNESS (SKILL.md § Ports): an installed release's copy, which has no .git, or
# a checkout, dirty or clean, on any branch, from any cwd. The same content gives
# the same sha in both.
# Creates nothing in $HARNESS nor in its .git: the index and every object it
# creates live in a throwaway dir, a checkout's object store is only read (an
# alternate), and a release copy gets a throwaway git dir. With an old
# stamp as $1, it also prints what changed since that stamp, to stderr.
drain_skill_tree() {
  local d o="" rc=0
  # $HARNESS must BE the harness's top level, spelled absolute: `git -C ""`
  # and a relative path resolve against the cwd (a stale clone, an item worktree),
  # which would stamp THAT tree and read as current. Every caller fails closed.
  case ${HARNESS:-} in /*) ;; *) echo "[drain] \$HARNESS is unset or relative — STOP" >&2; return 1 ;; esac
  [ -d "$HARNESS/home/skills/drain" ] && [ "$(cd -P "$HARNESS" && pwd)" = "$HARNESS" ] \
    || { echo "[drain] \$HARNESS is not the harness's top level — STOP" >&2; return 1; }
  if [ "$(git -C "$HARNESS" rev-parse --show-toplevel 2>/dev/null)" = "$HARNESS" ]; then
    o="$(git -C "$HARNESS" rev-parse --path-format=absolute --git-path objects)" && [ -n "$o" ] || return 1
  else   # no checkout: only <store>/releases/<tag> with its manifest will do
    { [ ! -e "$HARNESS/.git" ] && [ ! -L "$HARNESS/.git" ] && [ ! -L "$HARNESS/.release.json" ] \
        && [ -f "$HARNESS/.release.json" ] && [ "$(basename "$(dirname "$HARNESS")")" = releases ]; } \
      || { echo "[drain] \$HARNESS is neither a harness checkout's top level nor a release copy — STOP" >&2; return 1; }
  fi
  d="$(mktemp -d "${TMPDIR:-/tmp}/drain-skill.XXXXXX")" || return 1   # macOS mktemp ignores TMPDIR
  ( if [ -z "$o" ]; then
      unset GIT_DIR GIT_WORK_TREE
      git init -q --bare --template= "$d/git" || exit 1
      export GIT_DIR="$d/git" GIT_WORK_TREE="$HARNESS"
    fi
    export GIT_INDEX_FILE="$d/index" GIT_OBJECT_DIRECTORY="$d/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$o"
    g() { git -C "$HARNESS" -c core.fsmonitor=false "$@"; }
    mkdir "$d/objects" && g add -A -- home/skills/drain \
      && t="$(g write-tree --prefix=home/skills/drain/)" && printf '%s\n' "$t" \
      && { [ "$#" -eq 0 ] || g diff --stat --end-of-options "$1" "$t" -- >&2; }
  ) || rc=1
  rm -rf "$d"
  return "$rc"
}
[ "$(git -C "$WS" rev-parse --show-toplevel)" = "$WS" ] || exit 1   # wrong worktree: STOP
mkdir -p "$WS/.claude"
# Never through a link: a planted `.claude` or marker symlink would aim the grant elsewhere.
{ [ ! -L "$WS/.claude" ] && [ ! -L "$WS/.claude/wi-context.json" ] \
    && [ "$(cd -P "$WS/.claude" && pwd)" = "$WS/.claude" ]; } \
  || { echo "[drain] $WS/.claude or its marker is a symlink — STOP"; exit 1; }
skill_sha="$(drain_skill_tree)" && [[ $skill_sha =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || exit 1
t="$(mktemp "$WS/.claude/.wi-context.XXXXXX")" || exit 1
jq -n --arg id "AB#${id}" --arg title "$title" --arg branch "$branch" --arg runner "$RUNNER_ID" \
  --arg skill "$skill_sha" \
  '{id:$id, title:$title, branch:$branch, runner:$runner, drain_skill_sha:$skill}' >"$t" \
  && mv -f "$t" "$WS/.claude/wi-context.json" || { rm -f "$t"; exit 1; }
jq -en 'input | type == "object" and (.id | type == "string") and (.id | length > 0)
        and (.drain_skill_sha | type == "string" and test("\\A[0-9a-f]{40}([0-9a-f]{24})?\\z"))' \
  "$WS/.claude/wi-context.json" >/dev/null || exit 1
```
The check reads with `-n` + `input` so an **empty** marker (a `jq -n` above that
wrote nothing) fails it — plain `jq -e` over an empty file exits **0** on jq 1.6.
The marker is written to a fresh `mktemp` file in a `.claude` that is checked to
be a real directory, then renamed over the old one: a symlink planted at
`.claude` or at the marker (a tracked symlink on the item branch, or a writer's
edit) is refused, never followed.

The hook requires a non-empty string `.id` — and, since AB#529, **`runner` is
enforced too**: with it set, `gate-tracked-edit.sh` admits edits only from a
session whose `RUNNER_ID` matches, and denies every other actor (including one
with no `RUNNER_ID` at all) by name. So `RUNNER_ID` must be exported in the
session that writes the marker, or the drain locks itself out of its own
worktree. `title` and `branch` remain for a human reading a stalled worktree.
`drain_skill_sha` (AB#783) is the git **tree** sha of the whole drain skill the
item was claimed under — `SKILL.md` and every `references/` page, which the
installed `~/.claude/skills/drain` link resolves to in `$HARNESS`. It is built in
a throwaway index and object directory, so it is the content on disk (a dirty
harness tree counts), the same from any cwd and on any branch, and equal to the
tree `HEAD:home/skills/drain` of the commit that is checked out clean, or that the
release was made from. In a checkout it
creates nothing in `$HARNESS/.git` (it may refresh the mtime of existing
objects), so a sandbox that denies `.git` writes does not fail every claim; a
release copy has no `.git`, gets a throwaway one outside it, and nothing is
written into it. It
refuses (exit **1**) unless `$HARNESS` is absolute, holds `home/skills/drain`,
and is either its own `rev-parse --show-toplevel` or a release copy
(`<store>/releases/<tag>`, with its manifest) — an unset or relative `$HARNESS`
would otherwise stamp whatever checkout the cwd is in, and the baseline and every
check would then agree on the wrong tree. `git add` still applies the harness's clean filters
(`.gitattributes`), exactly as a commit would, which is what makes a clean stamp
equal the committed tree; the fsmonitor is switched off for the throwaway index.
In a checkout a clean-tree stamp stays diffable while its commit is there; a
dirty-tree stamp's objects are thrown away with the temp dir, and a release copy
keeps no objects at all, so there a changed stamp means a full re-read. The hook does not read it, so a marker
without one (written before AB#783, or by a non-drain flow) is still a valid
grant; a drain runs the check below at the points it names.
The rule and its bounds: `parallel.md` § One writer per workspace. **Never write the marker to `$(git rev-parse
--show-toplevel)`** without `-C "$WS"`: run from the wrong cwd, that plants a
live protected-path grant at the main checkout, where no drain is watching it.

### Skill currency check

A **process step**, not a gate: no hook reads the stamp, so a drain that skips it
reads like one that ran it — the AB#684 residual every § 0 check carries. It
compares the drain skill in `$HARNESS` now with two stamps:
- the **batch baseline**, `$baseline`: one `drain_skill_tree` taken when this
  session read the skill (SKILL.md § 0, before step 1) and recorded beside
  `BATCH_ID` in the § 1 batch plan and the resume note. A resume restores it from
  there and never takes it again — a fresh stamp would hide the very change being
  checked for. It is what the check means when no marker is left (§ 2g and § 3
  remove each one, so the § 4 close usually has none), and when an item was
  claimed after the skill changed (its marker is current; the batch's reading of
  the skill is not);
- **every live marker's** `drain_skill_sha`, one argument per item worktree.

It runs at seven points, the same block each time:
- **on resume**, with every inherited marker (SKILL.md § 0 step 1);
- **immediately before the § 1 gate**, with every inherited marker —
  unconditionally, so a rollout during § 0 (a step 1 repair by the Operator)
  is caught before the plan is approved (SKILL.md § 1);
- **before every claim**, before `claim_item` and so before the item's marker is
  written, with every live marker (SKILL.md § 2a) — an item claimed after a
  change would otherwise run under a recipe the session never read, its fresh
  marker reading as current;
- **before every § 2e review dispatch**, with every live marker, the item's own
  included (SKILL.md § 2e) — a review battery dispatched after a change would be
  judged against rules the session never read;
- **before every § 2f**, before the scope check and the push, with every live
  marker — every item in any track that still has one, not only the one being
  published (SKILL.md § 2f);
- **immediately before every `queue.sh integrate`**, unconditionally (SKILL.md
  § 2f) — a rollout is how a skill change reaches the runtime, and the
  operator can make one the drain never sees, so a check from
  before it says nothing about the skill the item is integrated and written back
  under;
- **before the § 4 batch close**, with any marker still live — usually none, so
  the baseline is the check (SKILL.md § 4).

A batch can outlive the skill it was planned under: the operator rolls out
another release while it runs, and the installed drain skill is then one the
batch never read (`$HARNESS` is derived afresh from the link for every check,
SKILL.md § Ports: a value kept from before names the old release). A landing alone
changes nothing that is installed. The handling is the
same at every point, below and in SKILL.md § 0 step 1. (AB#822: PR 171 changed
the drain skill while AB#798 was in review; only a resume checked.)

With `drain_skill_tree` from the block above, `$baseline` from the batch plan,
and each live marker's worktree as an argument. Each marker is checked whatever
the one before it found, and a change and a tampering are tracked apart, so one
tampered or stale marker never hides another — nor a tampering a change. It reads
each marker **file** only; no git command runs in an item worktree, and a
marker's value — attacker-writable, like any file there — reaches git only after
it passes the same pattern the writer applied, as a variable after
`--end-of-options`. A marker is held to what the writer above produces: a regular
file, reached through no symlink, holding one object with a non-empty string `id`.
It prints the current stamp first, as `cur=<sha>`, for the update below, and a
`result:` line last:
<!-- DEFERRED: AB#828 (R28, SR-27, CR27, CR28) -->
```sh
re='^[0-9a-f]{40}([0-9a-f]{24})?$'
cur="$(drain_skill_tree)" && [[ $cur =~ $re ]] || { echo "[drain] cannot stamp the drain skill — STOP"; exit 1; }
echo "[drain] cur=$cur"
changed=0 tampered=0
if [ -z "${baseline:-}" ]; then
  echo "[drain] no batch baseline — STOP: no stamp to diff, full re-read"; changed=1
elif ! [[ $baseline =~ $re ]]; then
  echo "[drain] the batch baseline is malformed — report as tampering: a systemic STOP, never re-baselined"; tampered=1
elif [ "$baseline" != "$cur" ]; then
  echo "[drain] the drain skill changed since this batch read it — STOP"
  drain_skill_tree "$baseline" >/dev/null \
    || echo "[drain] the baseline is not in the harness object store — full re-read"
  changed=1
fi
for WS in "$@"; do
  f="$WS/.claude/wi-context.json"
  if [ -L "$WS/.claude" ] || [ -L "$f" ] || [ ! -f "$f" ]; then
    echo "[drain] $WS: the marker is missing, not a regular file, or reached through a symlink — report as tampering, STOP"
    tampered=1; continue
  fi
  if ! m="$(jq -nr 'input | if type == "object" and (.id | type == "string") and (.id | length > 0)
                  then .drain_skill_sha | if . == null then "" else tostring end
                  else error("not a marker") end' "$f" 2>/dev/null)"; then
    echo "[drain] $WS: not a work-item marker (one object with a string id) — report as tampering, STOP"
    tampered=1; continue
  fi
  if [ -z "$m" ]; then
    echo "[drain] $WS: marker has no drain_skill_sha — STOP: no stamp to diff, full re-read"; changed=1
  elif ! [[ $m =~ $re ]]; then
    echo "[drain] $WS: marker drain_skill_sha is malformed — report as tampering, STOP"; tampered=1
  elif [ "$m" != "$cur" ]; then
    echo "[drain] $WS: the drain skill changed since this item was claimed — STOP"
    [ "$m" = "${baseline:-}" ] || drain_skill_tree "$m" >/dev/null \
      || echo "[drain] $WS: its stamp is not in the harness object store — full re-read"
    changed=1
  fi
done
echo "[drain] result: changed=$changed tampered=$tampered"
[ "$tampered" -eq 0 ] || exit $((changed ? 5 : 4))
[ "$changed" -eq 0 ] || exit 3
exit 0
```
**0** = current: the baseline and every marker. **3** = changed: the printed
`--stat` names the pages that changed, to re-read — or, when there is no stamp or
the old tree is in no object store (any change between release copies, a dirty-tree
stamp, one another clone made, or a commit since rewritten and pruned), nothing can be diffed and the remedy is a
full re-read. **4** = tampering, and nothing changed: a malformed baseline or
marker value, or a marker that is missing, not a regular file, not a work-item
marker or reached through a symlink. Nothing runs with the value and it is
**never re-stamped** (the update below refuses it). A tampering line about a
marker names its worktree: that item goes on to no push and no write-back — it is
blocked (SKILL.md § 3) and left out of the update. The baseline's line is a
**systemic STOP** (SKILL.md § 3) for the operator: the update refuses to
re-baseline over it. **5** = both, changed **and** tampered: both handlings
apply, so a tampering never hides a change from the items still going. The
`result:` line says the same in words; every other line names its worktree or the
baseline.

Only after the operator has acknowledged the delta (SKILL.md § 0 step 1) are the
stamps updated — **one acknowledgement, one run: the markers of the items still
going, and the baseline, together**, so the other tracks do not each stop again on
the same change. The items still going are every live item **except** one a
tampering line named (it is blocked, and one tampered item cannot block the
batch's re-stamp) and one whose writer is live (dispatched, not yet reported: its
marker is updated by this same block once the writer reports, under the same
acknowledgement). Each marker is updated **by key only** — never by re-running the
marker-write block, which re-derives `runner` from the current session (a
different `RUNNER_ID` there takes the item over). `$cur` is the `cur=` value the
check printed and `$baseline` the baseline it checked; in a fresh shell both are
unset, so `$cur` is re-checked against the pattern, and an old baseline that is
set but malformed is refused (**4**): a tampered baseline is the operator's to
resolve, never laundered into a new one. Every marker is checked, as the check
does, before any is written: one whose existing value is present but malformed,
or that is not a work-item marker, is refused (**4**), never laundered into a
valid stamp; one with no value (written before AB#783) is stamped. The link and
regular-file test is repeated immediately before each write, so a marker swapped
for a link after the first pass is refused too. It prints the new baseline, which
the orchestrator records beside `BATCH_ID` in the batch plan and the resume note:
<!-- DEFERRED: AB#828 (R21, SR-20, SR-28, CR28, CR29) -->
```sh
re='^[0-9a-f]{40}([0-9a-f]{24})?$'
[[ ${cur:-} =~ $re ]] || { echo "[drain] \$cur is not a drain skill tree sha — STOP"; exit 1; }
[ -z "${baseline:-}" ] || [[ $baseline =~ $re ]] \
  || { echo "[drain] the batch baseline is malformed — report as tampering: a systemic STOP, never re-baselined"; exit 4; }
plain() {   # a regular marker file reached through no link — the writer's own test
  [ ! -L "$1/.claude" ] && [ ! -L "$1/.claude/wi-context.json" ] && [ -f "$1/.claude/wi-context.json" ] \
    && [ "$(cd -P "$1/.claude" && pwd)" = "$1/.claude" ]
}
for WS in "$@"; do
  f="$WS/.claude/wi-context.json"
  plain "$WS" \
    || { echo "[drain] $WS: the marker is missing, not a regular file, or reached through a symlink — report as tampering, STOP"; exit 4; }
  m="$(jq -nr 'input | if type == "object" and (.id | type == "string") and (.id | length > 0)
               then .drain_skill_sha | if . == null then "" else tostring end
               else error("not a marker") end' "$f" 2>/dev/null)" \
    || { echo "[drain] $WS: not a work-item marker (one object with a string id) — report as tampering, never re-stamped, STOP"; exit 4; }
  [ -z "$m" ] || [[ $m =~ $re ]] \
    || { echo "[drain] $WS: marker drain_skill_sha is malformed — report as tampering, never re-stamped, STOP"; exit 4; }
done
for WS in "$@"; do
  f="$WS/.claude/wi-context.json"
  plain "$WS" \
    || { echo "[drain] $WS: the marker became a link or vanished before its write — report as tampering, STOP"; exit 4; }
  t="$(mktemp "$WS/.claude/.wi-context.XXXXXX")" || exit 1
  jq --arg s "$cur" '.drain_skill_sha = $s' "$f" >"$t" && mv -f "$t" "$f" || { rm -f "$t"; exit 1; }
done
echo "[drain] baseline=$cur — record it beside BATCH_ID (batch plan, resume note)"
```
It never follows a planted link (a symlinked marker would otherwise have its
target's keys copied into the new marker), and writes through a fresh `mktemp`
file renamed into place, never a fixed `.new` path.
Under `--auto` there is no operator: STOP and report, never rewrite.

### Removing the marker

A step of both the success path (SKILL.md § 2g) and the blocked path (§ 3), before
`ExitWorktree`. A tampered worktree is torn down on the blocked path, and its
`.claude` or its marker may be a planted link — into another live track's
worktree, say — so the teardown removes **the link itself, never a path through
it**: a plain `rm "$WS/.claude/wi-context.json"` through a linked `.claude`
deletes the other track's grant and leaves the link. A failure is a STOP: a
surviving marker is a live grant for the next worktree there. An unset, empty or
relative `$WS` is a STOP too: `"$WS/.claude"` would then name `/.claude` or a path
under the cwd, and the final test would pass on a marker never looked at.
<!-- DEFERRED: AB#828 (SR-20) -->
<!-- DEFERRED: AB#834 (SR-33, CR38) -->
```sh
case "${WS:-}" in
  /?*) ;;
  *) echo "[drain] teardown: \$WS is not an absolute worktree path — STOP"; exit 1 ;;
esac
if [ -L "$WS/.claude" ]; then
  rm -f -- "$WS/.claude"                        # the link, never what it points at
elif [ -d "$WS/.claude" ]; then
  rm -f -- "$WS/.claude/wi-context.json"        # a marker that is a link: the link goes
fi
{ [ ! -e "$WS/.claude/wi-context.json" ] && [ ! -L "$WS/.claude/wi-context.json" ]; } \
  || { echo "[drain] $WS: the marker could not be removed — STOP"; exit 1; }
```

## Review worktrees

Each `isolation: worktree` review dispatch (SKILL.md § 2e) can leave an
`agent-*` worktree behind, and `git worktree list` cannot say whose a finished
one is. So § 2e records, **only for a dispatch that has already returned**, the
worktree path it returned and the head it reviewed, and teardown (SKILL.md
§ 2g, § 3) removes **only those recorded paths**. Liveness comes from recording
only returned dispatches; a `locked` entry is defence in depth (the harness
does not lock every live agent's worktree). The list, the removal and the ref
deletion run `git -C "$PRIMARY"`; the two probes — status and HEAD — run `git -C`
on the recorded path. A path qualifies only when it is a worktree of the
primary checkout, it is not `locked`, `status --porcelain --ignored` is empty
(an ignored file would go with it), and its HEAD is the recorded reviewed head
**or an ancestor of it** — no commit the reviewed head lacks, so nothing becomes
unreachable that the item branch does not keep. Never `unlock`, `-f` or `-f -f`;
anything else is reported and left. A `worktree-agent-*` branch ref goes only
when it is the reviewed head or an ancestor of it, by compare-and-delete
against its own current value. **Nothing recorded** — no list file, or an empty
one (an item blocked before any review) — is a skip, not a STOP; only a bad
`$PRIMARY` stops it. The loop variable is `wtpath`, never `path` (zsh ties
`path` to `$PATH`; see SKILL.md § Ports on running blocks under bash):
```sh
# DEFERRED: AB#830 harden this teardown further (AB#824 round-3 findings)
# Assumes $PRIMARY, the drain's primary checkout (absolute), and $wt_list, a file
# of this item's recorded review dispatches from the in-session record: one
# `<path><TAB><reviewed head>` line each.
re='^[0-9a-f]{40}([0-9a-f]{24})?$'
case ${PRIMARY:-} in /*) ;; *) echo "[drain] \$PRIMARY is unset or relative — STOP"; exit 1 ;; esac
[ "$(git -C "$PRIMARY" rev-parse --show-toplevel 2>/dev/null)" = "$PRIMARY" ] \
  || { echo "[drain] \$PRIMARY is not a checkout's top level — STOP"; exit 1; }
if [ -z "${wt_list:-}" ] || [ ! -s "$wt_list" ]; then
  echo "[drain] nothing recorded — no review worktrees to remove"; exit 0
fi
porc="$(git -C "$PRIMARY" worktree list --porcelain)" || { echo "[drain] cannot list worktrees — STOP"; exit 1; }
while IFS=$'\t' read -r wtpath head <&3 || [ -n "$wtpath" ]; do
  [ -n "$wtpath" ] || continue
  blk="$(awk -v w="worktree $wtpath" '$0 == w { f = 1 } f && $0 == "" { exit } f' <<<"$porc")"
  why=""
  wthead=""
  if [ -z "$blk" ]; then why="not a worktree of $PRIMARY"
  elif grep -q '^locked' <<<"$blk"; then why="locked"
  elif ! [[ $head =~ $re ]]; then why="no recorded reviewed head"
  elif [ -n "$(git -C "$wtpath" status --porcelain --ignored 2>&1)" ]; then why="not clean (changes, untracked or ignored files)"
  elif ! wthead="$(git -C "$wtpath" rev-parse --verify HEAD 2>/dev/null)" || ! [[ $wthead =~ $re ]]; then why="no readable HEAD"
  elif ! git -C "$PRIMARY" merge-base --is-ancestor "$wthead" "$head" 2>/dev/null; then
    why="HEAD has commits the reviewed head lacks"
  fi
  [ -z "$why" ] || { echo "[drain] left $wtpath: $why"; continue; }
  ref="$(sed -n 's/^branch //p' <<<"$blk")"
  [ -n "$ref" ] || ref="refs/heads/worktree-${wtpath##*/}"
  git -C "$PRIMARY" worktree remove "$wtpath" || { echo "[drain] left $wtpath: git refused to remove it"; continue; }
  echo "[drain] removed $wtpath"
  case $ref in
    refs/heads/worktree-agent-*) ;;
    *) echo "[drain] left $ref: not a worktree-agent-* branch"; continue ;;
  esac
  # A symbolic ref is never followed: deleting through it deletes its target.
  if git -C "$PRIMARY" symbolic-ref -q "$ref" >/dev/null; then
    echo "[drain] left $ref: a symbolic ref, never followed"; continue
  fi
  refval="$(git -C "$PRIMARY" rev-parse --verify --quiet "$ref^{commit}")" || continue   # no such ref
  if ! [[ $refval =~ $re ]] || ! git -C "$PRIMARY" merge-base --is-ancestor "$refval" "$head" 2>/dev/null; then
    echo "[drain] left $ref: it holds commits the reviewed head lacks"
  elif git -C "$PRIMARY" update-ref --no-deref -d "$ref" "$refval"; then echo "[drain] deleted $ref"
  else echo "[drain] left $ref: it moved while being deleted"
  fi
done 3<"$wt_list"
```
Every `left` line is reported to the operator, and the drain does not touch what
it names again.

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

`scripts/drain/check-scope.sh` answers a *different* question with the *same*
two ingredients — this matcher and this `--no-renames` diff — so that "inside
the declared surface" and "touches a protected path" can never drift apart:
one glob implementation, one diff shape, two questions.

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

<!-- DEFERRED: AB#827 (SR-19) -->
```sh
# 1. everything committed in the worktree
[ -z "$(git -C "$WS" status --porcelain)" ] || exit 1

# 2. the diff is exactly this item's scope — CHECKED against the surface this
#    item declared, not eyeballed. Exit 3 = excess (the item stops here, and so
#    does any in-flight track the excess intersects); 65 = the comparison could
#    not be made, which is never the same answer as "clean".
bash scripts/drain/check-scope.sh --worktree "$WS" --base "$base" \
  --item "AB#${id}" --conflict-map "$map"

# 3. publish the local branch (plain git — see the note below)
git -C "$WS" push -u origin "$branch"

# 4. propose, with an explicit base and the body in a FILE
bash "$FORGE" propose_change "$branch" --base "$base" --title "$title" --body-file "$body_file"

# 5. WAIT for the checks — a BOUNDED poll. Step 6 does not run until the
#    verdict is passing. pending and none (none is what "CI not started yet"
#    looks like right after propose) are re-polled until the deadline; still
#    pending/none then (a broken policy, a never-triggered workflow) is a STOP
#    for the operator, never a pass. failing is a red bar => back to 2c, not
#    into the queue; anything unreadable is not a pass. Capture, then test —
#    never gate on a pipe. (Observed AB#640 / PR 152: enqueued while its
#    required `quality` check was already red, gated twice (~25 min), ejected
#    at land.)
deadline=$(( $(date +%s) + ${CHECKS_WAIT_SECS:-1800} ))
while :; do
  checks_json="$(bash "$FORGE" get_checks "$proposal_id")" || exit 1
  verdict="$(jq -r '.verdict // "unreadable"' <<<"$checks_json")"
  case "$verdict" in
    passing) break ;;
    pending|none)
      [ "$(date +%s)" -lt "$deadline" ] || { echo "STOP: checks still $verdict after the wait — hand to the operator" >&2; exit 1; }
      sleep 30 ;;
    failing) echo "red bar: back to 2c" >&2; exit 1 ;;
    *) echo "unreadable verdict '$verdict' — not a pass" >&2; exit 1 ;;
  esac
done
bash "$FORGE" get_reviews "$proposal_id"

# 6. OFFER the change to the integration queue. It refuses a reviewer's veto,
#    and a review it cannot read, and says which.
bash scripts/forge/queue.sh enqueue "$proposal_id" --work-item "AB#${id}"

# 7. integrate. The queue negotiates its own mode from the platform's declared
#    capabilities, and reports the one in effect. The mandatory gate defaults to
#    the TRACKED ARTIFACT (scripts/queue-gate.json -> the host-valid
#    verification bar), so NO gate need be exported — an unset FORGE_QUEUE_GATE
#    resolves the governed default. Set it only to OVERRIDE, which the queue then
#    announces loudly and records — see § Configuration.
bash scripts/forge/queue.sh integrate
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

High-risk landing actions (merging to main, permanent deletes, force-push) are
gated behind explicit human approval via `permissions.ask` — see
`docs/security.md` § "Enforced approval for high-risk actions" for the
gate list, escalation sequence, and the routine actions that stay autonomous.

**Mock forge with no remote: the default-branch mirror is an operator step.**
This applies only when `forge.env` declares `FORGE_PLATFORM=mock` **and** `git
remote` is empty. Mock with a remote configured is a misconfiguration — STOP and
report it, never take this path; any non-mock platform with no remote hits the
existing STOP above. In that one case the proposal is landed on the mock forge
(`queue.sh outcomes` reports `merged`, or — in a repo that ships no `queue.sh` —
the mock forge's land outcome is `landed`), and the default branch is then
advanced by a local squash-and-fast-forward mirror. That fast-forward **is** a
merge to the default branch, so it belongs to the operator like every other
merge to main: the drain never runs it (an auto-mode classifier denies it as a
CI bypass, and is right to). The drain writes the commit message to a file and
hands the operator this command, with every `<…>` filled in literally:

```sh
git switch -c land/<slug> <default> && git merge --squash <reviewed-sha> \
  && git commit -F <message-file> && git switch <default> \
  && git merge --ff-only land/<slug> && git branch -d land/<slug>
```

Squash the **reviewed SHA**, never the branch name (a later push to the branch
must not ride along), and take the message from a file, never an item title
pasted into argv. Then the item STOPs — it is handed to the operator, not waited
on, and under `--auto` it is reported as *landed on the forge, mirror pending*.
The STOP keeps the item's claim (state stays `InDevelopment`) and its marker, and
holds every later item in the same track (they build on the unmirrored result);
it is **not** the §3 blocked-item release — the change has already landed on the
forge, so the item is never returned to `New`. Write-back (§ 2g) resumes only
once the drain has itself confirmed `git diff <reviewed-sha> <default> -- <files>`
is empty, where `<files>` is `git diff --name-only <base> <reviewed-sha>` — taken
from git, never from the completion report's `changed_files` — so the check is
scoped to the item's own files and another track's advance of the default branch
does not stall it. (LF PoC drain, 2026-10-04/05: the drain attempted both mirrors itself, was
denied both times, and stalled mid-item.)

**The one sanctioned force-push is a track rebase.** A track's items build on
each other (`parallel.md` § Inside a track), so re-basing a track branch onto an
advanced base and force-pushing it is the single expected force-push in this
flow. It still passes through the `permissions.ask` gate: when the classifier
trips on that force-push, the trip is **expected-and-approved** — a human clears
it at the gate — not a signal of an out-of-process push. Any other force-push is
not sanctioned and stays a genuine stop.

### Never gate on a piped command's exit (AB#544)

`cmd | tail && next-cmd` (or `| head`, or a process substitution `<(cmd)` feeding
straight into a `while`/`if`) tests the exit of the **last stage of the
pipeline** — `tail`/`head`/the substitution's reader — not `cmd`'s own exit.
`tail` and `head` exit 0 whether or not the command upstream of them failed.
This is not a one-off: the PR that closed AB#544 merged RED because the
code-host status check was piped into `tail` and the merge was chained off
that with `&&` — read as "checks passed, merge" when the checks had actually
failed. (The exact call that shipped is `scripts/forge/github.sh`'s comment at
the fix — search it for "pr checks" if you want the verbatim history; it is
not reproduced here because that literal call belongs behind the forge port,
not in a doc.) The same defect class recurred in `query_stale_claims` (piped through a process substitution
straight into a `while` loop, so a board error silently read as "no stale
claims" — see `board-ops.md` § Stale-claim detection and reclamation for the
corrected form), and again in the board-ops claim loop. Anywhere this flow
gates on a command's success — step 5's `get_checks`/`get_reviews`, and
anything deciding whether to run step 6 (`enqueue`) or 7 (`integrate`) —
**capture the command's own output into a variable and test `$?` on that
command**, never on a pipe's downstream stage:

```sh
# WRONG — tests tail's exit, not status_cmd's. This is AB#544's shape,
# verbatim (with status_cmd/land_cmd standing in for the real port calls —
# see the note above on why the literal call is not reproduced here), and it
# merges on a red build.
status_cmd | tail && land_cmd

# RIGHT — capture the real command, test ITS exit, THEN look at the output
out="$(status_cmd 2>&1)" || { echo "STOP: checks failed (exit $?)" >&2; exit 1; }
printf '%s\n' "$out" | tail
land_cmd
```

If a pipeline's own **combined** exit is genuinely what a step needs (rare —
almost always the producer's exit is the one that matters), set `set -o
pipefail` explicitly in that shell and say why in a comment; do not rely on the
default last-stage-only behavior and do not assume a reader inherits it from a
caller's shell options.

`scripts/validate-config.sh`'s "Piped commands are not gated on directly
(AB#544)" gate statically scans `home/skills/drain/` and `home/hooks/` for the
AB#544 shape — a pipe to a masking stage (`tail`, `head`, `cat`, `tee`, `sed`,
`awk`, `grep`, `wc`, `tr`, `sort`, `uniq`), or `<(`, immediately preceding `&&`
and this repo's real landing vocabulary (`land_proposal`, `land`, `enqueue`,
`integrate`, `merge`, `commit`, `push`) — and fails the build on it. It is a
narrow static check, not a substitute for this convention; disclosed gaps a
reviewer still has to catch by eye, none of which the scan can see:
- a capture that discards its own `$?` (reads as compliant to the pattern);
- code that assumes `pipefail` is on without setting it explicitly;
- the masking pipe and its `&&` split across a `\` line-continuation, or
  wrapped onto a second physical line — the scan is line-based, so anything
  that does not put both halves of the shape on ONE line evades it;
- a masking stage outside the enumerated list above (any other command whose
  own exit is what a caller sees, e.g. a custom filter script).

## The integration queue (AB#516 / REQ-512)

`scripts/forge/queue.sh`, in the repository being changed. It is not an adapter
and not a port operation: it sits **above** the forge port and calls it, and it
has **no `~/.claude` fallback** — unlike a port, it runs the *project's own*
mandatory gate, so a copy from somewhere else would be gating the wrong thing.
Steps 6–7 replace what used to be a direct landing call, and the port's landing
operation is now called only from inside the queue — `validate-config.sh`
§ *Integration queue: nothing lands outside it* fails the build on any other
call site, whether it spells the call with a path, with a variable, or by
sourcing the port and calling `land_proposal` bare.

**Why the drain can no longer land directly.** The port's landing gate makes
*one* landing safe. It gates the proposal's **own head**, which is a statement
about a base that may have moved since — and with parallel dispatch it usually
has. Only the queue gates the **prospective merged result**: base tip + every
change in the unit, rebuilt at integration time. A pass recorded against a base
that has since advanced is discarded and re-gated, not reused.

```sh
bash scripts/forge/queue.sh status     # queued changes, order, mode in effect
bash scripts/forge/queue.sh mode       # just the negotiated mode
bash scripts/forge/queue.sh outcomes   # the ledger: merged / enqueued / rejected
```

`status` answers **while `integrate` is running** — readers never take the
queue's writer lock — so a stalled integration is inspectable rather than
opaque.

**One queue per repository, not per worktree.** The state file lives beside the
**common** git directory (`<main checkout>/.claude/integration-queue.json`), so
every linked worktree of the same repository offers changes to the *same* queue
and contends for the *same* writer lock. That is the point: N parallel runners
in N worktrees are what batching is for, and a per-worktree file would give
each of them a private queue that batches with nobody.

**What the base is resolved against.** Before each gate execution the queue
runs `git fetch origin` and resolves the base and every source branch to
**commit ids**, which is what the builder is handed. `origin/<base>` wins over
a local branch of the same name: what merges is what the code host has, not
what this checkout has not pushed yet.

### Eligibility: the same bar the landing gate applies

`enqueue` refuses a proposal whose review verdict is `changes_requested`, and
one whose reviews **cannot be read** — the two refusals `land_proposal` makes
(`docs/forge-port.md` § The landing gate). `none`, `pending` and `approved` are
accepted, exactly as the port accepts them. The queue deliberately does **not**
invent a stricter code-host bar: on a repository whose ruleset requires zero
approving reviews every change reports `none`, and refusing those would block
everything while enforcing a review nobody configured. The mandatory review in
this process is the **local 2e battery** that runs before the change is
proposed at all. Checks are not part of this eligibility: they are **waited on
before enqueue** (§ Publishing, step 5), and `enqueue` itself gates on reviews
only.

**Overriding a review on evidence is recorded, never silent.** A `reviewer`
REQUEST-CHANGES can rest on a factual error (observed: a claim that Stories never
carry `Custom.targetComponentID`, disproven live — such Stories exist and were
excluded). When the operator overrides such a finding, the override is
**auditable**: the disproving evidence is written back as a review resolution on
the proposal itself — the finding quoted, the evidence that falsifies it, the
operator's decision — and only then is the review re-resolved so `enqueue` sees a
verdict other than `changes_requested`. The veto is lifted by disproving it on
the record, where the next reader can check the reasoning; never by a quiet
re-enqueue and never by an environment flag.

### The proposal can change while it waits

A queued proposal is re-read at landing time. If it was **retargeted** to a
different branch, or is no longer **open**, it is ejected with that reason
rather than landed: everything the gate proved is a statement about this change
going onto *that* base, and both are the code host's to change after the fact.

### Modes, negotiated from declared capabilities

| The platform declares | Mode |
|---|---|
| a native merge queue that batches | `native-batched` |
| a native merge queue that does not batch | `harness-batched` |
| no native merge queue | `harness-batched` |
| batching disabled (`FORGE_QUEUE_BATCHING=off`) or unsafe | `serialized` |

Never inferred from the vendor's name; always read from
`get_capability native_merge_queue` / `batched_merging`, and **always
announced**. An undeclared native queue is never attempted. The modes differ
only in how many changes share one gate execution — never in *whether* the
gates run.

### Configuration

`forge.env` is parsed as data and accepts coordinate keys only, so none of
these can live there — deliberately, because `FORGE_QUEUE_GATE` is *executed*.

- **The mandatory gate is a TRACKED ARTIFACT, not an env var (AB#551).** The
  default gate is declared by `scripts/queue-gate.json`
  (`{"schema":"queue-gate/v1","gate":"bash \"$FORGE_QUEUE_REPO/scripts/drain/verification-bar.sh\""}`),
  a committed file **protected in `.claude/gate.json`** so changing the bar a
  merge is gated on is itself a governed, work-item-scoped edit — not an
  unprompted choice by whoever exported a variable. The queue **schema-validates
  it on load and FAILS CLOSED** (exit 65) when it is missing or malformed: a
  queue that cannot read its mandatory bar refuses to integrate rather than
  running no gate. With nothing overridden, an **unset `FORGE_QUEUE_GATE` Just
  Works** — the drain's own landings rely on this. The gate references the bar
  through **`FORGE_QUEUE_REPO`** — the trusted worktree the queue exports — so
  the *trusted* copy runs even though the gate's cwd is the untrusted merged
  tree (a bare relative path would run the tree's copy, the AB#594 F1 trap).
- **`FORGE_QUEUE_GATE` — optional OVERRIDE.** When set, this command is the gate
  **instead of** the tracked artifact, run with the working directory set to the
  prospective merged tree. The override is **announced loudly** (`OVERRIDE: …`)
  and recorded in every `gate_runs[]` entry (`gate_source:"override:env"`,
  `gate_overridden:true`), so an override is visible and auditable, never
  silent. Whichever source it came from, the gate is **announced verbatim**
  before it first runs and recorded with every result.
- **`FORGE_QUEUE_GATE_FILE` — optional override of the artifact PATH** (default:
  `scripts/queue-gate.json` beside `queue.sh`). Pointing it at another artifact
  is itself a loud, recorded override (`gate_source:"override:file:<path>"`); the
  file is still schema-validated and still fails closed.
- **`FORGE_QUEUE_GATE_ENV`** — names of extra variables the gate may see. The
  gate runs under `env -i` plus an allowlist (`PATH`, `HOME`, `TMPDIR`, the
  locale, `FORGE_QUEUE_*` except `FORGE_QUEUE_STATE`), because it **executes
  code from changes nobody has merged yet** — in a batch, EVERY queued change's.
  The scrub is the first half; **containment** (below) is the second. Be precise
  about what each buys:
  - **the scrub removes** — every exported variable not on the allowlist: API
    tokens, `SSH_AUTH_SOCK`, whatever the drain or your shell exported.
  - **containment removes the file-backed hole the scrub left** — the gate runs
    with `HOME` (and the `XDG_*`/`GNUPGHOME` vars) pointed at a **throwaway empty
    dir**, so credentials reached through `$HOME` are unreachable: `~/.claude`
    (incl. `secrets.env`), `~/.azure`, `~/.ssh`, and `gh`'s config/keyring.
    **`gh auth status` FAILS inside the gate.** The throwaway `HOME` is seeded
    with a *benign* `~/.gitconfig` (an identity + safe defaults, never a secret)
    so `git` — the clone and any commit the bar makes — still works.
- **`FORGE_QUEUE_CONTAINMENT`** — the mechanism, declared and announced. Values:
  - **`sandbox-exec`** (auto-selected on macOS) — throwaway `HOME` **plus**
    `/usr/bin/sandbox-exec` with a profile that `(allow default)` then **denies
    read/write to your real credential stores by ABSOLUTE path**: the primary
    creds (`~/.ssh`, `~/.claude`, `~/.azure`, `~/.aws`, `~/.gnupg`, `~/.config/gh`,
    `~/.config/gcloud`, `~/.netrc`) **and** the secondary file-backed stores a
    gate could read without knowing any path — `~/.git-credentials` and
    `~/.config/git/credentials` (`credential.helper=store` PLAINTEXT PATs),
    `~/.npmrc`, `~/.docker/config.json`, `~/.kube/config`, `~/.pypirc`,
    `~/.terraform.d/`, plus the login keychain DB file `~/Library/Keychains`.
    The deny is applied under both your `$HOME` and your passwd-DB home, each
    canonicalised, and each store's symlink target denied too. `sandbox-exec` is
    Apple-**deprecated but functional**; it is the strengthened layer, not the
    floor — **`throwaway-home` is the floor** and is what a future container/
    namespace mechanism would replace on other platforms. This closes the
    non-macOS residual below.
  - **`throwaway-home`** (auto-selected off macOS) — throwaway `HOME` only.
  - **`none`** — no containment. The queue **FAILS CLOSED to `serialized`** (each
    gate then runs only its own change's code) and announces it loudly; it never
    runs a **batch** uncontained. Auto-selection never yields `none` (a throwaway
    `HOME` needs only `mktemp`); it is only ever a value you set here.

  A bad value **fails closed** (config error, exit 65) — the mechanism is never
  guessed. Setting this is a loud, recorded choice; it can only weaken TO a
  declared-and-warned floor, never silently disable containment.

  **What containment does NOT do** — honesty, same discipline as the scrub:
  - It bounds what the gate can **read**; it is **not a jail**. `sandbox-exec`
    uses `(allow default)`, so only the enumerated stores are denied — the rest
    of the filesystem, the **network**, and the process table are not. The
    **macOS login keychain over securityd** (the mach bootstrap, as opposed to
    the `~/Library/Keychains` DB file, which IS denied) is out of scope for an
    `(allow default)` profile; most keychain items are ACL-gated, and the tokens
    this feature is about are file-backed and covered above.
  - Under **`throwaway-home` alone** (no `sandbox-exec`, i.e. off macOS), only the
    **`$HOME`-relative** route is closed. This bypass is **trivial and universal,
    not a corner case**: a gate does not need to hardcode anything — **any
    passwd-DB home resolution** (`getpwuid`/`getent`, `ssh`'s own home lookup,
    Python's `os.path.expanduser`/`pwd.getpwuid`) returns your real home
    generically, and an absolute read from there is not blocked. `sandbox-exec`
    closes it (it denies by absolute path); **nothing on a non-macOS host
    currently does** — so off macOS, treat `throwaway-home` as "secrets are not
    hidden from a gate that wants them", and queue accordingly.
  - It does not make the gate **safe** to run arbitrary code — **queue only
    changes you would be willing to run.**
- **The gate must be HOST-VALID and NON-SELF-REFERENTIAL.** The tracked default
  already satisfies both (it *is* `verification-bar.sh`, referenced through
  `FORGE_QUEUE_REPO`); this matters when you OVERRIDE. It runs on the machine
  performing the integration and its exit status is taken at face value — a gate
  that cannot run reads as a change that failed the bar and is ejected as a
  **false negative**. Two ways this bit in the AB#516 dogfood:
  - **Host tooling the gate assumes exists.** `bats --jobs N` needs GNU
    `parallel`; on a host without it, bats fails closed (0 tests, exit 1) and
    the change is ejected as if the gate found a real failure. Do not put
    parallelism the host may lack into the gate. Rather than hand-rolling one,
    the Operator (in their own terminal — see below) points `FORGE_QUEUE_GATE`
    at the drain's own host-valid bar — `scripts/drain/verification-bar.sh`
    (AB#594) — which is also the tracked default: it detects `parallel` and selects
    `bats --jobs N` or serial `bats` accordingly, and otherwise mirrors the CI
    bar. `bash scripts/drain/verification-bar.sh bats-jobs-args` prints the
    spelling it would use on this host. Reference it by **absolute path from
    your own (trusted) worktree** — `FORGE_QUEUE_GATE="bash $(git rev-parse
    --show-toplevel)/scripts/drain/verification-bar.sh"` — not a relative path:
    the gate runs with cwd set to the prospective merged tree, so a relative
    path would execute the *tree's* copy of the bar, which a change could
    rewrite to pass itself (AB#594 security review, F1).
    <!-- DEFERRED: AB#732 — quote this path -->
  - **The queue's own suite, with the real gate in env.** The allowlist above
    passes `FORGE_QUEUE_*` through, so `FORGE_QUEUE_GATE` is visible to whatever
    the gate executes. A gate of `bats tests/` therefore re-runs
    `tests/harness/integration-queue.bats`, which re-invokes the queue *with the
    real gate inherited* — nested integrations, each running the full bar. Scope
    the gate so it does not execute the queue's own tests, or unset
    `FORGE_QUEUE_GATE` for that suite. (The env-leak itself is filed as a
    queue-code follow-up; this note keeps the operator's gate out of the trap
    meanwhile.)
- `FORGE_QUEUE_BATCHING=off` forces `serialized` — an Operator setting: the
  runtime-currency hook refuses it as an inline prefix on the integrate (only
  `FORGE_QUEUE_CONTAINMENT`, `FORGE_QUEUE_MAX_BATCH` and
  `FORGE_QUEUE_LOCK_TRIES` are accepted inline). `FORGE_QUEUE_MAX_BATCH`
  caps a harness batch (default 8). `FORGE_QUEUE_STRATEGY` defaults to squash.
- `FORGE_QUEUE_STATE` overrides the state file's location.
  `FORGE_QUEUE_LOCK_TRIES` (default 3000 ≈ 10 min, 0.2s apart) is how long a
  second runner waits for the writer lock — the lock is held across a whole
  gate execution, so raise it when the gate is slow rather than treating
  contention as a failure. A refusal names the holder's pid and host; if that
  holder is **dead**, remove the lock as the message says. A subtler case has
  bitten (AB#516): a background `integrate` can **outlive the session that
  launched it** — the shell keeps running, re-parented — and go on holding the
  lock while nobody drives it; the lock's release trap never fires because the
  process is still alive. Then the holder pid is **live but orphaned**: confirm
  it belongs to an ended session, terminate it, and only then remove the lock.
  A stale holder is not always a dead one — this is the queue-lock analogue of
  the stale-worktree-claim class `parallel.md` § One writer per workspace
  governs for the marker.

**Overriding the gate is an Operator step, not an agent's.** By default nothing
needs setting (the gate comes from the tracked artifact). An agent session
cannot override it: an `export` does not persist across Bash tool calls, and the
runtime-currency hook refuses a gate-steering prefix (`FORGE_QUEUE_GATE`,
`FORGE_QUEUE_GATE_FILE`, `FORGE_QUEUE_REPO`, …) on the integrate. If the gate
must be overridden, the **Operator** does it in their own terminal. The only
prefixes an agent may put on `bash scripts/forge/queue.sh integrate` are the
queue's inert tuning settings — `FORGE_QUEUE_CONTAINMENT`,
`FORGE_QUEUE_MAX_BATCH`, `FORGE_QUEUE_LOCK_TRIES` — and because an inline
prefix makes the command miss the prefix-matched `permissions.ask` entries in
`home/settings.base.json`, the hook raises the confirmation prompt itself for
any prefixed integrate.

**Resolved (AB#551): the mandatory gate is now a tracked artifact.** Earlier
the gate was whatever `FORGE_QUEUE_GATE` was exported to — chosen unprompted by
whoever exported it, with `gate_runs[].gate` only an after-the-fact audit
record. The default is now read from the committed, schema-validated
`scripts/queue-gate.json` (protected in `.claude/gate.json`), validated on load
and **failing closed** when missing or malformed. `FORGE_QUEUE_GATE` remains a
**loud, recorded override** (`OVERRIDE: …` on stderr,
`gate_source`/`gate_overridden` in the ledger), so an override is *prevented
from being silent* rather than merely detectable afterwards. The prompt on
`queue.sh integrate` still covers the invocation, but the bar it runs is now a
governed artifact by default, not an environment variable.

### Exit codes, and what the drain does with them

| Exit | Meaning | Drain action |
|---|---|---|
| `0` | everything queued was integrated | write back as delivered (§ 2g) |
| `3` | `enqueue` refused the change | the reason is on stderr; back to 2c |
| `4` | integration finished with **ejections** | read `outcomes`; every `rejected` id is **NOT delivered** |
| `64`/`65` | usage / the tracked gate artifact is missing or malformed (fail closed) | STOP and hand the step to the operator |
| `65` (from the **gate**) | gate configuration error: the gate exited 65 because the **host** cannot run the bar — e.g. `verification-bar.sh` found no bats, or not the pinned version (AB#661) — and the queue's own trusted `bats-version-check` corroborated it (§ When a batch fails). The unit stays **queued**, nothing is ejected or recorded as rejected, `gate_runs[]` records verdict `config-error`, and stdout carries the run summary with `config_error: true` | **systemic** (like a red base): STOP and hand to the operator to fix the host, then re-run `integrate`. Still read `outcomes` for anything an earlier round of the same run landed or ejected |

**An ejected change is never written back as delivered.** The queue records
`{"outcome":"rejected","reason":…}` against the work item id and deliberately
does not touch the board itself — a forge-side component reaching into the
board port is the boundary violation both contracts exist to forbid. The drain
reads `outcomes` and writes the rejection, and the reason, back to the source.

### When a batch fails

The queue takes units in **queue order**: up to `FORGE_QUEUE_MAX_BATCH`
*consecutive* entries from the head that share the head's target branch,
stopping at the first entry targeting anything else. `[A→main, B→release,
C→main]` integrates `[A]`, then `[B]`, then `[C]` — never `[A, C]` ahead of the
change that was offered before them.

The queue narrows a failing batch (halving, re-gating) until the offender is a
single change, ejects **only** that change, and the rest stay queued and keep going.
If every narrowed subset passes on its own, the failure is an interaction
between changes and there is no single offender: the queue says so and
**degrades to serialized**, which localizes it to the change that actually
cannot go on top. That degradation is announced and written into the queue
state — never left for a reader to infer from behaviour.

A gate that exits **65** claims the host cannot run the bar (AB#661), which
would say nothing about any change. Because the gate ran the merged tree's
code, the queue does not take that claim on trust: it re-runs
`verification-bar.sh bats-version-check` itself, from the **trusted** worktree
(`FORGE_QUEUE_REPO`), outside the tree, with the gate's exact environment and
under the gate's containment — the same throwaway `HOME`, the same
`sandbox-exec` profile when the gate had one — so the two runs differ only in
cwd and command. Only if that check also exits 65 is the run a **gate
configuration error**: the queue does
not narrow, ejects nothing, returns the unit to `queued`, prints the check's
output (the pin value and the absolute file it came from) and stops with exit
65 plus a JSON summary flagged `config_error: true` (§ Exit codes) — the same
refusal whether it happens on the unit's own gate or on a narrowing re-gate. An
**uncorroborated** 65 (the check passes, or there is no trusted bar) is
recorded as `fail` and narrowed/ejected like any red gate, exactly as before
AB#661. So a gate cannot buy "left queued" by exiting 65 on a healthy host. The
tracked bar also exits 65 only from its own bats-version check and maps every
failing step to 1, because those steps run the tree's own code. Because the
check shares the gate's containment, a `HOME`-dependent bats (a `~/…` `PATH`
entry, a shim under `$HOME`) and a `sandbox-exec` that exits 65 on an
unparsable profile both fail identically in the two runs, so both are
corroborated configuration errors rather than ejections. One residual remains,
owned by **AB#725**: the reference is the trusted worktree and the host state
the check runs against, so **state written by an earlier gate run** — a pin or
bar edited in the trusted worktree, a binary planted in a `PATH` directory —
still corroborates. The output names the pin value and its absolute file so a
wrong one is visible.

**Bumping the bats pin.** `BATS_PINNED` / `BATS_PINNED_SHA` live in
`scripts/lint-shell.sh`. CI reads them from the tree it runs on, but the queue
gate reads them from the bar's **own** (trusted) copy — deliberately, so a
change cannot choose the bats that judges it. A pin bump is therefore gated
with the **old** pin unless the trusted copy already carries the new one (the
AB#594 trust model: the trusted copy judges). The sequence: install the new
bats on the integrating host; then run `integrate` from a **trusted worktree at
the current base whose only difference from it is the two pin lines** — verify
with `git diff <base>` that nothing else differs — **never from the bump branch
itself** (that would let the branch's other bytes become the trusted bar that
judges it). Every host's bar flips to the new pin as it pulls the change, and
any host still on the old bats then stops with exit 65 (fix the host) instead
of ejecting changes.

## Verification tiers (AB#540)

Full 30-minute local bars per fix round do not scale: the item's own measured
baseline put ~25 full runs in one batch down to this policy alone. A fix
round driven by a 2e finding re-verifies only the file(s) tied to the
finding (SKILL.md § 2e); the full bar stays mandatory at 2d's first pass and
again at 2f, immediately before push — a red bar at 2f means back to 2c-2e,
never a silent patch on top of an already-reviewed diff. One exception widens the
tier rather than narrowing it: when the diff is non-empty but the grep-derived
`tests/**` set is empty, that is a **traceability gap** — no test names the
changed code — so the tier escalates to the full bar and the missing coverage is
flagged, never treated as a green fix round (SKILL.md § 2e).

**Why 2f still runs the full bar even though landing is gated.** Since the
`protect-main` ruleset (PR required, `quality` a required status check, no
bypass actors, squash-only), a red PR can no longer merge — but 2f runs
*before* the PR exists. Catching red there, in the worktree, is strictly
cheaper than opening a PR, waiting on the required check, and finding out on
GitHub's dime; the ruleset is the mechanical backstop for landing, not a
substitute for verifying before publishing.

### Staggering across concurrent tracks (AB#529)

Parallel dispatch (`parallel.md`) reconciles with the policy above in one
sentence: **concurrency may delay a verification run; it may never substitute a
narrower one.**

Concretely, nothing above changes when tracks run concurrently. Each item's bar
is exactly what it would be in a serial drain — the full bar at 2d's first
pass, the fix-round tier for a round driven by a 2e finding, the full bar again
at 2f immediately before push. Staggering is a decision about *when* those runs
execute: when several tracks would start a heavy bar at the same moment, run
them one after another rather than together. A queued run is still that item's
whole bar when it starts.

Two things this does **not** license, because both were the cheap
mis-readings waiting to happen:

- **"The other track just ran the full bar, so this item can run the tier."**
  No. The tier is scoped to a *finding in this item*, never to what another
  worktree proved about a different diff on a different base.
- **"Several tracks are in flight, so run the narrow bar and let the
  integration queue catch the rest."** No. The queue gates the *prospective
  merged result* — a different question from "is this item green" — and its
  existence is why 2f's bar is cheap to run *before* the proposal exists, not a
  reason to skip it.

This closes the coordination note this section used to carry.

### The container parity lane (a named step, not reviewer memory)

Pre-push, any diff touching `home/hooks/` or `scripts/` runs the shell parity
lane as a **named step run manually pre-push** — a repeatable, written-down
procedure rather than something a reviewer remembers to ask for (a CI job that
would enforce it automatically is deferred — see the AB#545 handoff): `shellcheck`
and `bats` under the **pinned containers** (`koalaman/shellcheck-alpine` and
`ubuntu:24.04`), plus `/bin/bash -n` on every touched script. The container half is load-bearing: it pins the shell to CI's
bash 5 + GNU coreutils, which the host's bash 3.2 cannot stand in for —
constructs that abort on only one of the two are otherwise invisible. A diff in
those paths is not push-ready until this step has run green; do not carry it in a
reviewer's head.
