# Sandboxing: Blast-Radius Containment

Sandboxing restricts Claude Code's filesystem and network access to contain the blast radius if an agent is compromised or makes a mistake. When enabled, the OS enforces isolation: Bash commands run in a restricted environment that can only access explicitly allowed paths and domains.

AB#534: as of this change, `home/settings.base.json` — the file `scripts/install.sh` actually renders to every installed machine's `~/.claude/settings.json` — carries this same `sandbox` block, so sandboxing is part of the installed default, not only a template a user could adopt manually. Its `sandbox.filesystem.allowWrite` adds one entry beyond `${PROJECT_DIR}`/`${TMPDIR}`: `$HOME/.claude/gate-log.jsonl`, because the tracked-edit gate hook writes its audit log there, outside the project tree; `install.sh` absolutizes the literal `$HOME/` prefix at render time, the same way it already does for hook commands.

## What sandboxing does

1. **Filesystem isolation** — Bash commands can only read/write paths in the allowed list. Access to the rest of the filesystem is blocked at the OS level.
2. **Network isolation** — Bash commands can only reach domains in the allowed list. Other network access fails.
3. **Blast-radius containment** — A compromised agent cannot exfiltrate credentials from `~/.ssh`, cannot write outside the project directory, and cannot reach arbitrary hosts.

## Configuration

### User settings (`settings.example.json`)

```json
{
  "sandbox": {
    "enabled": true,
    "filesystem": {
      "allowRead": ["${PROJECT_DIR}", "${TMPDIR}"],
      "allowWrite": ["${PROJECT_DIR}", "${TMPDIR}"]
    },
    "network": {
      "allowedDomains": [
        "dev.azure.com",
        "github.com",
        "raw.githubusercontent.com",
        "objects.githubusercontent.com",
        "codeload.github.com"
      ]
    }
  }
}
```

- **`${PROJECT_DIR}`** — the repo/project directory where Claude Code is running.
- **`${TMPDIR}`** — the system temp directory for scratch files.
- **allowedDomains** — the workflow needs Azure DevOps (board operations), GitHub (PR creation, gh CLI), and GitHub content CDN (dependency downloads for bats-core and gitleaks).

### Managed settings (`managed-settings.example.json`)

Admins can enforce sandboxing by deploying a managed settings file (see [governance.md](governance.md) for deployment paths):

```json
{
  "sandbox": {
    "enabled": true,
    "network": {
      "allowedDomains": [
        "dev.azure.com",
        "github.com",
        "raw.githubusercontent.com",
        "objects.githubusercontent.com",
        "codeload.github.com"
      ]
    }
  }
}
```

Stricter enforcement options:
- **`sandbox.filesystem.allowManagedReadPathsOnly`** (boolean) — if `true`, user/project settings cannot add additional read paths beyond the managed list. Not enabled by default because it could break workflows with unlisted needs.
- **`sandbox.network.allowManagedDomainsOnly`** (boolean) — if `true`, user/project settings cannot add additional domains beyond the managed list. Not enabled by default because it could break workflows with unlisted needs.

Use these stricter options only after verifying that the managed allowlists cover all workflow needs.

## Autonomy caveat

Sandboxing is opt-in (not enforced by default) because an incomplete allowlist breaks autonomous operation. If the agent needs to reach a domain or path that is not allowed, the Bash command fails and the workflow stops.

Before enabling sandboxing:
1. Verify that the filesystem allowlist covers the project directory and any scratch paths the workflow uses.
2. Verify that the network allowlist covers Azure DevOps, GitHub, and any other hosts the workflow needs (dependency CDNs, test APIs, etc.).

If a workflow breaks after enabling sandboxing, check the error message to see which path or domain was blocked, then add it to the allowlist.

## How the workflow's hosts are covered

The default allowlist covers the dotfiles-claude workflow:
- **dev.azure.com** — board queries, work-item creation/update via Azure DevOps REST API.
- **github.com** — PR creation, issue filing via `gh` CLI.
- **raw.githubusercontent.com**, **objects.githubusercontent.com**, **codeload.github.com** — GitHub content CDN for dependency downloads (bats-core for testing, gitleaks for secret scanning).

If you add additional workflow steps (e.g., posting Slack notifications, querying a test API), add those domains to the allowlist.

## Verification

The requirement test suite verifies that the example configuration files enable sandboxing and include the required allowlists:

```bash
/opt/homebrew/bin/bash /tmp/bats/bin/bats tests/requirements/req-380.bats
```

This test is part of the CI quality gate and must pass before a release can ship.
