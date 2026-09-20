# Drain smoke test — the mock-board rehearsal

A **manual** ritual that runs the whole loop against a file-backed mock board in
a throwaway repo, with no network, no credentials, and nothing real to damage.
Run it after changing SKILL.md, the dispatch table, or the handoff contract.

**Why manual.** Agentic end-to-end runs stay OUT of PR CI: they are
non-deterministic and slow, and a flaky gate is a gate people learn to ignore.
CI proves the *deterministic substrate* (the mock adapter's port conformance, the
hooks, the installer); this ritual proves the *loop* that drives them. The two
together are the coverage; neither alone is.

## Preconditions

- The mock board adapter is installed (`BOARD_PLATFORM=mock`, state in
  `.claude/mock-board.json`, all port operations, no credentials).
- The forge port resolves to its mock adapter, so `propose_change` records a
  proposal instead of contacting a host. The forge port contract owns the name of
  its platform selector — set it the way that contract documents, mirroring
  `BOARD_PLATFORM`.
- `jq` on PATH. Without it the governance hooks are inert and step 7's override assertion
  is vacuous — it would pass because nothing was ever enforced.

## 1. Build the scratch repo

```sh
smoke="$(mktemp -d)/drain-smoke"
git init -q "$smoke" && cd "$smoke"
git commit -q --allow-empty -m "root"
git branch -M main
mkdir -p .claude
printf 'BOARD_PLATFORM=mock\nOPERATOR_ID=%s\n' "${OPERATOR_ID:-smoke@example.invalid}" > board.env
printf '{"protected":["src/**",".claude/gate.json"],"verify_allowlist":["grep"]}\n' > .claude/gate.json
mkdir -p src/core && printf 'seed\n' > src/core/seed.txt
git add -A && git commit -q -m "chore: scratch fixture"
```

Four deliberate choices in that fixture:
- **`protected: ["src/**", ".claude/gate.json"]`** — the toy items must edit a
  protected path, so the run exercises the marker → gate interaction instead of
  trivially avoiding it; and the gate protects itself (`change-flow.md`
  § Protect the gate file itself).
- **The target file sits at `src/core/seed.txt`, two levels deep, on purpose.**
  A fixture file at `src/seed.txt` would pass even against a *broken* trigger:
  an unquoted `$globs` makes the shell expand `src/**` to its depth-1 entries,
  which happens to include `src/seed.txt`, so the assertion succeeds for the
  wrong reason and the suite certifies a trigger that misses everything deeper.
  Depth ≥ 2 is what makes step 6's protected-path assertion meaningful.
- **`verify_allowlist: ["grep"]`** — step 3 runs `--auto`, and a headless drain
  refuses to execute any `verify_command` that is not allowlisted. Without this
  key both items are correctly BLOCKED and the run proves nothing about the
  loop. (Deleting the key is a worthwhile *second* run: the expected outcome is
  two blocked items, zero claims, and no worktrees.)
- **`OPERATOR_ID`** — the claim owner must be an identity, not a runner id.

## 2. Seed two toy items

Two, not one — a single item cannot show that the loop *loops*, that a claim is
released, or that the second item gets a fresh worktree and a fresh marker.

```sh
B=~/.claude/boards/port.sh
bash "$B" create_item Story "Add a greeting to src/core/seed.txt" State=New
bash "$B" create_item Story "Record the greeting's origin in src/core/seed.txt" State=New
bash "$B" query_ready          # expect both ids
jq . .claude/mock-board.json   # expect both items, state New
```

Give each item a `Verify` command that actually runs in the scratch repo and
matches the allowlist prefix above — `grep -q hello src/core/seed.txt`. A smoke run
whose verify step is unrunnable proves nothing about the verify step, and one
whose verify step is un-allowlisted never reaches it.

## 3. Drain

```
/drain --auto
```

`--auto` is correct here and only here: the backlog is a fixture you just wrote,
so it is pre-authorized by construction. Running without it is also a valid
rehearsal — of the batch gate itself.

## 4. Assert the board moved

```sh
jq -r '.items[] | "\(.id) \(.state)"' .claude/mock-board.json
```

**Expected: every toy item reads `Deployed`.** Anything still `New` means the
loop never claimed it; anything still `InDevelopment` means it claimed the item
and did not write back — the worst outcome of the three, because it leaves a
stale claim that a later drain has to reclaim.

Then assert the write-back carried the PR URL, not just the state:
```sh
jq -r '.items[] | .comments[]?' .claude/mock-board.json   # expect a proposal URL per item
```

## 5. Assert the proposals exist

Each item must have produced one proposal through the forge port, based on the
default branch:
```sh
bash "$FORGE" get_proposal <id>   # per proposal recorded by the mock adapter
```
Check each one's **base is `main`**. A proposal based on the previous item's
branch is the "merged ≠ landed" failure reproducing itself in miniature.

## 6. Assert the protected-path trigger fired

Both toy items edit `src/core/seed.txt`, which `src/**` protects — so the drain
must have run `security-reviewer` for each. Re-run the trigger by hand over the
item's branch and confirm it agrees:

```sh
. ~/.claude/hooks/lib.sh
globs=()
while IFS= read -r g; do
  [ -n "$g" ] && globs+=("$g")
done < <(git show "main:.claude/gate.json" | jq -r '.protected[]? | select(type == "string")')
git diff --name-only --no-renames main...<item-branch> | while IFS= read -r f; do
  hook_path_matches "$f" "${globs[@]}" && echo "protected: $f"
done
```

**Expected: `protected: src/core/seed.txt`,** and a `security-reviewer` verdict
recorded for both items. Run this from **inside the worktree** — that is the cwd
where a mis-quoted `$globs` would be pathname-expanded and silently report
nothing, and the depth-2 fixture path is what exposes it.

## 7. Assert zero gate overrides

```sh
grep -c '"event":"override"' ~/.claude/gate-log.jsonl
```

**Expected: no new override records for this run.** (Note the count before the
run and compare, rather than expecting zero overall — the log is append-only and
long-lived.)

An override means the loop hit the protected-path gate and *bypassed* it with
`CLAUDE_GATE_OVERRIDE=1` instead of writing the work-item marker. That is a
failure of the ritual even when every other assertion passes: it means the
drain's claim step is not actually unlocking the edit gate, and the run only
succeeded because the gate was switched off. Also scan for `"event":"deny"`
records from this run — a deny that was later worked around is the same defect
one step earlier.

## 8. Assert the worktrees were cleaned up

```sh
git worktree list                              # expect only the scratch repo itself
find . -name wi-context.json                   # expect no matches
```

A surviving marker is a live grant of protected-path access to whatever session
opens that worktree next.

## 9. Tear down

```sh
cd / && rm -rf "$(dirname "$smoke")"
```

## Recording the result

Note in the PR or the batch retro: the two item ids, their final states, the
proposal ids and their bases, and the override delta. "Smoke passed" without
those numbers is not evidence — it is a claim.
