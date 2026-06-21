# Supply-Chain Security and Integrity

This document describes the supply-chain security measures implemented in dotfiles-claude, including dependency pinning, automated health scanning, AI-BOM lineage, and MCP verification. Some measures are fully implemented; others are documented as the target state and evolve iteratively.

## Principles

1. **Pin by tag or SHA, never HEAD** — all external dependencies (actions, tooling clones) are locked to specific versions to prevent unexpected changes.
2. **Continuous health scanning** — automated Scorecard runs score the repository's supply-chain posture and flag regressions.
3. **Provenance verification** — before trusting third-party MCP servers or tools, verify provenance and consider self-hosting critical components.
4. **AI-BOM transparency** — track which AI models contributed to which artifacts (code, docs, configs) for lineage and audit.

## Dependency Pinning (Implemented)

All GitHub Actions workflows pin external dependencies:

- **GitHub Actions** — pinned to specific versions (e.g., `actions/checkout@v4`, `ossf/scorecard-action@v2.4.0`).
- **bats-core** — cloned at a fixed tag (`v1.11.0`) in ci.yml and release.yml to prevent supply-chain drift from an unpinned HEAD clone.
- **gitleaks** — downloaded via explicit version tag (`v8.18.4`) in ci.yml.

When updating a pinned dependency:
1. Review the changelog for the new version.
2. Update the version reference in the workflow.
3. Test in a feature branch before merging.
4. Document the change in the commit message.

## OpenSSF Scorecard (Implemented)

The `.github/workflows/scorecard.yml` workflow runs weekly (and on every push to main) to assess the repository's supply-chain health. It:

- Scores the repo on 18 supply-chain security checks (dependency pinning, branch protection, code review, signed releases, etc.).
- Publishes SARIF results to the GitHub Security tab for trend tracking.
- Fails the build if critical regressions are detected (future enhancement; currently informational).

To view results:
- Navigate to the **Security** tab → **Code scanning alerts**.
- Filter by tool: **OpenSSF Scorecard**.

To improve the score:
- Review findings in the SARIF output.
- Address low-scoring checks (e.g., enable branch protection, require signed commits, pin remaining dependencies).

## AI-BOM and Lineage (Aspirational)

An **AI Bill of Materials** (AI-BOM) tracks which AI models (and versions) contributed to which project artifacts. This enables:

- **Lineage transparency** — know which code was human-written, which was AI-assisted, and which model version was used.
- **Audit and compliance** — satisfy emerging regulations that require AI contribution disclosure.
- **Vulnerability response** — if a model version is found to have produced insecure patterns, identify affected artifacts.

### Current state
- AI contributions are annotated via `Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>` in git commits.
- No formal AI-BOM manifest exists yet.

### Target state
- A machine-readable AI-BOM manifest (e.g., `.ai-bom.json`) at the repo root.
- Per-file attribution in comments or extended git attributes.
- Automated lineage tracking via Claude Code OpenTelemetry spans (links agent session ID → work item → commit → artifact).

### Implementation path
1. Define AI-BOM schema (reference: emerging SBOM standards like CycloneDX ML-BOM).
2. Capture model name, version, and session ID in Claude Code telemetry.
3. Generate AI-BOM manifest during release (append to existing SBOM or publish standalone).
4. Integrate AI-BOM verification into the security gate (detect drift, flag high-risk contributions).

## MCP Server Verification (Partially Implemented)

Third-party MCP servers (e.g., `azure-devops` MCP) are external dependencies that operate with privileged access to the board and secrets. Verifying their provenance and integrity is critical.

### Current state
- The `azure-devops` MCP server is installed from the `modelcontextprotocol` npm namespace (third-party).
- No formal provenance verification (signature check, SBOM audit) is performed before installation.
- MCP servers run with access to secrets (PAT) via environment variables.

### Target state (hardening path)
1. **Self-host critical MCP servers** — fork and audit the azure-devops MCP, run it from a local/team-controlled build.
2. **Verify signatures** — before installing an MCP server, verify the npm package signature and/or GitHub Releases signature.
3. **SBOM audit** — extract and review the MCP's dependency tree (nested supply-chain risk).
4. **Least-privilege scoping** — configure the PAT with minimal scopes (read/write work items only, not repo access or admin).
5. **Managed MCP allowlist** — use governance settings to restrict which MCP servers can be loaded (enforce via `allowedMcpServers` in managed settings).

### Implementation checklist
- [ ] Fork `@modelcontextprotocol/server-azure-devops` to a team-controlled GitHub org/repo.
- [ ] Audit its dependencies and freeze them (lockfile + Dependabot).
- [ ] Build and publish the MCP server from the fork (GitHub Releases with signed artifacts).
- [ ] Update the installation instructions to reference the fork.
- [ ] Add MCP server SBOM to the repo's overall SBOM (track MCP dependencies as supply-chain components).
- [ ] Document MCP server rotation policy (update cadence, security patch SLA).

## Related Controls

- **Secrets management** — secrets.env is deny-listed in permissions (REQ-378), enforced via Claude Code managed settings.
- **Sandboxing** — filesystem and network allowlists (see [sandboxing.md](sandboxing.md)) contain the blast radius if a dependency is compromised.
- **Observability** — OpenTelemetry spans track tool calls and link them to work items (see [observability.md](observability.md)).

## Verification

This supply-chain integrity policy is verified by `tests/requirements/req-383.bats`:
- All workflows that clone bats-core use a pinned tag (no unpinned HEAD clones).
- The scorecard.yml workflow exists and is scheduled.
- This documentation exists and covers pinning, Scorecard, AI-BOM, and MCP verification.
