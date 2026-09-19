# dotfiles-claude

Personal Claude Code configuration — agents, orchestration, and global standards.

This repo is the **source** tree; `~/.claude` is the **runtime** tree. `scripts/install.sh`
projects the authored config under `home/` into a real `~/.claude` directory via symlinks.
Runtime state (sessions, history, telemetry, caches) lives only in `~/.claude` and never
enters git.

See **[Team adoption and usage docs](docs/usage/README.md)** for install, workflows, and project integration guides.

## Structure

```
dotfiles-claude/
├── home/                            # projection boundary — ONLY this ships to ~/.claude
│   ├── CLAUDE.md                    # Global instructions for every project
│   ├── settings.base.json           # Shared settings (no machine-local keys)
│   ├── settings.machine.example.json # Seed for the untracked ~/.claude/settings.machine.json
│   ├── agents/
│   │   ├── orchestration/
│   │   │   ├── orchestrator.md      # Reads backlog, dispatches agents, tracks progress
│   │   │   ├── refinement.md        # Authors Stories/Requirements to the board
│   │   │   ├── retrospective.md     # End-of-drain analysis, opens improvement PRs
│   │   │   ├── requirements.md      # Authors Requirements + Screenplay acceptance
│   │   │   └── learnings-capture.md # Writes session learnings back to project CLAUDE.md
│   │   ├── development/
│   │   │   ├── feature-builder.md   # Implements features from work items
│   │   │   ├── debugger.md          # Fixes bugs methodically
│   │   │   └── refactor-advisor.md  # Behavior-preserving cleanups
│   │   ├── quality/
│   │   │   ├── test-writer.md       # Writes tests after feature work
│   │   │   ├── pr-reviewer.md       # Reviews PRs before merge
│   │   │   ├── security-reviewer.md # Security pass for sensitive changes
│   │   │   ├── qa-critique.md       # Judges QA health + scores Screenplay adoption
│   │   │   └── board-auditor.md     # Audits board hygiene
│   │   ├── documentation/
│   │   │   └── docs-writer.md       # READMEs, guides, changelog entries
│   │   └── devops/
│   │       └── devops-engineer.md   # CI/CD, pipelines, infra, Azure
│   ├── hooks/                       # PreToolUse/SessionStart hooks
│   └── skills/                      # One directory per skill, linked individually
│
├── scripts/
│   ├── install.sh                   # Projects home/ into ~/.claude (--dry-run, --check)
│   ├── validate-config.sh           # Config + agent linter (CI gate)
│   └── boards/                      # Board port + adapters → ~/.claude/boards
│
├── tests/
│   ├── requirements/                # Requirement-tagged BATS suites
│   └── harness/                     # Harness tests (install.sh, hooks)
│
└── templates/
    ├── project-claude.md            # Starter .claude/CLAUDE.md for new repos
    └── projects-index.md            # Cross-repo priority index for orchestrator
```

The transitional root `agents`, `hooks`, `skills` and `CLAUDE.md` symlinks are gone as of
Phase 2. A machine still on the old whole-repo symlink (`~/.claude` → this repo) now has a
**degraded harness**: hooks and agent discovery no longer resolve, because those paths only
exist under `home/` now. That machine **must run `bash scripts/install.sh`** before further
use. The repo-root `settings.json` is kept a little longer, purely so a `git pull` on such a
machine doesn't leave Claude Code without settings entirely — it is a transitional real-file
copy of `home/settings.base.json` (see below) and it, too, is removed once every machine is
migrated (Phase 7).

## Setup (new machine)

```bash
git clone git@github.com:YOUR-USERNAME/dotfiles-claude.git ~/git/dotfiles-claude
cd ~/git/dotfiles-claude
bash scripts/install.sh
```

`install.sh` is idempotent and self-verifying:

| Command | Effect |
|---------|--------|
| `bash scripts/install.sh` | Applies the projection (migrating a legacy `~/.claude` symlink on first run) |
| `bash scripts/install.sh --dry-run` | Prints every action, changes nothing |
| `bash scripts/install.sh --check` | Verifies links, generated settings and source-tree purity; non-zero exit on drift |
| `bash scripts/install.sh --no-mcp` | Skips MCP server registration |

Then edit `~/.claude/secrets.env` with your AzDO credentials and re-run to register MCP servers.

### Settings layering

`~/.claude/settings.json` is **generated, never edited and never committed**:

```
home/settings.base.json  +  ~/.claude/settings.machine.json  →  ~/.claude/settings.json
   (shared, tracked)          (machine-local, untracked)           (generated)
```

The overlay is untracked and unreviewed, so it is confined to an **allowlist**: only
`model`, `effortLevel` and `tui` are honoured, seeded from
`home/settings.machine.example.json` on first install. Any other key is dropped with a
warning naming it — the overlay can never weaken `permissions.deny`/`ask` or replace the
hooks block. Shared policy (permissions, hooks, plugins) lives in `settings.base.json` where
it is reviewed, and `validate-config.sh` gates its security content in CI. The overlay is
settings only: **no secrets** — those belong in `~/.claude/secrets.env` (mode 0600).

Every allowlisted key must be inert **data**. Settings that name a command Claude Code
executes — `hooks`, and `statusLine` (`{"type":"command","command":…}`) — are deliberately
excluded: allowing one would make an unreviewed, untracked file a remote-code-execution
path. Set those in the tracked, reviewed `settings.base.json` instead.

`install.sh --check` re-renders the merge and compares it against the installed file, so a
hand-edit of `~/.claude/settings.json` is caught even if it keeps the `_generated` marker.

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

Plain git — there is no auto-commit wrapper:

```bash
cd ~/git/dotfiles-claude && git pull
bash scripts/install.sh      # only needed when the projection map changed
```

## New project setup

```bash
mkdir -p your-repo/.claude
cp ~/.claude/templates/project-claude.md your-repo/.claude/CLAUDE.md
# Edit the file — fill in stack, work item source, test command

# If this project uses the board integration (write-back to Azure DevOps):
cp ~/.claude/templates/board.env.example your-repo/board.env
# Edit board.env — fill in your org, project, component, and component ID
```

## Work item sources

The orchestrator reads in this order:
1. **Azure DevOps** via MCP (`@tiberriver256/mcp-server-azure-devops`)
2. **`docs/exec-plan.md`** in the current repo
3. **`~/projects/index.md`** for cross-repo priority

## What NOT to commit

Nothing runtime — the source/runtime split makes that structural rather than a rule to
remember. `~/.claude/settings.json`, `~/.claude/settings.machine.json` and
`~/.claude/secrets.env` live outside the repo entirely; see `.gitignore` for the leftovers
still produced inside the tree.

## Quality gate & releases

CI runs on every PR (`.github/workflows/ci.yml`) and gates merges on four checks:

| Check | What it guards |
|-------|----------------|
| ShellCheck | `scripts/*.sh` (incl. `install.sh`) and the deprecated `setup.sh`/`shell-sync.sh` are correct, portable bash |
| Config & agent lint (`scripts/validate-config.sh`) | example JSON parses; every agent has `name` + `description` frontmatter |
| BATS (`tests/requirements/`, `tests/harness/`) | the requirement-tagged behaviour tests and the harness tests pass |
| gitleaks | no secret ever lands in the shared repo (example files allowlisted in `.gitleaks.toml`) |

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
git clone --branch vX.Y.Z --depth 1 \
  git@github.com:YOUR-USERNAME/dotfiles-claude.git ~/git/dotfiles-claude
cd ~/git/dotfiles-claude && bash scripts/install.sh
```
