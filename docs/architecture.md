# Architecture: the v2 harness

A concise map of the dotfiles-claude harness after the v2 clean-sheet redesign
(Epic 491). The harness is **personal-first**: everything ships as user-scoped
config projected into `~/.claude/`, governed by mechanisms rather than prose.

## Shape

```
home/                    # projected into ~/.claude/ from a release by scripts/install.sh
├── CLAUDE.md            # global config — a short pointer list, line-capped
├── settings.base.json   # the shipped permission/sandbox source of truth
├── agents/              # 5 specialists, dispatched by classification
├── hooks/               # governance mechanisms, wired in settings.base.json
└── skills/              # processes, invoked by name
scripts/                 # board port, forge port, validators, install, drain helpers
tests/                   # requirements/ (REQ-*) + harness/ (mechanism conformance)
docs/                    # this map + the references that survive as contracts
```

## Releases, not workspaces, are in effect

The harness sessions run is a **published release** (REQ AB#1029, AB#1045),
never a clone of this repo. `scripts/install.sh --release <tag>` verifies the
tag is published (it names the same commit on `origin` and is reachable from
`origin`'s default branch), exports its tree into a release store outside every
checkout and outside `~/.claude`, and points `~/.claude` at it:

```
~/.claude-harness/                 # the store ($CLAUDE_HARNESS_STORE overrides)
├── releases/<tag>/                # the tag's tree, no .git
│   └── .release.json              # tag, commit, tree, sha256 of every file
├── current  -> releases/<tag>     # the release in effect
└── previous -> releases/<tag>     # what --rollback puts back
~/.claude/{CLAUDE.md,agents,hooks,boards,templates,skills/*,forge/*}
                                   # links through ~/.claude-harness/current/…
```

Putting a release into effect is one rename of `current`, after the staged
release has been verified against its tree and judged against the machine, so
an interrupted rollout leaves the previous release whole and a rollout rewrites
no existing link in `~/.claude`. `install.sh --check` judges the machine
against the store's manifest and names the release in effect, giving the same
answer from every clone; what describes a clone (its `core.hooksPath`, runtime
leftovers in its tree) is `install.sh --check-workspace`'s. No flag, environment
variable or setting puts a workspace into effect, and `--check` fails on any
installed artifact that resolves into a git checkout. A change is exercised by
running its tests from its workspace, and reaches sessions only by being
released and rolled out.

## The loop

Work is tracked on a board (Azure DevOps, or any platform behind the board
port) and flows **plan → refine → drain → release**:

- **`/refine`** turns intent into Requirements (BDD acceptance) and Stories
  (the *how*), on the deterministic tracking-mode ladder (board → plan file →
  ephemeral).
- **`/drain`** owns the execution loop — classification, dispatch to a
  specialist, the independent review battery, and landing through the
  integration queue. It replaced the retired `orchestrator` agent (AB#502).
- Specialists (`implementer`, `test-writer`, `debugger`, `reviewer`,
  `security-reviewer`) consume a Story via the handoff contract and report back
  via the completion-report block.

## Governance is mechanism, not prose

Every rule is either a **gate at the moment of action** (a hook in
`home/hooks/`, or a section of `scripts/validate-config.sh` run in CI) or an
**invariant about the harness's own config** that a validator checks. Hooks
enforce tracked-edit context, default-branch protection, and session context;
`validate-config.sh` enforces that the shipped config still hangs together
(JSON validity, agent/skill frontmatter, dispatch targets exist, the board/forge
ports agree with their contracts, and this README's component inventory is
current).

## Reference documents

- [`security.md`](security.md) — the Zero Trust model (R1–R9).
- [`board-port.md`](board-port.md) — the board abstraction and per-project process profile.
- [`board-audit.md`](board-audit.md) — the on-demand board-hygiene audit (`/audit-board`).
- [`work-item-schema.md`](work-item-schema.md) — the Requirement/Story/RD model.
- [`forge-port.md`](forge-port.md) — the code-host (PR) abstraction.
- The `/drain` skill's own references live in `home/skills/drain/references/`
  (handoff, dispatch, change-flow, board-ops, parallel, smoke).
