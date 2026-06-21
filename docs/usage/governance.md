# Governance: Centrally-Enforced Managed Settings

This document describes how to deploy centrally-enforced, non-overridable security policy for Claude Code in enterprise or team environments.

## What are managed settings?

Managed settings are configuration rules deployed by an administrator to the OS-level policy store (filesystem path or registry key). They are:

- **Non-overridable** — managed rules take precedence over user, project, and local settings, and users cannot bypass them.
- **Cumulative for deny lists** — if managed settings specify `permissions.deny`, those rules merge with (rather than replace) user-defined deny rules. Individual managed deny entries cannot be removed by users.
- **Enforced at runtime** — Claude Code reads managed settings on startup and enforces them for the entire session.

Managed settings are the mechanism for compliance-driven governance in environments where individual users must not be allowed to weaken security controls.

## Precedence order

Claude Code settings are evaluated in this order (highest to lowest precedence):

1. **Managed settings** (OS-level policy store) — non-overridable
2. **User settings** (`~/.claude/settings.json`)
3. **Project settings** (`<project>/.claude/settings.json`)
4. **CLI flags** (e.g., `--dangerously-skip-permissions`)

For `permissions.deny`, managed rules are **cumulative** — they add to user/project deny lists, and users cannot remove managed entries.

For bypass-disable (`permissions.disableBypassPermissionsMode`), the managed value wins — if set to `"disable"`, users cannot use `--dangerously-skip-permissions` or bypass mode.

## OS-level managed settings paths

Deploy `managed-settings.json` (plain JSON, no comments) to the appropriate OS path:

### macOS

- **Plist (preferred for MDM)**: `~/Library/Preferences/com.anthropic.claudecode.plist` (per-user) or `/Library/Preferences/com.anthropic.claudecode.plist` (system-wide)
- **JSON file**: `/Library/Application Support/ClaudeCode/managed-settings.json`

For macOS deployments, use Jamf or another MDM solution to deploy the plist. Convert the JSON template to plist format using `plutil` or deploy it via a Jamf configuration profile.

### Linux / WSL

- **JSON file**: `/etc/claude-code/managed-settings.json`

Deploy via Ansible, Puppet, or configuration management tools. Ensure the file is owned by root and readable by all users.

### Windows

- **Registry key**: `HKEY_LOCAL_MACHINE\SOFTWARE\Policies\ClaudeCode` (system-wide) or `HKEY_CURRENT_USER\Software\Policies\ClaudeCode` (per-user)
- **JSON file**: `C:\Program Files\ClaudeCode\managed-settings.json`

For Windows deployments, use Group Policy or Intune to set registry values or deploy the JSON file. Convert the JSON keys to registry DWORD/STRING values as needed.

## What this policy enforces (managed-settings.example.json)

The `managed-settings.example.json` template in this repository implements the following centrally-enforced policy:

### 1. Mandatory deny list (credential-file protections)

The same `permissions.deny` list from `settings.example.json` is enforced at the managed level:

- `Bash(sudo:*)` — no privileged command execution
- `secrets.env` — read/write/edit denied (credential file)
- `~/.ssh/**` — read/write/edit denied (SSH keys)
- `~/.aws/**` — read/write/edit denied (AWS credentials)
- `~/.claude.json` — read/write/edit denied (Claude settings token)

**Why?** These files never legitimately need to be read or modified by agents. Denying them at the managed level prevents prompt-injected agents from exfiltrating credentials, even if a user inadvertently grants broad permissions.

### 2. Bypass mode disabled

`permissions.disableBypassPermissionsMode: "disable"` prevents users from using `--dangerously-skip-permissions` or enabling bypass mode in settings.

**Why?** Bypass mode disables all permission prompts, including managed deny rules. Disabling it ensures that the deny list is always enforced.

### 3. MCP servers restricted to approved list

`allowManagedMcpServersOnly: true` and `allowedMcpServers: ["azure-devops"]` restrict Claude Code to only the Azure DevOps MCP server.

**Why?** MCP servers have filesystem and network access. Restricting the allowed list to a curated set prevents users from connecting arbitrary third-party MCPs that may have security or data-privacy implications.

### 4. Plugin marketplace sources restricted

`strictKnownMarketplaces: true` restricts plugin installations to known, trusted marketplace sources (Claude Code official marketplace and any sources explicitly configured in `extraKnownMarketplaces`).

**Why?** Untrusted plugin sources may distribute malicious or poorly-vetted extensions. Restricting marketplace sources reduces supply-chain risk.

## How to deploy the template

1. **Copy the template** from this repository to your deployment tool (Jamf, Intune, Ansible, etc.):
   ```sh
   cp managed-settings.example.json /path/to/deployment/package/
   ```

2. **Deploy it to the OS-level managed path** (see above) using your organization's standard configuration-management workflow.

3. **Verify deployment** on a test machine:
   ```sh
   # macOS
   cat "/Library/Application Support/ClaudeCode/managed-settings.json"

   # Linux/WSL
   cat /etc/claude-code/managed-settings.json

   # Windows (check registry or file)
   type "C:\Program Files\ClaudeCode\managed-settings.json"
   ```

4. **Test enforcement** by attempting a blocked operation (e.g., `Read(secrets.env)`) in Claude Code — it should be denied even if the user's `settings.json` allows it.

## Stricter options (not enabled by default)

The template intentionally does **not** enable two stricter managed settings:

### allowManagedPermissionRulesOnly

If set to `true`, only managed permission rules apply — users cannot add their own `permissions.allow` or `permissions.deny` rules.

**Why it's not enabled:** This setting removes user/project autonomy to grant additional permissions for workflow-specific tools. The current template balances security and autonomy by enforcing a mandatory deny list while still allowing users to add their own rules for project-specific needs.

**When to enable it:** In zero-trust environments where all permission grants must be centrally approved and users have no autonomy to expand the allowed set.

### strictPluginOnlyCustomization

If set to `true`, only plugins (not user-level or project-level agents/skills) are allowed. Users cannot create agents, skills, or hooks in `~/.claude/agents/` or `<project>/.claude/agents/`.

**Why it's deliberately omitted:** **This entire system's agents and skills are user-scoped** in `~/.claude/agents/`. Enabling `strictPluginOnlyCustomization` would block the orchestrator, refinement agent, feature-builder, and all other playbooks in this repository from running. It is fundamentally incompatible with the dotfiles-claude model.

**When to enable it:** In plugin-only environments where all agent logic must be distributed as signed, versioned plugins from the official marketplace. If you enable this, you must repackage the dotfiles-claude agents as a plugin or accept that the orchestration/refinement system will not work.

## Rollback

If managed settings cause unintended breakage, remove the file from the OS-level path and restart Claude Code:

```sh
# macOS
sudo rm "/Library/Application Support/ClaudeCode/managed-settings.json"

# Linux/WSL
sudo rm /etc/claude-code/managed-settings.json

# Windows
del "C:\Program Files\ClaudeCode\managed-settings.json"
```

Users' `~/.claude/settings.json` will remain intact and will take effect once the managed settings are removed.

## Acceptable and prohibited agent actions

This section documents what agents may and may not do, regardless of user or project settings. These rules are the baseline for all agent activity; stricter project-specific rules may be layered on top.

### Acceptable agent actions

Agents are permitted to:

- **Read and write code** — create, edit, and delete source files, tests, configuration, and documentation within the project scope.
- **Run tests and verification** — invoke test frameworks, linters, formatters, and other quality tools.
- **Open PRs and commit changes** — create commits, push branches, and open pull requests for review (subject to pre-commit hooks and signing requirements).
- **Query and update the board** — read work items, claim items (via atomic assignment), update state and fields, and write verification evidence to Requirement Deliveries.
- **Invoke approved MCP servers** — connect to MCP servers on the `allowedMcpServers` list (e.g., `azure-devops`) for board operations and external integrations.
- **Install project dependencies** — run `npm install`, `pip install`, `cargo build`, etc., to satisfy project build requirements.
- **Read public documentation and configuration** — access README, docs/, CI config, and other non-sensitive project files.

### Prohibited agent actions

Agents are prohibited from:

- **Accessing credential files** — reading, writing, or editing `secrets.env`, `~/.ssh/**`, `~/.aws/**`, `~/.claude.json`, or any file matched by the managed `permissions.deny` list.
- **Running privileged commands** — invoking `sudo`, `su`, or any command that escalates privileges (blocked by `Bash(sudo:*)` deny rule).
- **Bypassing permission prompts** — using `--dangerously-skip-permissions` or enabling bypass mode (blocked by `permissions.disableBypassPermissionsMode: "disable"`).
- **Connecting to unapproved MCP servers** — loading MCP servers not on the `allowedMcpServers` list (blocked by `allowManagedMcpServersOnly: true`).
- **Installing untrusted plugins** — downloading plugins or extensions from sources not in `strictKnownMarketplaces` (blocked by `strictKnownMarketplaces: true`).
- **Modifying managed settings** — editing or removing `managed-settings.json` from the OS-level path (file is owned by root or deployed via MDM; not writable by agents or users).
- **Force-pushing to main/master** — running `git push --force` on protected branches (should be blocked by branch protection rules; agents should never attempt this).
- **Skipping hooks or signing** — using `--no-verify`, `--no-gpg-sign`, or other flags to bypass pre-commit hooks or commit signing requirements.

Violations of these prohibitions may indicate prompt injection, misconfiguration, or a compromised agent session. See [incident-response.md](incident-response.md) for the containment and recovery procedure.

## Shadow AI policy

**Use the sanctioned configuration.** The dotfiles-claude agent configuration is the organization's approved AI tooling for board-driven development. Do not use unmanaged or shadow AI tools alongside or in place of this system.

### What is shadow AI?

Shadow AI is the use of AI tools or services that are:

- **Not approved** by the organization's security or engineering leadership.
- **Not governed** by the managed settings, deny-list, or observability infrastructure.
- **Not traceable** via the board audit trail or OpenTelemetry traces.

Examples of shadow AI that violate this policy:

- **Personal ChatGPT accounts** used to generate code or work item descriptions for board items, bypassing the agent runtime's deny-list and observability.
- **Unapproved LLM plugins** or editor extensions that access the repository or board outside the dotfiles-claude configuration.
- **Locally-modified agent scripts** (`~/.claude/agents/*`) that disable managed settings, bypass permission prompts, or exfiltrate data.
- **Third-party MCP servers** not on the `allowedMcpServers` list, connected via local settings overrides.

### Why is shadow AI prohibited?

Shadow AI creates ungoverned risk:

- **No deny-list enforcement** — personal LLM accounts or unapproved tools do not honor the managed `permissions.deny` rules, so they may read or leak credential files.
- **No attribution** — actions taken via shadow AI are not stamped with `RUNNER_ID` or logged in `System.History`, so incidents cannot be traced.
- **No observability** — telemetry traces do not capture shadow AI tool calls, so forensics and anomaly detection are blind.
- **Supply-chain risk** — unapproved plugins or MCP servers may be malicious, outdated, or poorly vetted.

### Enforcement

If you need an AI capability not provided by the sanctioned dotfiles-claude configuration:

1. **File a Requirement** on the board (see [feedback.md](feedback.md)) requesting the new capability.
2. **Wait for approval and delivery** via the normal refinement → orchestrator → release pipeline.
3. **Do not install or use unapproved tools** in the meantime.

Violations of the shadow AI policy may result in:

- Revocation of board access (PAT revoked).
- Removal from the runner roster.
- Escalation to security or compliance teams.

If you discover someone using shadow AI (e.g., a teammate sharing LLM-generated code that bypassed the agent runtime), report it to your team lead or security contact. Do not attempt to investigate or remediate on your own — follow the [incident-response.md](incident-response.md) runbook.

## Related

- [Install and setup](install.md) — per-user settings and PAT configuration
- [settings.example.json](../../settings.example.json) — user-level deny-list posture (the base policy this builds on)
- [Agent conventions](../agent-conventions.md) — shared contract for specialist agents
- [Incident response](incident-response.md) — containment and recovery for agent compromise or security events
