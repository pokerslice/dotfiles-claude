# dotfiles-claude

Personal Claude Code configuration — agents, orchestration, and global standards.
Lives at `~/.claude` via symlink.

## Structure

```
dotfiles-claude/
├── CLAUDE.md                        # Global instructions for every project
├── settings.example.json            # MCP and permissions template (copy to settings.json)
├── shell-sync.sh                    # Auto pull/push wrapper for your shell
├── setup.sh                         # One-time machine setup
│
├── agents/
│   ├── orchestration/
│   │   ├── orchestrator.md          # Reads backlog, dispatches agents, tracks progress
│   │   └── learnings-capture.md    # Writes session learnings back to project CLAUDE.md
│   ├── development/
│   │   ├── feature-builder.md       # Implements features from work items
│   │   └── debugger.md              # Fixes bugs methodically
│   ├── quality/
│   │   ├── test-writer.md           # Writes tests after feature work
│   │   ├── pr-reviewer.md           # Reviews PRs before merge
│   │   └── security-reviewer.md    # Security pass for sensitive changes
│   └── devops/
│       └── devops-engineer.md       # CI/CD, pipelines, infra, Azure
│
└── templates/
    ├── project-claude.md            # Starter .claude/CLAUDE.md for new repos
    └── projects-index.md            # Cross-repo priority index for orchestrator
```

## Setup (new machine)

```bash
git clone git@github.com:YOUR-USERNAME/dotfiles-claude.git ~/git/dotfiles-claude
cd ~/git/dotfiles-claude
bash setup.sh
```

Then edit `~/.claude/settings.json` with your AzDO credentials.

## Auto-sync (optional)

Add to `~/.zshrc`:
```bash
source ~/git/dotfiles-claude/shell-sync.sh
```

This pulls config on claude start and pushes any changes on exit.

## New project setup

```bash
mkdir -p your-repo/.claude
cp ~/.claude/templates/project-claude.md your-repo/.claude/CLAUDE.md
# Edit the file — fill in stack, work item source, test command
```

## Work item sources

The orchestrator reads in this order:
1. **Azure DevOps** via MCP (`@tiberriver256/mcp-server-azure-devops`)
2. **`docs/exec-plan.md`** in the current repo
3. **`~/projects/index.md`** for cross-repo priority

## What NOT to commit

See `.gitignore` — specifically:
- `settings.json` (contains your PAT)
- Claude runtime dirs (`cache/`, `sessions/`, `transcripts/`, etc.)
