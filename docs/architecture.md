# Architecture: the v2 harness

A concise map of the dotfiles-claude harness after the v2 clean-sheet redesign
(Epic 491). The harness is **personal-first**: everything ships as user-scoped
config projected into `~/.claude/`, governed by mechanisms rather than prose.

## Shape

```
home/                    # projected into ~/.claude/ by scripts/install.sh
├── CLAUDE.md            # global config — a short pointer list, line-capped
├── settings.base.json   # the shipped permission/sandbox source of truth
├── agents/              # 5 specialists, dispatched by classification
├── hooks/               # governance mechanisms, wired in settings.base.json
└── skills/              # processes, invoked by name
scripts/                 # board port, forge port, validators, install, drain helpers
tests/                   # requirements/ (REQ-*) + harness/ (mechanism conformance)
docs/                    # this map + the references that survive as contracts
```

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
