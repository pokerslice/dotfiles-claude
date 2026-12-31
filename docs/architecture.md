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
tag is published (it is on the pinned origin, reachable from that origin's
default branch, a clone's tag of that name is the same commit, and so is the one
the store's own copy of that release, if it has one, was exported from:
`stored_commit`). The origin is the one the Operator pinned on
this machine with `install.sh --set-origin <url>`, before the first rollout: one
URL in `<store>/origin`, which the sandbox of an agent session cannot write. Every
rollout, rollback, repair and `--check` asks that origin and no other, and is
refused without a usable pin (`release_origin_url`); the URL a clone's config
names is compared with it, and a difference is a warning. A stored release
recorded under another origin is refused (`release_published`): after the pin was
changed, `--release <tag>` records it anew, for the release in effect too. The
tag and the default branch are fetched into a fresh, throwaway bare repository
(no clone config, hooks, commit-graph or on-demand fetching; the operator's own
global git config supplies credentials) in a private work directory inside the
store, and the reachability, the tree and every file are read from there, never
from the clone's object store (a clone with a replace ref, a grafts file or a
promisor remote is refused outright, and so is one that cannot be asked).
The tree is exported as stored (no filter or attribute applies), sealed
read-only, and `~/.claude` is pointed at a release store outside `~/.claude`,
outside the clone `install.sh` runs from and outside every other checkout that
does not ignore it (`store_resolve`). The release's own copy of `install.sh` runs
from no clone, whatever checkout lies around the store (`runs_from_release`): it
judges the store as a clone's copy does, refuses one inside any clone of the
harness, asks the pinned origin alone what a release's tag names
(`release_verify_origin_tag`), and refuses `--check-workspace`, which needs a
clone. It is the documented entry point; a clone's copy is for the first rollout. Run
without `CLAUDE_HARNESS_STORE` it works on the store it lies in, not on the
default one, and under the same refusals (`own_store`).

**Who does what.** A rollout, a rollback, a repair and `--check` run in two
halves, joined by `exec` (`handoff`, `put_into_effect` in `install.sh`):

| The copy that is started (a clone's, or a release's own) | The verified release's own copy, by `--put-into-effect` |
|---|---|
| resolves the store, takes the lock, makes the work directory | takes both over: they must name its own pid |
| finishes what a killed run left (`store_sweep`, `journal_recover`) | verifies its own directory again, against what was fetched and the pin (`release_verify_copy`) |
| asks the pinned origin; verifies the stored release, or exports it into a sealed staging directory | judges the machine and renders the settings (`preflight`) |
| reads `INSTALL_PROTOCOL` from the release as text, and refuses one that is not its own number, naming the installer that has it: the release's own copy in the store, or a fresh clone of the pinned origin at that release (`release_protocol_problem`, `protocol_way_out`) | moves itself into `releases/`, switches and projects, or undoes that |
| wires its own clone's `core.hooksPath` (`workspace_step`) | seeds secrets, registers the MCP server, gives `--check`'s verdict (`check_projection`) |

What passes between them is a fixed set of variables (`HANDOFF_VARS`), each checked
before it is used, dropped from the environment in every mode, and refused unless
the lock and the work directory are this very run's; `--put-into-effect` run by hand
has neither. The second copy starts under `bash -p`, without `BASH_ENV` or exported
functions. A kill between the halves leaves the earlier release in effect, and a dead
run's lock, staging and work directory for the next locked run to remove. No script of
a release is run that the run did not verify and hand over to: `--check` of such a one is
judged by the started copy, which says so, and fails. The one exception is the copy that
is started, which runs before anything verifies it. A dry run is no exception: it runs the
verified release's own copy too. The limit of all this is the first column: a
started copy that was changed can leave out any of it, and nothing in the second
detects that. An agent session can change a clone's; the store's own is sealed and
outside its sandbox's write list.

Every run that reads or writes the store, `--check` and every dry run included,
makes all its temp files in that work directory, never in the `$TMPDIR` it was
started with or anywhere else an agent can write: `run_work` in `install.sh`
makes the directory before the mode starts and points `TMPDIR` into it for every
child process. (The rendered settings are staged in `~/.claude`, beside the file
they replace, for the rename.) `TMPDIR` does not bind bash 3.2's own
here-strings and here-documents, which go to `/var/tmp` or `/tmp`: `install.sh`
holds none (a test in `tests/requirements/req-1029.bats`), and under a `bash`
older than 5 it does not run the release's governance resolver, which holds some,
and judges the installed skills at the top rung (`skills_resolve_severity`). A run
that cannot have a work directory is refused; only `--set-origin` creates the store.
One run goes without: `--dry-run --release` before any store exists. It names what
the first rollout would do, says that it did not ask origin or judge the release
and that the real run needs `--set-origin` first, and makes no file at all (`rehearse_first_rollout`).

The store:

```
~/.claude-harness/                 # the store ($CLAUDE_HARNESS_STORE overrides)
├── releases/<tag>/                # the tag's tree, no .git, read-only
│   └── .release.json              # tag, commit, tree, the pinned origin;
│                                  # path, blob id, sha256 of every file;
│                                  # target of every link
├── origin                         # the pinned origin, one URL, mode 0444 (no
│                                  # password: one is dropped or refused)
├── current  -> releases/<tag>     # the release in effect
├── previous -> releases/<tag>     # what --rollback puts back
├── .lock/                         # held by the one run changing the store
├── .install-work.*/               # a run's work directory (mode 700), removed
│                                  # when it ends; a killed run's is swept by
│                                  # the next locked run, a live run's is not
├── .switch                        # journal of a switch in progress
└── .unsealed                      # the one release a run has open for writing
~/.claude/{CLAUDE.md,agents,hooks,boards,templates,skills/*,forge/*}
                                   # links through ~/.claude-harness/current/…
```

Every finding about the release and the machine is made before the commit
point (the preflight, which also renders the settings), a projected artifact
the release does not hold included: a rollout, rollback or repair is refused on
it, and so is its dry run (but for the one before any store exists, which has
fetched nothing and says it did not judge that). What is projected is the
release's own map, so the way out is a release that
holds the artifact — never an `install.sh` from before the release store, which links
`~/.claude` into the clone it runs from. The commit point is
one rename of `current`; then the rendered settings replace `settings.json`
with one rename, the links are made (and links made for a release no longer
in effect removed), and `previous` is written. If any of that fails, or the
run dies, `current`, `previous` and `settings.json` are put back, and the
links in `~/.claude` as they were recorded before the commit point: nothing of
the old release is judged or run for that, and a link that cannot be put back
is named and fails the run. Two kinds stay as the switch left them: what the
old release projects itself stays on the store, and a link into a workspace is
not made again, wherever its text starts, whether or not it resolves today, and
also when it only passes through one, or cannot be followed (a workspace is told
by its `.git` entry, so a link into one that has since been removed is not
recognised). The path of the store itself does not count as one, though its
spelling may pass a symlink that lies in a checkout (`link_leads_to`).
A first rollout has no release to put back: the new one stays
in effect (nothing dangles), the run fails, and a plain run finishes it. A run killed outright leaves `.switch`,
which the next run finishes or drops, and a release copy it had moved aside to
replace is put back. While a run has a stored release open for writing (to record a
new origin in it, or to replace it) `.unsealed` names it (`release_open`): the next run
that takes the lock seals that release again and judges its content as ever
(`store_sweep`), and `--check`, which changes nothing, says so. Secrets seeding and the MCP registration come
after the switch and never undo it.

`install.sh --check` asks the pinned origin, which must be the one recorded in
the manifest, whether the release in effect is still published (its tag names the manifest's commit),
re-hashes the release against its manifest (every file, every link, nothing
extra, every file and directory with the mode it was sealed with), anchors the
manifest to that commit as fetched from origin (its files' execute bits too), and names the release in
effect, giving the same verdict
from every clone whose `install.sh` hands over; a rollback, a repair and a re-rollout of the same tag
require the same. `install.sh` executes nothing from a store copy that failed
that verification or was not verified in the run: `--check` takes the top
governance rung instead of asking the copy's own resolver, and undoing a switch
asks it nothing. An origin URL, and git's words about it, are printed without
user-info and as printable ASCII (`origin_show`, `origin_err`); names from a
release's tree are escaped in `install.sh`'s own messages (`show_text`,
`skills_show`). What describes a clone (its `core.hooksPath`, runtime leftovers in its tree) is `install.sh --check-workspace`'s, which needs
no store and creates no file, and runs no filter whatever the git config says: it
asks git only for untracked and ignored files (`collect_runtime_entries`), never
for a comparison of tracked ones. An agent session runs `--check` from the release
in effect's own sealed copy, outside its sandbox, and `--check-workspace` from the
harness clone, inside it: a clone's `install.sh` is a file agents write (a rule in
the skills, not a check). No flag,
environment variable or setting puts a workspace into effect, `--check` fails
on any installed artifact that resolves outside the store into a git checkout,
and the edit gate
and the rendered settings refuse every edit into the store by the edit tools. The
rendered settings deny it to sandboxed commands too; a command run outside the
sandbox is not denied, only found by `--check` (`security.md` § Installed
release). A change is
exercised by running its tests from its workspace, and reaches sessions only
by being released and rolled out.

**The merge gate judges the declared release.** `gate-runtime-currency.sh`, itself a
file of the installed release, refuses a governed merge of a harness repository
(`hook_is_harness`; a merge of any other is only confirmed, with nothing compared)
unless `~/.claude` leads into
the release `<store>/current` names and that release is what its manifest records
(`hook_runtime_currency` in `home/hooks/lib.sh`). The drain's preflight calls the same
function, and `install.sh` verifies a release with the same comparison
(`hook_release_copy_problem`) before it holds the manifest against the commit. The
default branch plays no part. The manifest records each file's git mode for this; one
written by an earlier installer gets them from the next rollout, repair or rollback, and
until then the gate refuses and `--check` fails, naming the repair. Limits: `security.md` § Permissions.

**Known limitations (transitional).** `--check` callers no longer get the clone checks
(`--check-workspace` has them), a tag's signature is not verified, so whoever can
publish on the pinned origin can publish a release (AB#1078). Releases from before
AB#1073 name no `INSTALL_PROTOCOL`: they are neither rolled back to nor repaired, and
`--check` fails on one, until a newer one is rolled out.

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

## Governance: mechanism over prose

A rule is a **gate at the moment of action** (a hook in `home/hooks/`, or a
section of `scripts/validate-config.sh` run in CI), an **invariant about the
harness's own config** that a validator checks, or — where neither exists yet —
a skill instruction that nothing enforces. The hooks are **guardrails, not a
security boundary**: the PreToolUse hooks (the tracked-edit gate, the
default-branch guard, the runtime-currency and forge-landing gates) refuse, or
ask on, the shapes they recognise and let others through, and the
session-context hook only reports state at session start — a missing or stale
work-item marker among it — and refuses nothing. What each one
misses is listed in [`security.md`](security.md#permissions-allow-by-default-with-an-explicit-denylist-r4-req-378).
`validate-config.sh` checks that the shipped config still hangs together
(JSON validity, agent/skill frontmatter, dispatch targets exist, the board/forge
ports agree with their contracts, and this README's component inventory is
current).

## Reference documents

- [`security.md`](security.md) — the security model, organised by the Zero
  Trust requirements R1–R9: each control at the strength the shipped default
  enforces, with its residuals.
- [`board-port.md`](board-port.md) — the board abstraction and per-project process profile.
- [`board-audit.md`](board-audit.md) — the on-demand board-hygiene audit (`/audit-board`).
- [`work-item-schema.md`](work-item-schema.md) — the Requirement/Story/RD model.
- [`forge-port.md`](forge-port.md) — the code-host (PR) abstraction.
- The `/drain` skill's own references live in `home/skills/drain/references/`
  (handoff, dispatch, change-flow, board-ops, parallel, smoke).
