# Install and Setup

> **⚠ DEPRECATED — this page describes the retired `setup.sh` flow.**
>
> Install with **`bash scripts/install.sh`** instead. `setup.sh` is now inert (it prints a
> pointer and exits): it made `~/.claude` a symlink to the repo, passed your PAT in argv where
> the process table exposes it, installed npx packages unpinned, and sourced `secrets.env`.
> `install.sh` projects `home/` into a real `~/.claude` directory, generates `settings.json`
> from a reviewed base plus a machine overlay, and is idempotent and self-verifying
> (`--dry-run`, `--check`).
>
> See the **[repo README](../../README.md)** for the current install, settings-layering and
> MCP-credential instructions. This page is rewritten in the Phase 7 doc purge.

How to install dotfiles-claude and make it your global agent/skill set.

## What this repo does

dotfiles-claude is a set of Claude Code agents, orchestration logic, and board integration scripts that turn Claude into a backlog-draining system. When installed, it:

- Provides global agents (orchestrator, refinement, feature-builder, test-writer, etc.) that operate across all your projects.
- Integrates with Azure DevOps (or other boards via adapters) to read, claim, and update work items.
- Verifies delivered Requirements by harvesting `@verifies REQ-NNN` annotations from passing tests and stamping evidence on Requirement Deliveries.

## Install model: clone the repo as ~/.claude per person

Each person clones the repo and symlinks it to `~/.claude`, making the repo's agents and skills the global set for that machine.

This is a **per-person install**, not a per-project install. Once installed, the agents are available in every Claude Code session on that machine.

### 1. Clone the repo

```sh
git clone git@github.com:YOUR-USERNAME/dotfiles-claude.git ~/git/dotfiles-claude
cd ~/git/dotfiles-claude
```

Replace `YOUR-USERNAME` with your GitHub username (or the org that hosts your fork).

### 2. Run setup.sh

```sh
bash setup.sh
```

This script:

1. **Backs up any existing `~/.claude`** to `~/.claude.backup.<timestamp>` (so you can restore your prior local skills/agents if needed).
2. **Symlinks `~/.claude` → the cloned repo**, making the repo's agents and skills the global set.
3. **Creates `settings.json` from `settings.example.json`** (if it doesn't already exist).
4. **Creates `secrets.env` from `secrets.env.example`** (if it doesn't already exist) and sets it to `chmod 600`.

After running `setup.sh`, your `~/.claude` points to the repo. Any changes you make to agent files or scripts in the repo are immediately live.

### 3. Fill in secrets (PAT)

Edit `~/.claude/secrets.env` and set your Azure DevOps Personal Access Token (PAT):

```sh
# secrets.env
export AZURE_DEVOPS_EXT_PAT=your-pat-here
export AZURE_DEVOPS_AUTH_METHOD=pat
```

**Why `AZURE_DEVOPS_AUTH_METHOD=pat`?** The Azure DevOps MCP server requires this environment variable to be set alongside the PAT, or it silently ignores the token and fails auth. This is a known gotcha documented in `~/.claude/memory/azdo-mcp-auth-pat.md`.

**Never commit `secrets.env` or `settings.json`.** These files are gitignored. Your PAT stays local.

### 4. Permissions & deny-by-default

The `settings.example.json` implements a **pragmatic deny-list posture** balancing autonomy with safety:

- **Broad allow list** — `Bash(*)`, `Read(*)`, `Write(*)`, `Edit(*)`, `MultiEdit(*)` — preserving unattended agent autonomy.
- **Deny dangerous operations** — `permissions.deny` blocks clearly-risky patterns that agents never legitimately need:
  - `Bash(sudo:*)` — privileged commands.
  - Credential files — `secrets.env`, `~/.ssh/**`, `~/.aws/**`, `~/.claude.json` — blocking read/write/edit to prevent prompt-injected agents from exfiltrating secrets.
- **No bypass allowed** — `skipDangerousModePermissionPrompt` is removed; every dangerous operation prompts.

**What's NOT denied:** workflow-essential tools — `git`, `gh`, `az`, `bats`, `shellcheck`, `jq`, `curl`, `rm -f`, `find`, `sed`, `python3`, `ruby` — remain allowed. This is a deny-list approach, not a curated allowlist.

**To adopt this posture in your live `settings.json`:**

1. Copy `permissions.deny` from `settings.example.json` to your `~/.claude/settings.json`.
2. Remove `skipDangerousModePermissionPrompt` if present.
3. Restart Claude Code to reload settings.

**Managed settings (team/Enterprise enforcement):** For centrally-enforced permissions, set `managedSettings` and `allowManagedPermissionRulesOnly` in settings. This makes permission rules non-overridable by individual users. This capability exists in Claude Code but is not configured by default in this repo (deferred to team/org policy).

### 5. Create a per-project board.env

Each project that uses the board integration needs a `board.env` file at its repository root. Copy the template:

```sh
# In your project directory (not in dotfiles-claude)
cp ~/.claude/templates/board.env.example ./board.env
```

Edit `board.env` and fill in your board coordinates:

```sh
# board.env
BOARD_PLATFORM=azuredevops
AZDO_ORG=your-org
AZDO_PROJECT=YourProject
AZDO_COMPONENT=your-component
AZDO_COMPONENT_ID=123
```

- `AZDO_ORG` — your Azure DevOps organization name (from `dev.azure.com/<org>`).
- `AZDO_PROJECT` — the project name.
- `AZDO_COMPONENT` — the component name (the work item representing this project on the board).
- `AZDO_COMPONENT_ID` — the work item ID of the component.

**`board.env` is NOT a secret.** It contains only project identifiers, not credentials. Commit it to the project repo so everyone on the team shares the same board coordinates.

## Updating via git pull

To pick up new agents, scripts, or docs from the upstream repo:

```sh
cd ~/git/dotfiles-claude
git pull
```

Because `~/.claude` is a symlink to the repo, the update is immediately live. No need to re-run `setup.sh`.

## Restoring prior local skills/agents

If you had local agents or skills in `~/.claude` before running `setup.sh`, they were backed up to `~/.claude.backup.<timestamp>`. To restore them:

1. Unlink the symlink:
   ```sh
   rm ~/.claude
   ```

2. Restore the backup:
   ```sh
   mv ~/.claude.backup.<timestamp> ~/.claude
   ```

You can also cherry-pick specific agents or skills from the backup into the repo if you want to merge them.

## Per-project setup (optional)

If a project has its own `.claude/CLAUDE.md` file (project-specific instructions), Claude Code will read both:

1. `~/.claude/CLAUDE.md` (global instructions from this repo)
2. `<project>/.claude/CLAUDE.md` (project-specific instructions)

The project-level file can override or extend the global one. See `~/.claude/templates/project-claude.md` for a starter template.

## What happens in a Claude Code session

When you start a Claude Code session:

1. Claude loads `~/.claude/CLAUDE.md` (the global instructions).
2. If the project has `.claude/CLAUDE.md`, Claude loads that too.
3. If you invoke an agent (e.g., "work the backlog"), Claude reads the agent's playbook from `~/.claude/agents/orchestration/orchestrator.md`.
4. The agent sources board configuration from the project's `board.env` (via `scripts/boards/load-config.sh`).
5. The agent uses the board port (`scripts/boards/port.sh`) to interact with Azure DevOps (or other platforms).

Everything operates on the **current project's board coordinates**, not a hardcoded default. The agents are global, but the board they target is per-project.

## Multi-person setup

When multiple people work the same board, each person:

1. Clones the repo and runs `setup.sh` on their own machine.
2. Sets their own PAT in `~/.claude/secrets.env`.
3. Uses the same `board.env` (committed to the project repo) so everyone targets the same board.

Each person's PAT is their own; the board coordinates are shared.

See [parallel-multi.md](parallel-multi.md) for the atomic claim protocol and assignment-aware selection that makes this safe.

## Related

- [Parallel workflow (single person)](parallel-single.md) — the basics when you're the only runner
- [Parallel workflow (multiple people)](parallel-multi.md) — atomic claim and assignment-aware selection for teams
- [Board flow](board-flow.md) — the full plan → refinement → orchestrator → release loop
- [Project integration](project-integration.md) — layer verification onto existing ACA requirement-test pipelines
