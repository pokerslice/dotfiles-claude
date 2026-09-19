# Incident Response: Agent Compromise or Security Event

This runbook guides you through responding to a suspected agent compromise, credential leak, or other security incident involving the dotfiles-claude agent runtime.

## Detection signals

Watch for these indicators of compromise or anomalous agent behavior:

- **Unauthorized board updates** — work items changed by a runner identity you don't recognize, or state transitions with no corresponding PR or verification evidence.
- **Credential-file access attempts** — permission denials for `secrets.env`, `~/.ssh/**`, `~/.aws/**` in Claude Code logs or telemetry traces (indicates prompt injection or policy bypass attempt).
- **Unexpected PR activity** — PRs opened by the orchestrator on work items that were never claimed, or PRs that bypass pre-commit hooks or signing.
- **Anomalous tool invocations** — high-volume Bash calls to network utilities (`curl`, `wget`, `nc`), file exfiltration patterns, or attempts to disable managed settings.
- **Stale or rogue runner claims** — work items claimed by a runner identity that is not part of the team's active roster, or claims that persist far beyond the stale-claim threshold.
- **Telemetry gaps** — missing or incomplete OTLP traces for a runner session that should have exported telemetry (may indicate tampering or sideloaded agents).

If observability is enabled (see [observability.md](observability.md)), your SIEM or telemetry backend may alert on these patterns automatically. If you see any of the above, proceed to containment.

## Immediate containment

Take these actions immediately to stop further damage. Do not wait for a full investigation.

### 1a. Compromised service principal (primary path, AB#522)

CI's board credential is a federated Entra service principal (`dotfiles-claude-ci`, no
stored secret) rather than a PAT. If that identity is suspected compromised (leaked
`client-id`/`tenant-id`, a hijacked federated-credential subject, unexpected board writes
attributed to the CI runner identity):

1. In Entra ID, delete the service principal's federated credential (or the whole app
   registration) — this immediately invalidates every future OIDC token exchange; nothing
   to "revoke" like a bearer token since none is ever issued to a caller you don't control.
2. In Azure DevOps, remove the service principal's org entitlement (Organization Settings →
   Users) so even a still-valid token can no longer authenticate to the org.
3. Re-provision (new federated credential, new org entitlement) only after the investigation
   confirms the compromise vector — do not just re-add the same subject.

### 1b. Revoke and rotate the Azure DevOps PAT (legacy fallback)

The PAT is only used as a fallback where the `az` CLI / OIDC path above is unavailable — see
1a first if the CI service principal is what's suspected compromised. If a PAT is still in
use anywhere (a machine's `secrets.env`, an old CI secret), revoke it to cut off write access
to the board.

```bash
# Revoke the PAT via Azure DevOps UI
# 1. Navigate to https://dev.azure.com/<your-org>/_usersSettings/tokens
# 2. Find the PAT used by the orchestrator (check secrets.env for the token name)
# 3. Click Revoke

# Alternative: if you have multiple PATs, revoke all of them and regenerate a fresh one
# (This is the safest option if you're unsure which PAT was compromised)
```

After revoking, generate a new PAT with the minimum required scopes:

- `Work Items (Read, Write)`
- `Code (Read, Write)` — only if agents open PRs directly

Update `secrets.env` with the new PAT:

```bash
# On each person's machine and each runner
vim ~/.claude/secrets.env

# Update the line:
export AZURE_DEVOPS_EXT_PAT=<NEW_PAT>
```

### 2. Sign out of az CLI and kill short-lived tokens

If the agent uses the `az` CLI with a device-code or browser-based flow (rather than a PAT), sign out to invalidate cached tokens.

```bash
# Sign out of az CLI (invalidates locally cached tokens)
az logout

# Clear any cached AAD tokens (if using MCP with AAD)
rm -f ~/.azure/msal_token_cache.json
rm -f ~/.azure/accessTokens.json
```

### 3. Disable the runner

If the compromise is tied to a specific runner identity (e.g., a CI job or scheduled cron), stop the runner immediately.

```bash
# For GitHub Actions workflows
gh workflow disable <workflow-name>

# For cron jobs
crontab -e
# Comment out or remove the orchestrator cron entry

# For systemd timers
sudo systemctl stop dotfiles-claude-orchestrator.timer
sudo systemctl disable dotfiles-claude-orchestrator.timer

# For macOS launchd
launchctl unload ~/Library/LaunchAgents/com.tillstrand.dotfiles-claude-orchestrator.plist
```

### 4. Stop scheduled workflows and cron jobs

Check all machines and CI runners for scheduled agent execution.

```bash
# List active cron jobs
crontab -l

# List systemd timers
systemctl list-timers

# List GitHub Actions workflows
gh workflow list

# Disable all dotfiles-claude orchestrator invocations until the investigation is complete
```

### 5. Reclaim and clear active claims

Query the board for all work items currently claimed by the compromised runner, and clear the assignments.

```bash
# Set up auth (use a fresh PAT if the old one was revoked)
export AZURE_DEVOPS_AUTH_METHOD=pat
export AZURE_DEVOPS_EXT_PAT=<NEW_PAT>
source board.env

# Query items assigned to the compromised runner
# (Replace <runner-id> with the suspect runner identity)
az boards query \
  --org "https://dev.azure.com/$AZDO_ORG" \
  --project "$AZDO_PROJECT" \
  --wiql "SELECT [System.Id] FROM WorkItems WHERE [System.AssignedTo] = '<runner-id>' AND [System.State] = 'In Development'"

# For each returned work item ID, clear the assignment and return it to New state
az boards work-item update --id <item-id> \
  --assigned-to "" \
  --state "New"
```

This prevents the compromised runner from continuing to work items if it regains board access.

## Scope assessment

Once containment is complete, assess the blast radius.

### 1. Review board History attribution

Every board update carries a `System.History` entry with the runner identity and timestamp. Query the board for all updates by the compromised runner.

```bash
# Via Azure DevOps UI
# 1. Navigate to the board: https://dev.azure.com/<org>/<project>/_workitems
# 2. Open each recently-modified work item
# 3. Click the History tab
# 4. Look for changes attributed to the compromised runner identity

# Alternatively, use the REST API to query System.History programmatically
# (Requires az boards REST API or PowerShell + Invoke-RestMethod)
```

Flag any work items that were transitioned to `Deployed` or `Released` by the compromised runner — these may have bypassed verification or injected malicious changes.

### 2. Review git commit and PR history

Check the git log for commits authored or co-authored by the compromised runner.

```bash
# List commits attributed to the runner identity or email
git log --all --author="<runner-email>" --oneline

# Check for force-pushes or unsigned commits (if signing is required)
git log --all --show-signature | grep -B 5 "No signature"

# List PRs merged by the orchestrator (via gh CLI)
gh pr list --state merged --author "<runner-id>" --limit 100
```

For each flagged commit or PR:

- Review the diff for malicious changes (backdoors, credential leaks, exfiltration logic).
- Check if the commit bypassed pre-commit hooks or verification tests.
- Verify the linked work item exists and was legitimately in the backlog.

### 3. Review telemetry traces (if enabled)

If observability is enabled (see [observability.md](observability.md)), query your OTLP backend for all traces from the compromised runner.

```bash
# Example Honeycomb query
# runner_id = "<compromised-runner>" AND timestamp > "2026-06-20T00:00:00Z"

# Look for:
# - Bash tool calls to network utilities (curl, wget, nc)
# - Read/Write/Edit of credential files (should be denied by managed settings)
# - Unusual MCP invocations or external API calls
# - High-frequency board updates or mass-claim operations
```

Telemetry shows what the agent actually did, not just what it committed. This is critical for detecting exfiltration or reconnaissance that didn't result in board or git changes.

## Recovery

After assessment, roll back unauthorized changes and restore the backlog to a clean state.

### 1. Revert git commits

For each malicious or suspect commit, revert it.

```bash
# Revert a single commit (creates a new revert commit)
git revert <commit-sha>
git push origin main

# Revert a range of commits (all commits from <start> to <end>, inclusive)
git revert <start-sha>^..<end-sha>
git push origin main

# If the commit was on a feature branch and the PR is still open, close the PR
gh pr close <pr-number> --comment "Closed due to security incident; reverting changes."

# If the PR was already merged, revert the merge commit
git revert -m 1 <merge-commit-sha>
git push origin main
```

Do not use `git reset --hard` or force-push unless the compromise affected a large number of commits and a clean rollback is infeasible. Reverts preserve history and are easier to audit.

### 2. Roll back board state

For work items that were incorrectly transitioned by the compromised runner, restore them to their pre-incident state.

```bash
# Example: a work item was moved from New to Deployed without a valid PR
az boards work-item update --id <item-id> \
  --state "New" \
  --assigned-to "" \
  --fields "System.History=Rolled back due to security incident (runner <runner-id> compromised)"
```

If Requirement Deliveries were stamped with invalid verification evidence, clear the evidence fields.

```bash
# Clear verification evidence on an RD
az boards work-item update --id <rd-id> \
  --fields "Custom.VerificationEvidence=" \
          "Custom.VerificationTimestamp=" \
          "Custom.VerificationStatus="
```

### 3. Restore from backup (if necessary)

If the board or repository state is too corrupted to revert piecemeal, restore from a known-good backup.

#### Restore git repository

```bash
# Clone a fresh copy from the remote (GitHub or Azure Repos)
git clone <repo-url> dotfiles-claude-clean
cd dotfiles-claude-clean

# Check out the last known-good commit (before the compromise)
git checkout <last-good-commit-sha>

# Force-push to the remote (only if team agrees this is the cleanest path)
git push --force origin main
```

Force-pushing to main should be a last resort. Coordinate with the team and ensure all local clones are updated afterward.

#### Restore board state

Azure DevOps does not natively support point-in-time backup/restore for work items. If you need to restore board state:

1. **Export the current board state** as JSON via the REST API (for forensics).
2. **Manually recreate** the affected work items from a prior export or from team memory.
3. **Re-link** parent/child relationships and re-tag items as needed.

If your organization backs up Azure DevOps via a third-party tool (e.g., Undo, Azure DevOps Migration Tools), follow that tool's restore procedure.

### 4. Re-run verification tests

After rolling back code and board changes, re-run the requirement tests to confirm the system is in a valid state.

```bash
# Run all requirement tests
/opt/homebrew/bin/bash /tmp/bats/bin/bats tests/requirements/

# Run the release verification script
bash scripts/record-verification.sh
```

If tests fail, investigate and fix the failures before resuming agent operations.

## Postmortem

After recovery, conduct a blameless postmortem to understand root cause and prevent recurrence.

### Postmortem template

**Incident summary**: One-sentence description of what happened.

**Timeline**:
- **[Timestamp]** — Detection: what signal or alert flagged the incident?
- **[Timestamp]** — Containment: when was the PAT revoked, runner stopped, etc.?
- **[Timestamp]** — Assessment: when did the team identify the blast radius?
- **[Timestamp]** — Recovery: when were changes reverted and verification re-run?

**Root cause**: What allowed the compromise to occur?
- Prompt injection in a user-provided work item description?
- Misconfigured managed settings (bypass mode enabled, deny-list incomplete)?
- Stolen or leaked PAT from a developer's machine or CI environment?
- Rogue runner identity (unauthorized person or CI job)?

**Blast radius**: What was affected?
- Number of work items modified.
- Number of commits or PRs created.
- Data exfiltrated (if any).
- Downtime or service impact (if any).

**Action items** (assign owner and due date):
- [ ] Enable managed settings enforcement (see [governance.md](governance.md)) to prevent bypass-mode use.
- [ ] Add observability (see [observability.md](observability.md)) to detect anomalous tool invocations in real time.
- [ ] Rotate all PATs and review PAT scope (reduce to minimum required).
- [ ] Audit runner roster and remove stale or unauthorized runner identities.
- [ ] Add pre-commit hooks or signing requirements to prevent unsigned commits.
- [ ] Implement allowlist-based sandboxing (see [sandboxing.md](sandboxing.md)) to block unauthorized network or filesystem access.
- [ ] Train team on recognizing prompt-injection patterns in work item descriptions.

**Follow-up date**: When will the team review action-item completion?

## Prevention checklist

To reduce the likelihood of recurrence:

- [ ] **Deploy managed settings** — enforce credential-file denies, disable bypass mode, restrict MCP servers. See [governance.md](governance.md).
- [ ] **Enable observability** — export OTLP traces to detect anomalous tool invocations. See [observability.md](observability.md).
- [ ] **Enable sandboxing** — allowlist filesystem and network access to contain blast radius. See [sandboxing.md](sandboxing.md).
- [ ] **Rotate PATs regularly** — monthly or quarterly, and immediately after any suspected leak.
- [ ] **Limit PAT scope** — grant only `Work Items (Read, Write)` and `Code (Read, Write)` if PRs are required; do not grant admin or full org access.
- [ ] **Audit runner roster** — maintain a list of authorized runner identities; reclaim and investigate any unknown runners.
- [ ] **Review work item descriptions** — sanitize or escape user-provided HTML/markdown in descriptions to prevent prompt injection.
- [ ] **Require signed commits** — configure git hooks or branch protection to reject unsigned commits.
- [ ] **Require pre-commit hooks** — block commits that bypass linting, tests, or security scans.
- [ ] **Monitor stale claims** — run `query_stale_claims` regularly and reclaim items left in `In Development` for >60 minutes with no activity.

## Related

- [Governance: Centrally-Enforced Managed Settings](governance.md) — non-overridable deny-list and bypass-mode disable.
- [Observability and Audit Logging](observability.md) — OpenTelemetry export, RUNNER_ID attribution, SIEM correlation.
- [Sandboxing: Blast-Radius Containment](sandboxing.md) — filesystem and network allowlists.
- [Multi-Person Parallel Workflow](parallel-multi.md) — atomic claim protocol, stale-claim reclamation, runner-id convention.
