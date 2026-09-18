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

Transitional root symlinks (`agents`, `skills`, `hooks`, `CLAUDE.md`, `settings.json`) point
into `home/` so a machine whose `~/.claude` is still the old whole-repo symlink keeps working
until `install.sh` has run. They are removed once every machine is migrated.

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

Machine-local keys (`model`, `effortLevel`, `tui`) live **only** in the overlay — seeded from
`home/settings.machine.example.json` on first install. Shared settings (permissions, hooks,
plugins) go in `settings.base.json`. On conflict the machine overlay wins.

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
For Azure DevOps it requires a repo secret **`AZURE_DEVOPS_PAT`** with work-item write
scope. Until the secret is configured, the write-back runs in safe dry-run mode (logs
intended updates, exits 0, does not fail the release).

### Installing a released version

```bash
git clone --branch vX.Y.Z --depth 1 \
  git@github.com:YOUR-USERNAME/dotfiles-claude.git ~/git/dotfiles-claude
cd ~/git/dotfiles-claude && bash scripts/install.sh
```
