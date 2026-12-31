# dotfiles-claude

Personal Claude Code configuration — agents, the `/drain` loop, and global standards.

This repo is the **source** tree; `~/.claude` is the **runtime** tree. `scripts/install.sh`
rolls a published **release** (a tag on `origin`'s default branch) out into a release store
outside every clone (`~/.claude-harness`) and projects it into a real `~/.claude` directory
via symlinks through `~/.claude-harness/current`. A clone is never the harness in effect:
what is projected, the rendered settings, the registered MCP server and `--check`'s verdict on
a release it verified are made by the release's own copy of `install.sh`. The copy you *start*
is the one that verifies the release and hands over to it, so start the store's
(`~/.claude-harness/current/scripts/install.sh`) rather than a clone's, which any session can
edit: a changed one can skip all of that. Runtime state
(sessions, history, telemetry, caches) lives only in `~/.claude` and never enters git.

See **[Architecture](docs/architecture.md)** for the harness map and the **[Security model](docs/security.md)** for each control, classified at the strength the shipped default enforces and with its residuals (permissions: allow-by-default + denylist, sandboxing, observability/audit logging, approval prompts, supply-chain, incident response). The PreToolUse hooks in `home/hooks/` are **guardrails** against drift, not a security boundary: each refuses the shapes it recognises and fails open on others ([what the tracked-edit gate does and does not stop](#what-this-gate-does-and-does-not-stop)). Landing on the default branch is gated by **server-side branch protection** on the code host — for this repo, the `protect-main` ruleset ([`change-flow.md` § Verification tiers](home/skills/drain/references/change-flow.md#verification-tiers-ab540)): a pull request is required, the `quality` check must be green, there are no bypass actors, merges are squash-only, and **zero approving reviews** are required. It keeps off a change that skips the pull request or the required check, not an unreviewed one: independent review is the drain's § 2e battery, a process step that nothing enforces. The ruleset lives on the forge and is not declared in this tree; the forge port only probes whether required checks are enforced (`required_checks_enforcement`, [`forge-port.md`](docs/forge-port.md)).

## Structure

```
dotfiles-claude/
├── home/                            # main projection source → ~/.claude (the ports
│                                    #   under scripts/ and templates/ project too)
│   ├── CLAUDE.md                    # Global instructions for every project
│   ├── settings.base.json           # Shared settings (no machine-local keys)
│   ├── settings.machine.example.json # Seed for the untracked ~/.claude/settings.machine.json
│   ├── agents/                      # flat set of specialist agents — see the
│   │                                #   generated inventory below
│   ├── hooks/                       # PreToolUse/SessionStart governance hooks
│   └── skills/                      # One directory per skill, linked individually
│
├── scripts/
│   ├── install.sh                   # Rolls a release out into ~/.claude (--release,
│                                    #   --rollback, --check, --check-workspace)
│   ├── validate-config.sh           # Config + agent linter (CI gate)
│   ├── boards/                      # Board port, adapters, contract parser and
│                                    #   board-structure schema → ~/.claude/boards
│   ├── drain/                       # Drain-loop mechanics: the conflict map that
│                                    #   assigns items to parallel tracks, and the
│                                    #   declared-surface scope check
│   └── forge/                       # Forge port + adapters (code hosts) → ~/.claude/forge,
│                                    #   plus the integration queue (the only route to
│                                    #   main), which is deliberately NOT projected
│
├── tests/
│   ├── requirements/                # Requirement-tagged BATS suites
│   └── harness/                     # Harness tests (install.sh, hooks, and the
│                                    #   board-port and forge-port conformance suites)
│
└── templates/
    └── project-claude.md            # Starter .claude/CLAUDE.md for new repos
```

The transitional root `agents`, `hooks`, `skills` and `CLAUDE.md` symlinks are gone as of
Phase 2. A machine still on the old whole-repo symlink (`~/.claude` → this repo) now has a
**degraded harness**: hooks and agent discovery no longer resolve, because those paths only
exist under `home/` now. That machine **must run `bash scripts/install.sh --release <tag>`** before further
use. The repo-root `settings.json` is kept a little longer, purely so a `git pull` on such a
machine doesn't leave Claude Code without settings entirely — it is a transitional real-file
copy of `home/settings.base.json` (see below) and it, too, is removed once every machine is
migrated (Phase 7).

### Component inventory

Generated from the tree by `scripts/validate-config.sh`, which fails CI when it drifts.
Regenerate with `bash scripts/validate-config.sh --fix`.

<!-- components:begin -->
<!-- Generated by `bash scripts/validate-config.sh --fix`. Do not edit by hand. -->

**Agents** (`home/agents/`) — dispatched by classification

- `debugger.md`
- `implementer.md`
- `reviewer.md`
- `security-reviewer.md`
- `test-writer.md`

**Hooks** (`home/hooks/`) — governance mechanisms, wired in `settings.base.json`

- `gate-forge-landing.sh`
- `gate-runtime-currency.sh`
- `gate-tracked-edit.sh`
- `guard-default-branch.sh`
- `jq-neutral.sh`
- `lib.sh`
- `session-context.sh`

**Skills** (`home/skills/`) — processes, invoked by name

- `audit-board`
- `capture-learning`
- `drain`
- `external-status`
- `harness-feedback`
- `new-wi`
- `onboard-project`
- `refine`
- `retro`
<!-- components:end -->

## Getting started — pick your scenario

Machine setup and project setup are **independent axes**. A machine is set up once
(the `~/.claude` runtime tree, projected by `install.sh`); a repository is onboarded
once (its `.claude/` files, which are tracked and travel with the repo). Every
combination reduces to one row from each table.

**Machine scenarios** — state of `~/.claude` on this machine:

| # | You have | Do |
|---|---|---|
| M1 | No `~/.claude` at all | Clone + `bash scripts/install.sh --set-origin <url>` + `bash scripts/install.sh --release <tag>` — see [Setup (new machine)](#setup-new-machine) |
| M2 | A plain `~/.claude` from a vanilla Claude Code install | Run `install.sh --set-origin <url>`, then `install.sh --release <tag>`. It **never overwrites**: a real file/dir where a projection link belongs (own `CLAUDE.md`, `agents/`, `skills/`, …) stops the run with "exists and is not a symlink — move it aside and re-run". Move those aside (fold anything you want to keep into this repo's `home/`), re-run. Runtime state (sessions, history, caches) is untouched; a hand-made `~/.claude/settings.json` is backed up to `settings.json.pre-install.<timestamp>`, machine-local preferences move to `~/.claude/settings.machine.json` |
| M3 | The legacy whole-repo symlink (`~/.claude` → this repo), or links that still point into a clone | Run `install.sh --set-origin <url>`, then `install.sh --release <tag>`, from that clone — the migration is automatic: runtime state moves into a real `~/.claude` first, and every link is moved onto the release store |
| M4 | An installed machine, a newer release is published | `bash ~/.claude-harness/current/scripts/install.sh --release <new tag>`; no clone is needed, unless it refuses because the new release's `INSTALL_PROTOCOL` is another: then do what the refusal says. If the release in effect is from before AB#1073, its own copy refuses `--release`: that one time, run `bash scripts/install.sh --release <new tag>` in a fresh clone. A machine whose store has no pinned origin yet (installed before `--set-origin` existed) first needs `install.sh --set-origin <url>`, once; if its release in effect was recorded under another URL, `install.sh --release <the tag in effect>` records it anew — see [Sync across machines](#sync-across-machines) |

Machine prerequisites, in order of how loudly things break without them: **`jq`**
(hard requirement — without it most of what the governance hooks refuse is let
through, and `install.sh` fails), **git ≥ 2.31** (older git cannot report which hooks directory it
searches, so the hooks step fails closed), **`perl`** (hard requirement — it
exports a release, resolves where an installed artifact really lies and makes
every switch one rename; `install.sh --check` fails without it), the **Claude Code CLI** (needed for
MCP registration; `install.sh` skips that step with a warning otherwise), **`gh`**
authenticated for GitHub-hosted work, and **`az` + `az login`** for anything Azure
DevOps (board port, MCP — see [MCP credentials](#mcp-credentials)).
`bats`/`shellcheck` are only needed to develop this repo itself. `queue.sh integrate`
(the merge-to-main queue) requires macOS or GNU coreutils until AB#777 — not uutils
(Ubuntu 25.10+/26.04 default); see [docs/security.md](docs/security.md). After a
first install, restart Claude Code so it picks up the projected settings and hooks.

**Project scenarios** — state of `.claude/` in the repo you want to work on:

| # | You have | Do |
|---|---|---|
| P1 | A raw repo, no `.claude/` | Run `/onboard-project` from a Claude session in that repo — see [Onboarding a project](#onboarding-a-project-onboard-project) |
| P2 | A repo with an existing `.claude/CLAUDE.md` (from `/init`, or hand-written) | Still `/onboard-project`: the existing file stays (fold the template's sections into it rather than replacing it); what's missing is the governance half — `.claude/gate.json` and an explicit work-tracking mode. The gate is OFF until `gate.json` exists, however complete the `CLAUDE.md` looks |
| P3 | A repo already onboarded (has `.claude/CLAUDE.md` + `gate.json` + a tracking mode) | Nothing project-side — those files are tracked and arrived with the clone. Do the machine row, plus auth for that project's board/forge (`gh auth login` / `az login`) |

Two facts that make the split work: the project `.claude/CLAUDE.md` **overrides**
the global one, and `.claude/wi-context.json` (the work-item marker) is per-worktree
and deliberately untracked — it never travels, so a fresh clone is a fresh
checkpoint, not an inherited permission.

## Setup (new machine)

```bash
git clone git@github.com:YOUR-USERNAME/dotfiles-claude.git ~/git/dotfiles-claude
cd ~/git/dotfiles-claude
bash scripts/install.sh --set-origin git@github.com:YOUR-USERNAME/dotfiles-claude.git   # once per machine; type "yes"
bash scripts/install.sh --release vX.Y.Z
```

That is what the clone's copy is for: the first rollout. From then on run the copy of the
release in effect, from any directory and without a clone; every mode below but
`--check-workspace` works from it:

```bash
bash ~/.claude-harness/current/scripts/install.sh [--release <tag> | --rollback | --check | …]
```

A rollout, a rollback, a repair and `--check` run in two halves. The `install.sh` you start
verifies the release against the pinned origin, and then hands over to that release's own copy,
which verifies itself once more, judges the machine, renders the settings, makes the links,
registers the MCP server and gives the verdict. No script of a release is run that was not
verified in the same run and handed over to. The one exception is the copy you start: it runs
before anything verifies it, and nothing makes it trustworthy. A clone's is a file an agent
session can write, and one that was changed need not verify or hand over at all. The store's is
sealed read-only and outside what a session's sandbox can write.

A release takes the handover when its `scripts/install.sh` has the line `INSTALL_PROTOCOL=<n>`
with the number of the copy that was started. Any other is refused by a rollout, a rollback and a
repair before anything is put into effect, and fails `--check`:

| The release | Do (the refusal prints the command) |
|---|---|
| names another number, higher or lower, and you roll it out (`--release`) while it is not in effect | Make a fresh clone of the pinned origin for this (`cat ~/.claude-harness/origin` prints it), and there `git checkout <tag>` and `bash scripts/install.sh --release <tag>`. Not a clone you already have: an agent session can have changed it, and its own config decides what git reports of it. Nothing checks this for you |
| names another number, and is the one in effect or the one `--rollback` puts back | Start its own copy: `bash ~/.claude-harness/previous/scripts/install.sh --rollback`, or `bash ~/.claude-harness/current/scripts/install.sh` to repair or `--check` |
| has no such line (every release from before AB#1073), or not one line with one number | Roll out another release |

`install.sh` is idempotent and self-verifying (the commands are given as run from a clone):

| Command | Effect |
|---------|--------|
| `bash scripts/install.sh --set-origin <url>` | **Pins the origin** every release on this machine is asked from, in `~/.claude-harness/origin` (one URL, mode 0444). Run it once, before the first rollout, and again when the releases move: it is the only way to set or change the pin, and it creates the store. It prints the old pin (or `none`), the new one (the user name of an ssh URL included, a password never) and, where it differs, the origin this clone names, then asks for `yes` on a terminal; without a terminal, or on any other answer, it pins nothing. It takes an `https://`, `ssh://`, `git+ssh://` or `ssh+git://` URL (in lower case), `user@host:path`, or an absolute path, and refuses everything else with the reason: `http://` and `git://`, which do not authenticate the server; any other scheme, and a transport helper (`ext::`, `fd::`, …), for which git would run a program; a `file://` URL, a leading `~`, a relative path, a local path in a git checkout or led through one; a password in an ssh URL, percent-encoded or not, a query or fragment in an https one; a URL of which git, ssh or curl would ask another host, user or path than it shows (a `%` before the path, brackets around anything but an IPv6 address, a host of numbers that is not a plain IPv4 address, such as `010.0.0.1`, a `.` or `..` segment in the path; in an https path a raw space or other character no URL path holds, and the escape of a letter, a digit, `-`, `.`, `_`, `~`, `/`, `\` or a control character; in an ssh URL's path the escape of anything but a character that means nothing there: `%20` is taken in both, `%40` only in an https one); a leading or trailing space and any byte outside printable ASCII. An https URL's user name and password are dropped before it is stored. A local path that group or others could write, or a directory on the way to it, links and `..` followed, is taken with a warning. It is the first argument (only `--dry-run` may come before it), its URL the second: `--set-origin=<url>` is a usage error. After a change, a release recorded under the old origin is refused by `--check`, a repair and a rollback until it is rolled out again (`--release <tag>`, the one in effect included) |
| `bash scripts/install.sh --release <tag>` | Rolls out a **published release**: the tag must exist on the **pinned origin**, name the same commit in this clone (the store's copy has no clone, so there origin's tag alone counts, and that a tag was moved is not noticed for a release this store has never held; the origin is printed, and the URL this clone's config names is only compared with it, and a difference is a warning), and be reachable from that origin's default branch — a branch, a commit, a local-only tag or a path is refused with the reason, as is a tag that names another commit than the store's own copy of that release was exported from (a published release does not move; the stored copy is kept), and a clone carrying a replace ref or a grafts file, a partial clone, or one whose config git cannot search for that. Without a pinned origin it is refused, as is every other mode that asks one, and nothing is created. The tag and the origin's default branch are **fetched into a fresh, throwaway bare repository** (no clone config, hooks, commit-graph or on-demand fetching; your own global git config is used, so a credential helper or `insteadOf` for a private origin works; git's own error is shown when origin cannot be reached), and the tag's reachability, its tree and every file are read from there — never from the clone's objects. The tree is written as stored (no filter or attribute applies; a symlink that could leave the release is refused) into `~/.claude-harness/releases/<tag>/`, verified blob by blob and execute bit by execute bit against the tag, given a manifest (`.release.json`: tag, commit, tree, the origin it was verified against; path, git blob id and sha256 of every file; target of every link), sealed read-only (files and directories), and handed over to: its own `install.sh` judges it against this machine — every finding `--check` would make, a projected artifact the release does not hold among them, its settings rendered, and refused when they switch the sandbox off or open the store to a session — before anything changes. Then `~/.claude-harness/current` is replaced with one rename (the commit point), the rendered settings replace `settings.json` with one rename, the links are made, and `previous` is written; a failure there, or an interrupted run, puts `current`, `previous`, the settings and the links in `~/.claude` back (a link it cannot put back is named, and the run does not claim it). The machine's own steps, seeding `secrets.env` and registering the MCP server, follow the switch (a rollback's too, and a repair's projection) and do not undo it: one that fails makes the run exit non-zero with the release in effect. On a **first** rollout there is nothing to put back: a failure after the commit point keeps the new release in effect (nothing is left dangling), fails the run, and a plain run finishes it. Migrates a legacy `~/.claude` symlink (from the clone it leads to only), or links into a clone, on first run |
| `bash scripts/install.sh --rollback` | Puts the previous release back (`current` ⇄ `previous`), only while the pinned origin, which must be the one its manifest records, still publishes its tag at the commit it was exported from, and after re-verifying it against its manifest and that commit as fetched from origin |
| `bash scripts/install.sh` | Repairs the installation of the release in effect, re-verified the same way as a rollback; with none in effect it refuses. Like a rollout and a rollback, it is refused before anything changes when the release lacks a file or directory its own `install.sh` projects: roll out a release that holds it. **Never run an `install.sh` from before the release store** (one without `--release`): it links `~/.claude` into the clone it runs from. Run from a workspace, it repairs the release in effect: the content, the settings and the MCP registration are the release's, not that workspace's |
| `bash scripts/install.sh --check` | Verifies the **machine** against the release in effect — still published (the pinned origin, which must be the one its manifest records, names the release's commit as its tag), every file of the release re-hashed against its manifest (nothing missing, changed or extra; the manifest checked against that commit as fetched from origin; every file and directory with exactly the mode it was sealed with), links resolve through `current` into the store and into no git checkout, the rendered settings match, deny the store and every link into it to the edit tools (`permissions.deny`) and to the sandbox (`denyWrite`), and hold no setting that opens the store to a session — and names that release. The release's own copy gives the verdict, so it is the same from every clone whose `install.sh` hands over, one without the tag included; it needs origin to be reachable. No script is run from a release copy that fails that verification, cannot be verified or takes no handover (but for the copy you started, if it is that one): the check then fails, says that the release's own installer did not judge, and names what the copy you started can see, the installed skills judged at the top rung. It needs an existing store and makes a work directory in it, gone when the run ends: with no store it fails, and in an agent session's sandbox, which cannot write there, it fails too. The release's own sealed copy gives the same verdict from any directory: `bash ~/.claude-harness/current/scripts/install.sh --check` (for a store elsewhere, that store's copy, whether or not `CLAUDE_HARNESS_STORE` is set). An agent session runs that copy, outside its sandbox, and no other `install.sh` there: it can write a clone's copy. On a `bash` older than 5 the release's governance resolver is not asked, since it would write temp files outside the work directory, and the installed skills are judged at the top rung |
| `bash scripts/install.sh --check-workspace` | Verifies **this clone**: no runtime (git-ignored) entries in its tree, its `core.hooksPath` wiring. Needs no store and creates no file, so it runs inside an agent session's sandbox. It asks git only for the files it does not track (`git ls-files --others`), so no filter configured anywhere runs. Entries it names are moved or deleted by hand. Run it from a clone: the release's own copy refuses it |
| `--dry-run` / `--no-mcp` | Print every action and change nothing. The dry run of a rollout, a rollback or a repair runs the verified release's own `install.sh`, with your rights: that it changes nothing is that release's code at work, so it is no way to look at a release you do not trust. It is refused, like the real run, when the release's own copy finds something against it (it needs an existing store and makes a work directory in it, gone when the run ends; a rollout's dry run exports the release there). Only `--dry-run --release` runs with no store: it names what the first rollout would do, says that it did not ask origin or judge the release and that the real run needs `--set-origin` first, and makes no file / skip MCP server registration |

Once the release is verified, and before it is handed over to, `install.sh` also wires the clone
it runs from (`core.hooksPath` → `scripts/git-hooks`); the store's copy has none. It never
clobbers a hook it would shadow or a value set where it cannot write, and it does not write
where git would take the write to another file than the clone's own `.git/config`: through a
symlinked `.git` or `.git/config`, to the repository a `commondir` file in `.git` names, or to
one around a clone whose `.git` is no repository (it looks just before git writes: what is put
there in between is still followed). Such a refusal does not stop the
rollout, rollback or repair; it makes the run exit non-zero with the summary, which names the
release in effect and says whose the problems are. When the release cannot be verified or handed
over to, the clone is left alone (`--check-workspace` judges it).

The store is `~/.claude-harness` unless `CLAUDE_HARNESS_STORE` names another absolute path.
A release's own copy of `install.sh`, run where that variable is not set, works on the store it
lies in: call it as `<store>/current/scripts/install.sh`, with the store named as it was for the
rollout. A store inside `~/.claude`, inside the clone `install.sh` runs from, or inside any other git
checkout that does not ignore it is refused (a home directory that is itself a checkout
keeps the default store by ignoring `/.claude-harness/`; started as the release's own copy,
`install.sh` runs from no clone, and refuses a store inside any clone of the harness), as is
a store or `releases/` that is a symlink, not yours, or writable by group or others, and a
store path holding a character a permission rule reads as a pattern (`* ? [ ] { } ( )` or a backslash). One run
changes the store at a time (`<store>/.lock`, broken when its holder is gone); a run killed
mid-switch leaves `<store>/.switch`, which the next run finishes or drops and `--check`
reports, and a release copy a killed run had moved aside to replace is put back by the next
run that is no dry run (until then a dry run of a rollout of that release is refused). A run killed while it had a stored release open for writing leaves `<store>/.unsealed`,
which `--check` reports and the next run (no dry run) settles by sealing that release again. The rendered settings deny the store to the edit tools (even before it exists) and to sandboxed
commands. A command run outside the sandbox, or in a project whose settings switch the sandbox
off, is not denied: a change it makes is found by the next `--check` (see
[`docs/security.md`](docs/security.md#installed-release-partially-implemented-ab1039)). There is **no** way to put
a workspace into effect — no flag, no `HARNESS_SOURCE` environment variable, no
`harnessSource` setting (each is refused by name). A change is exercised by running its
tests from the workspace, and reaches sessions only by being released and rolled out.

**A governed merge of a harness repository needs the release in effect intact.** (One whose
default branch or checked-out commit holds the gate's own file, or of which git cannot tell.) The
merge gate refuses it while the installed runtime differs from the release declared for the machine
(`<store>/current`), while that cannot be told, and while no release is declared; a runtime older
than the default branch merges. In any other repository the runtime is not compared, and a merge is
only confirmed. The gate compares offline and sees less than `--check` does (see
[`docs/security.md`](docs/security.md#permissions-allow-by-default-with-an-explicit-denylist-r4-req-378)).

**Known limitations (transitional).** `--check` no longer runs the clone checks — run
`--check-workspace` for those — and the origin a release is verified against is pinned per machine by the Operator, but the
tag's signature is not verified yet (AB#1078), so whoever can publish on that origin can publish
a release. The copy of `install.sh` you start does the verifying: a clone's is one an agent
session can have changed.

Then edit `~/.claude/secrets.env` with your AzDO credentials and re-run to register MCP servers.

### Settings layering

`~/.claude/settings.json` is **generated, never edited and never committed**:

```
home/settings.base.json  +  ~/.claude/settings.machine.json  →  ~/.claude/settings.json
   (shared, tracked)          (machine-local, untracked)           (generated)
```

The overlay is untracked and unreviewed, so it is confined to an **allowlist**: only
`model`, `effortLevel` and `tui` are honoured, and only as plain names (a value that is a
path, starting with `/` or `~`, is dropped), seeded from
`home/settings.machine.example.json` on first install. Any other key is dropped with a
warning naming it (a `harnessSource` key fails the run: no setting can name a workspace as
the source of the harness) — the overlay can never weaken `permissions.deny`/`ask` or replace the
hooks block. Shared policy (permissions, hooks) lives in `settings.base.json` where
it is reviewed, and `validate-config.sh` gates its security content in CI, including an
allowlist of its top-level keys that keeps plugins and marketplaces out (AB#663). The overlay is
settings only: **no secrets** — those belong in `~/.claude/secrets.env` (mode 0600).

Every allowlisted key must be inert **data**. Settings that name a command Claude Code
executes — `hooks`, and `statusLine` (`{"type":"command","command":…}`) — are deliberately
excluded: allowing one would make an unreviewed, untracked file a remote-code-execution
path. Set those in the tracked, reviewed `settings.base.json` instead; a top-level key it
does not carry yet, such as `statusLine`, must first be added to that allowlist in
`validate-config.sh`, itself a reviewed change.

`install.sh --check` re-renders the merge from the release in effect and compares it against
the installed file, so a hand-edit of `~/.claude/settings.json` is caught even if it keeps
the `_generated` marker; the failure names the top-level keys that differ.

The repo-root `settings.json` is a transitional **real-file copy** of `settings.base.json`,
not a symlink: until `install.sh` has run, `~/.claude` is still the whole-repo symlink, and a
settings write through it would otherwise land in the tracked base. CI asserts the two stay
byte-identical — resync with `cp home/settings.base.json settings.json`.

### MCP credentials

`install.sh` registers the Azure DevOps MCP server with `AZURE_DEVOPS_AUTH_METHOD=azure-cli`
(AB#522): the server authenticates using your locally logged-in `az` CLI session rather than a
stored token, so there is no secret in the registration JSON, the process table, or
`~/.claude.json` at all. The prerequisite is an active session:

```bash
az login
```

Sessions are cached under `~/.azure` and persist across shells and terminal restarts, so this
is a one-time step per machine (until the token expires). `install.sh` warns — but does not
fail — if no session is detected at registration time.

Trade-off worth naming: azure-cli auth means the MCP acts with **your full Azure DevOps
identity**, not a narrowly scoped PAT — whatever your `az login` account can do in AzDO, the
MCP can do too. That's an acceptable simplification for a single-user machine; revisit
(reintroduce a scoped PAT or a per-purpose service principal) if this org ever gains more
users sharing the same install.

`scripts/secret-env.sh` **parses** `~/.claude/secrets.env` and prints one requested value.
Do **not** use `set -a; . ~/.claude/secrets.env; set +a`: sourcing *executes* the file at
every shell start — turning a config file into an arbitrary-code-execution sink — and exports
every secret in it to every process the shell spawns.

The server package is pinned to an exact version rather than floating on `latest`; the pin is
checked to actually resolve on npm, since an unresolvable pin is a broken server and a
reserved supply-chain slot rather than a safe one.

## Sync across machines

A rollout by the store's own copy, on each machine; no clone is read, and pulling one changes
nothing in effect:

```bash
bash ~/.claude-harness/current/scripts/install.sh --release vX.Y.Z   # put the new release into effect
bash ~/.claude-harness/current/scripts/install.sh --check            # names the release in effect
```

A machine whose store has no pinned origin (installed before `--set-origin` existed) refuses
both `install.sh` runs until the Operator has pinned it, once, on a terminal:

```bash
bash ~/.claude-harness/current/scripts/install.sh --set-origin <url>
```

(or a fresh clone's `bash scripts/install.sh --set-origin <url>`, where the release in effect is from
before `--set-origin`).

`jq -r .origin ~/.claude-harness/current/.release.json` prints the URL the release in effect
was recorded under. Pin that one if it is right. If the release in effect was recorded under another
URL than the pinned one, `--check`, a repair and a rollback refuse it, by name;
`install.sh --release <the tag in effect>` records it under the pinned origin,
which has to publish the same release. A rollback to an earlier release recorded under the
old URL is refused in the same way until that one has been rolled out again too.

## Onboarding a project (`/onboard-project`)

The supported path is the **`/onboard-project` skill**, run from a Claude session
inside the target repo. It is interactive on purpose — the three decisions below
are the operator's, and the skill states the consequence of each before writing
anything. What it produces:

1. **`.claude/CLAUDE.md`** from `templates/project-claude.md` — stack, test
   command, work-item source, project gotchas. Overrides the global file.
2. **`.claude/gate.json`** — the `protected` globs that turn the tracked-work edit
   gate ON for this repo (see [Declaring protected paths](#declaring-protected-paths)).
   It must protect itself (`.claude/gate.json` in its own list), and a repo with no
   `gate.json` is **ungated by design** — a legitimate choice for a scratch repo,
   but always an explicit one. Optionally seed `verify_allowlist` with the
   project's real test/lint commands so a headless drain can verify.

   **The governance rung is the operator's choice, and it is recorded.** The
   skill shows every rung — `ungated` (R0) through `regulated` (R3) — with what
   the project signs up for, proposes `adopting` (R1) for a fresh repo (or the
   rung a repo already enforces), and declares nothing
   until the operator answers in the session; no answer leaves the posture
   *undecided*. The choice goes through `scripts/onboard/record.sh` in the
   order check, declare, record, and lands in `.claude/onboarding.json`: the
   rung, who chose it (git `user.name`, a self-asserted label) and when. For
   a gated rung the tracking mode (next) is settled first: the record is
   written under the onboarding work item's marker, and its id comes from
   that mode's board or `docs/exec-plan.md`.
   Onboarding again never changes the rung silently, and never lowers it — a
   rung below the recorded or declared one, in the work tree or as committed,
   is a reviewed work item (see
   [`docs/governance-profile.md`](docs/governance-profile.md)).
3. **A work-tracking mode**, chosen explicitly:

   | Mode | Writes | Consequence |
   |---|---|---|
   | board | `board.env` (from `templates/board.env.<platform>.example` — `azuredevops`, `github`, or `mock`) | claims, write-back and audit on the governed board |
   | file | `docs/exec-plan.md` (from `templates/exec-plan.md`) | repo-local backlog, same fields, no external board |
   | ephemeral | nothing | session-only, no durable record — **forbidden for a gated repo** (a protected-path edit needs a durable work-item id to point at) |

   The **mock adapter is a real choice**, not just test scaffolding: for a
   single-user or offline project it gives the full governed loop — claims,
   write-back, `/audit-board` — with zero provisioning and no credentials, and
   it self-provisions from the process profile on first use. Its trade-off:
   the whole board is one git-ignored JSON (`.claude/mock-board.json` at the
   repo toplevel), durable across sessions but **machine-local** — it does not
   travel with a clone. Don't track the file to work around that (`/drain`
   mutates it mid-run and requires a clean tree); when a project outgrows one
   machine, swap `board.env` for the `github` or `azuredevops` variant instead.

4. **A delivery path**, provisioned and recorded — the skill's step 4. `forge.env`
   (from `templates/forge.env.example`) gives the [forge port](#platform-ports) the
   code host (`FORGE_PLATFORM=github` + owner/repo, or the `azuredevops` block);
   like `board.env` it holds coordinates only, authority being the ambient
   `gh`/`az` session. The port needs no per-repo copy — `install.sh` projects it to
   `~/.claude/forge/`, and `/drain` resolves `scripts/forge/port.sh` first,
   `~/.claude/forge/port.sh` second. The landing route is then its own recorded
   decision, written into `.claude/CLAUDE.md` under **Delivery Path** — and
   onboarding offers exactly two: **PR + required checks**, or "this repo does not
   publish from a drain". Left unrecorded, `/drain` stops at the publish step and
   asks rather than improvising a substitute.

   **Adopting the integration queue is deliberately not one of the two.** The queue
   is not projected and must not be copied into a target repo — it runs the
   mandatory gate *of the repo it lands on*, so a copy runs this repo's gate
   against someone else's default branch — and there is no mechanism today by
   which a target repo legitimately acquires one. Queue adoption is a separate
   tracked undertaking (**AB#666**), out of scope of onboarding; until a repo has
   been through it, the recorded route is PR + required checks.

After onboarding, `/refine`, `/drain` and `/audit-board` operate on the repo
exactly as they do on this one. Commit the `.claude/` files, `forge.env` and
`board.env` / `docs/exec-plan.md` — they are the project's config and carry **no secrets**
(`board.env` holds only org/project/component coordinates; auth is `az login` /
`gh auth login`, and any stored credential lives in the untracked
`~/.claude/secrets.env`).

The manual equivalent, if you can't run the skill:

```bash
mkdir -p your-repo/.claude
cp ~/.claude/templates/project-claude.md your-repo/.claude/CLAUDE.md
cp ~/.claude/templates/gate.json.example your-repo/.claude/gate.json
# Edit both — fill in stack/test command; pick the protected globs deliberately.

# Then ONE tracking mode:
cp ~/.claude/templates/board.env.example your-repo/board.env   # board mode (AzDO; .github/.mock variants exist)
cp ~/.claude/templates/exec-plan.md your-repo/docs/exec-plan.md  # file mode

# Then the delivery path: coordinates for the code host, and a recorded landing route.
cp ~/.claude/templates/forge.env.example your-repo/forge.env
bash ~/.claude/forge/port.sh get_required_authority   # the projected port; no copy needed
# Write the landing route into your-repo/.claude/CLAUDE.md under "Delivery Path":
# "PR + required checks", or "does not publish from a drain". Queue adoption is a
# tracked follow-up (AB#666), not an onboarding option — and never copy
# scripts/forge/queue.sh in: it gates the repo it lands on.
```

### Declaring protected paths

A project opts into the tracked-work gate by declaring which paths only change as
part of tracked work, in a **tracked** `.claude/gate.json`:

```json
{ "governance": "adopting", "protected": ["lib/**", "scripts/**", ".github/**"] }
```

`governance` declares **how** governed the repo is — its rung on the
`adopting` → `governed` → `regulated` ladder — and every governance dial resolves
from it. A dial the repo does not declare takes its profile's value rather than
whatever a code path defaults to, and a gated repo that declares no profile at
all resolves as `regulated` with a warning naming the omission. Ask for a repo's
resolved posture with `bash scripts/governance-profile.sh --repo <dir>`; the dial
table and the resolution rules are in
[`docs/governance-profile.md`](docs/governance-profile.md). Whether a repo has
earned the next rung is answered the same way, criterion by criterion:
`bash scripts/governance-promotion.sh --repo <dir>` (`/audit-board` § 4) prints
the move up as a proposed work item and never edits `gate.json` itself.

`hooks/gate-tracked-edit.sh` then refuses (exit 2) any
`Edit`/`Write`/`MultiEdit`/`NotebookEdit` of a matching path unless the same git
toplevel carries a work-item context in `.claude/wi-context.json` (per worktree,
deliberately **not** tracked):

```json
{ "id": "AB#500", "title": "…", "branch": "feat/…" }
```

The marker is resolved from the **edited file's** toplevel, so it travels with a
worktree and never leaks between projects: inheriting a half-finished worktree is
a fresh checkpoint, not an inherited permission. The edit tools never write the
marker: an `Edit`/`Write`/`MultiEdit`/`NotebookEdit` of `.claude/wi-context.json`,
or of the drain's `.claude/.wi-context.*` temp file, is refused in **every**
project, gated or not, also when the path reaches it through a link, and
`CLAUDE_GATE_OVERRIDE` does not apply to that refusal. A marker reached through a
link (a symlinked `.claude` or marker, or a marker with another hard link) is not
a work-item context. The marker is written through the shell instead, which this
hook does not see (see the table below). An edit that would write into the release
store (`~/.claude-harness`, the store `CLAUDE_HARNESS_STORE` names, or the one the hook
itself runs from) is refused the same way in every project: through any `~/.claude` link
into it, before the store exists, with or without `jq`, and `CLAUDE_GATE_OVERRIDE` does
not apply. Both refusals are judged for **every** path field a call carries (`file_path`,
`notebook_path`, `path`), not only the first, also when the `jq` on `PATH` cannot stream
(`--stream`; a call that cannot be judged without it is refused); `gate.json` is judged for the first one with
`jq`, and for every one without.

A project with no `gate.json` is not gated at all. A `gate.json` the hook cannot
parse fails **open** (a gate that bricks a session on a typo is a gate that gets
deleted) — with the fault recorded. Without `jq` on `PATH` the gate fails
**closed** for an edit in a project whose `gate.json` declares protected paths
(or cannot be shown without `jq` to declare none), and allows, with a warning, an
edit anywhere else. With or without `jq`, an edit inside a repository's `.git/`,
or under a planted `.git`, can be allowed without being judged against the
project's `gate.json` (see the table below). `CLAUDE_GATE_OVERRIDE=1` allows a
single gated edit and records it.

The edited path is resolved the way the kernel would — symlinks followed to the
last component, `..` collapsed — so an alias of a protected file (`~/.claude/CLAUDE.md`,
or `repo/zz/../home/x`) is judged as the file it actually writes.

Denials (an edit-tool write of the marker or into the release store among them), overrides and faults —
never routine allowances, never a marker written through Bash, and, with `jq`,
never an edit to the `.git` paths in the table below — are appended as one
JSON object per line to `~/.claude/gate-log.jsonl` (mode 0600, outside any
repo). That log is the only unbiased signal for where the
governed process is fighting the work rather than protecting it, and an override
that leaves no trace turns the gate back into prose within a week.

#### What this gate does and does not stop

It is **defence-in-depth against drift, not a sandbox**. Treat every line below
as a known, deliberate limit rather than a bug to report:

| Not stopped | Why |
|---|---|
| Writes made through the **Bash tool** (`printf > lib/x`, `sed -i`, `tee`) | Only the edit tools are gated. Gating writes inside arbitrary shell is a false-positive machine, and a gate people disable protects nothing. |
| A **work-item marker written through Bash** | The edit tools are refused on the marker (above); a shell write of `.claude/wi-context.json` is not seen by any hook, so a session can still grant itself a work-item context that way. The drain writes its marker through the shell by design: only the claim step of the skill that owns the work item (the drain's claim, an onboarding step) writes one, and a marker written to get past a refusal is the violation the gate exists to prevent, not a work-item context. Unenforced — a residual, not a claim. |
| An edit-tool write **inside a repository's `.git/`** (its `config`, its hooks), or **under a planted `.git`** | The gate finds a path's project from its work-tree toplevel (`hook_git_toplevel` in `home/hooks/lib.sh`). Inside `.git/` that lookup fails, and so it does under a planted `.git` from which git gets no work tree (an invalid gitfile, for one). A planted `.git` that git accepts as a repository with a work tree makes the lookup succeed instead: it re-roots the path into a nested project, the directory that holds the `.git`, and where that directory has no `.claude/gate.json` of its own the edit is allowed like any edit in an ungated project (with `jq`, as `no-gate`, unlogged). With `jq`, a failed lookup allows the edit silently: nothing is logged or printed, and `no-toplevel` is only the verdict that a `--verdict` caller (`scripts/onboard/record.sh`) reads. Without `jq` a path on either route is skipped as belonging to no gated project, and unless another path in the call is gated the hook writes its generic no-`jq` warning and `fault` record. The marker refusal by name and the release-store refusal run before the lookup and still apply. Unenforced: the code fix, the valid-`.git` route included, is open in AB#747. |
| **Token-parse evasion** in the branch guard — `eval`, `xargs`, nested shells, command substitution, any git subcommand other than `commit` and `push` that writes history or moves a ref on the default branch (porcelain or plumbing — only those two are judged), a refspec form outside the fixed set, a quote read differently inside `$(…)` or `$'…'`, a backslash-newline continuation inside a word | The guard tokenizes; it does not implement a shell grammar. Every unrecognised shape fails **open**, by design. A quote the tokenizer and the shell disagree on inside `$(…)` or `$'…'` can swallow the rest of the line into one word and hide a later command from the guard. The tokenizer keeps a backslash-newline continuation inside the word, where the shell removes it, so a git subcommand split that way is not recognised. Both are accepted as risk, with the tokenizer frozen, at the 2026-11-11 triage (AB#876). Variables are never expanded: a `git -C "$NAME"` (or `${NAME}`) resolves to a literal path only in one allowlisted shape — a plain `NAME=/absolute/path` segment followed exclusively by plain `git` segments joined by `;`, `&&` or a newline, every word's raw spelling checked (the rules are in the header of `home/hooks/guard-default-branch.sh`) — and anything else is judged against the working directory, as before. That lookup trusts the shell's state at the start of the command: a function or alias named `git`, a DEBUG trap, an attribute set on `NAME` (readonly, integer, case-folding) or a non-default `IFS` left by the profile or an earlier Bash call can make what reaches `git -C` differ from the literal path. |
| **This repository's own second layer**: `scripts/git-hooks/reference-transaction` and `pre-push` | In this repository only, once `install.sh` has set `core.hooksPath`, git itself refuses to move local `main` to a commit the server does not have, and `git push` to `main`. It judges the ref, not the text, so it covers most of the token-parse evasions above, here and nowhere else. It is a guardrail with known ways past it: git started inside `.git`, or with `--git-dir` from elsewhere, finds no hook and says nothing while `core.hooksPath` is relative, renaming a branch onto `main` is not seen, and git's own settings switch the hooks off. The full list is in [docs/security.md](docs/security.md#permissions-allow-by-default-with-an-explicit-denylist-r4-req-378). The ruleset on the forge is the boundary. |
| The branch guard's idea of the **default branch**, rewritten from Bash | The guard reads the default branch from local state — the `origin/HEAD` symbolic ref, then `init.defaultBranch` — that any Bash call can change (`git remote set-head`, `git symbolic-ref`, `git config`), and none of those commands is judged. When neither resolves, the guard allows; on a detached HEAD it allows too (`hook_default_branch` in `home/hooks/lib.sh`). Unenforced. |
| A **very large command** costs real time to judge | Cost is linear in size, but bash string handling makes the constant visible: a command containing no `git`, quote or backslash is decided without scanning (≈0.04s at any size), while one that must be scanned runs ≈12–22 µs/KB — about **0.7–1.3s for a dense 60 KB heredoc**. It stays correct; it is not instant. Above 16 KB or 2048 tokens the guard skips the `-C "$NAME"` lookup entirely, so a crafted line cannot make that lookup the slow part; such a `-C` is judged against the working directory, as before. If a hook were ever killed on timeout, the tool call proceeds **unguarded**, so this is a bound worth keeping an eye on rather than a solved problem. |
| **Truncating or deleting the evidence log** with Bash (`rm`, `>`) | Append-only is a convention here, not an enforced property. `Write`/`Edit` of the log, the installed hooks and the generated `settings.json` are denied in `settings.base.json`, which closes the edit-tool half for those files only. A project's `.claude/settings.local.json` is not on that list, so an edit tool can write it — a key such as `disableAllHooks` included — without a prompt; whether a later session honours that key is Claude Code behaviour, not verified here. Open, tracked in AB#1089. |
| Redirecting the log by changing **`HOME`** | There is deliberately no dedicated env override of the log path, but `HOME` still moves it — loudly, since it moves the whole runtime tree. |
| Almost everything when **jq is missing** from `PATH` | The default-branch guard and the forge-landing gate cannot parse their input, so they allow. So does the runtime-currency gate, except for a command whose raw text may hold the governed merge, which it refuses. The tracked-edit gate is the other exception: it fails **closed** for an edit in a project whose `gate.json` declares protected paths (except the `.git` paths above), and still refuses an edit-tool write of the marker, of the override authorization or into the release store; any other edit is allowed. Every hook says so on stderr and writes a jq-free record (`fault`, or `deny` where a gate refuses); `install.sh --check` and `validate-config.sh` both fail when jq is absent. |
| A project that declares **no `gate.json`** | Not gated at all — opting in is per project, on purpose. |

## Work item sources

The `/drain` loop reads work-item sources in this order:
1. **Azure DevOps** via MCP (`@tiberriver256/mcp-server-azure-devops`)
2. **`docs/exec-plan.md`** in the current repo

## Platform ports

Three hexagonal ports keep the harness off any one vendor. Callers use the port;
only the adapters know a platform.

| Port | Contract | Dispatcher | Config | Adapters |
|---|---|---|---|---|
| Board (work items) | [`docs/board-port.md`](docs/board-port.md) | `scripts/boards/port.sh` | `board.env` | `azuredevops`, `github` |
| Forge (code host) | [`docs/forge-port.md`](docs/forge-port.md) | `scripts/forge/port.sh` | `forge.env` | `github`, `azuredevops`, `mock` |
| Feedback (reports about the harness) | [`docs/feedback-port.md`](docs/feedback-port.md) | `scripts/feedback/port.sh` | `feedback.env` (transport only; the harness pins the destination) | `bundle`, `github-issues` |

The forge port covers the whole delivery surface — open a branch, propose a
change, read the checks, read the reviews, land or enqueue — plus a **capability
declaration** the board port does not need: code hosts differ between licence
tiers of the same vendor, so what a platform can do is an answer the adapter
resolves from the platform's own metadata, never a table of vendor names.
Callers ask before relying on a feature, and the port refuses to pass an
undeclared capability through.

```sh
bash scripts/forge/port.sh get_capability --all
bash scripts/forge/port.sh propose_change <branch> --base main --title T --body-file B
```

`--base` is required and has no default: stating the target branch before
proposing is a port operation, not a convention. `land_proposal` is the only
sanctioned route onto a default branch, so it reads the checks and the reviews
first and **refuses to land a change that is not green** (exit `3`) unless the
platform itself enforces required checks — there is no override flag — and every
spelling of the command is listed under `permissions.ask`, because
`Bash(gh pr merge:*)` does not match a port invocation.

The `mock` adapter is offline
and file-backed, so a complete propose → checks → land cycle is rehearsable with
no network and no credentials — which is what the pull-request-gating
conformance run exercises:

```sh
FORGE_CONFORMANCE_ADAPTER=mock bats tests/harness/forge-conformance.bats
```

## What NOT to commit

Nothing runtime — the source/runtime split makes that structural rather than a rule to
remember. `~/.claude/settings.json`, `~/.claude/settings.machine.json` and
`~/.claude/secrets.env` live outside the repo entirely; see `.gitignore` for the leftovers
still produced inside the tree.

## Quality gate & releases

CI runs on every PR (`.github/workflows/ci.yml`) and gates merges on four checks:

| Check | What it guards |
|-------|----------------|
| ShellCheck | `scripts/**/*.sh` (incl. `install.sh`), `home/hooks/*.sh` and every git hook in `scripts/git-hooks/` are correct, portable bash |
| Config & harness lint (`scripts/validate-config.sh`) | JSON parses; agents and skills carry `name` + `description`; dispatch tables route only to agents that exist; no machine-local keys in the shared settings; `home/CLAUDE.md` under its line cap; every hook executable, valid and shellcheck-clean; the generated README component inventory current; the forge contract is versioned and its capability keys match the dispatcher; no code-host access outside `scripts/forge/` |
| BATS (`tests/requirements/`, `tests/harness/`) | the requirement-tagged behaviour tests and the harness tests pass |
| gitleaks | no secret ever lands in the shared repo — a history scan plus a `--no-git` working-tree scan (example files anchored-allowlisted in `.gitleaks.toml`); a local `pre-commit` hook (`scripts/git-hooks/pre-commit`, wired by `install.sh` via `core.hooksPath`) runs the same scan on staged changes before a commit ever leaves the machine, and — because it's tracked tree code — runs on every commit git makes here once wired up, no re-`install.sh` needed after a normal `git pull`. **Known gap, stated plainly rather than left implicit:** `core.hooksPath` is one value shared by the whole repo (all branches, all worktrees), not a per-commit property; a worktree or branch checked out to a commit that predates this hook (or `install.sh` never having been run there) makes git silently run nothing (when the value is an absolute path, only the checkout it names counts, for every worktree) — no warning, no block, no different from before AB#523. CI's two gitleaks scans are the backstop for exactly that gap. |

### Releases (automatic, on merge to `main`)

`.github/workflows/release.yml` re-runs the quality gate, then cuts a release whose
version is derived from the **conventional commits** since the last tag
(`scripts/next-version.sh`):

- `feat:` → minor · `fix:`/`perf:` → patch · `type!:` or `BREAKING CHANGE` → major
- docs/chore/refactor-only merges → **no release**
- the first ever release is pinned to `v0.1.0`

The result is a git tag plus a GitHub Release with auto-generated notes. Nothing is
published until a PR is merged to `main`, so merging is the release approval.

After publishing a release, the workflow records verification evidence on each
delivered requirement's delivery record. It:

1. Runs the requirement-tagged test suite (`tests/requirements/`)
2. Maps each `@verifies REQ-NNN` annotation to its test result (Pass/Fail)
3. Updates each requirement's delivery record with:
   - Verification result (Pass/Fail)
   - Verification method (Automated Test)
   - Verification version (the released version tag)
   - Verification date (release date)
   - Pipeline evidence (GitHub Actions run URL and ID)

The write-back is **board-platform-agnostic** (`BOARD_PLATFORM=azuredevops` today;
JIRA/GitHub adapters can be added later) and runs via `scripts/record-verification.sh`.
For Azure DevOps, the `release` and `detect-candidates` workflows authenticate via GitHub
OIDC federation (`azure/login@v2` using the `AZURE_CLIENT_ID`/`AZURE_TENANT_ID` repo
variables, no secret) to a federated Entra service principal that is a Reader on the AzDO
org plus work-item write on the KjellDev area path only — no code or pipeline rights — see
`scripts/boards/azuredevops.sh`'s `_resolve_auth` (AB#522). The repo secret
**`AZURE_DEVOPS_PAT`** still exists today; it will be deleted once OIDC has a documented
green run history on `main` release traffic, and is kept only as a legacy fallback for the
board adapter where the `az` CLI is unavailable in the meantime. Until either credential is
available, the write-back runs in safe dry-run mode (logs intended updates, exits 0, does
not fail the release).

### Installing a released version

```bash
git clone git@github.com:YOUR-USERNAME/dotfiles-claude.git ~/git/dotfiles-claude
cd ~/git/dotfiles-claude
bash scripts/install.sh --set-origin git@github.com:YOUR-USERNAME/dotfiles-claude.git   # once per machine; type "yes"
bash scripts/install.sh --release vX.Y.Z
```

(That first rollout is what the clone is for; [later ones](#sync-across-machines) run the store's
own copy. The clone's tag is only compared with the pinned origin's: the rollout fetches the tag and the default branch of the pinned
origin, with its history, into a fresh repository of its own to check the tag is reachable
from it.)
