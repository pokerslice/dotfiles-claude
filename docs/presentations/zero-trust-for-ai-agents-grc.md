# Zero Trust for AI Agents — Our Implementation
### A briefing for Security & GRC

> How we interpreted Anthropic's *"Zero Trust for AI Agents"* framework and applied it to
> **dotfiles-claude** — our autonomous, board-driven Claude Code agent system — with a
> verifiable, centrally-enforced control set.

---

## 1 · Executive summary

- We run **autonomous AI agents** that read a planning board (Azure DevOps), write code, open PRs, and cut releases — with limited human presence. That is exactly the threat surface the eBook addresses.
- We adopted the eBook's three principles (**never trust / always verify · assume breach · least privilege/least agency**) and worked through **all of its control families**.
- Status: **Foundation tier delivered across every control family**, plus a **central enforcement** layer so individual developers cannot weaken the rules.
- Every control is a **tracked Requirement with an automated test and a release-stamped verification record** — so compliance is *continuously evidenced*, not asserted.
- We are deliberately **honest about what is enforced vs. guidance-grade**, and what is deferred to Enterprise/Advanced tiers.

**One-line takeaway for GRC:** the agent platform is architected "for breach" — least-agency, deny-by-default, short-lived credentials, sandboxed, attributable, and the security policy is **non-overridable** and **machine-verified on every release**.

---

## 2 · The framework we implemented (eBook recap)

- **Three principles:** never trust & always verify · assume breach · least privilege.
- **Two agentic concepts:** **blast radius** (potential damage if an agent is compromised) and **least agency** (constrain what each agent tool can do, how often, where).
- **Three capability tiers:** **Foundation** (raised floor — friction-only controls no longer count) → **Enterprise** → **Advanced**.
- **The design test:** *does a control make the attack impossible, or just tedious?* Prefer removing a capability over throttling it.
- **External anchors the eBook cites:** NIST SP 800-207, NSA Zero-Trust Implementation Guides, OWASP Top 10 for Agentic Applications, MITRE ATT&CK.

We targeted **Foundation as the baseline now**, with the enforcement and evidence model that lets us climb to Enterprise per control over time.

---

## 3 · What the system is (so the controls make sense)

```
   PLAN ──▶ refinement agent ──▶  AzDO BOARD  ──▶ orchestrator ──▶ specialist agents ──▶ PR ──▶ release
            (authors work items)  (source of      (claims &         (build/test/docs)         (CI gate +
                                   truth)          dispatches)                                  verification write-back)
```

- Agents are **Claude Code** sessions/sub-agents. The **board is the source of truth**; work flows plan → refinement → orchestrator → release.
- Board access goes through a **platform-neutral adapter** (Azure DevOps today; JIRA/GitHub pluggable).
- The blast radius of any agent therefore spans: the repo, the board, and the cloud credentials — which is precisely what the controls below contain.

---

## 4 · Control mapping — eBook → our implementation

Each control family is a tracked **Requirement (REQ)**; "Enforced" = a hard, non-overridable barrier, "Guidance" = encoded discipline.

| # | eBook control family | What we implemented | Tier | Enforced? |
|---|---|---|---|---|
| R1 | **Agent identity & authentication** | Per-session **runner identity** (`RUNNER_ID`, stamped on every board mutation via `System.History`); **short-lived AAD tokens** for board access (≈1h, auto-rotated), static PAT only as fallback | Foundation | Partial (creds short-lived locally) |
| R2 | **Access control / least agency** | **Deny-by-default posture**: bypass mode removed; deny-list for `sudo` + credential files; broad allow kept for autonomy | Foundation | **Yes** (via R10) |
| R3 | **Input validation / prompt-injection** | **Untrusted-content isolation contract**: board prose, web, diffs, transcripts, tool results treated as *data*; **spotlighting delimiters** in handoffs; flag-don't-execute | Foundation | Guidance (classifiers are platform-level) |
| R4 | **Resource boundaries / sandbox** | **OS sandbox enabled**: filesystem confined to project; **network allowlist** (only `dev.azure.com`, `github.com`, download hosts) | Foundation→Enterprise | **Yes** (via R10) |
| R5 | **Observability & auditing** | **OpenTelemetry** enablement; action **attribution & traceability** via `RUNNER_ID` + `System.History`; the board is an audit trail | Foundation | Guidance (SIEM/anomaly = external) |
| R6 | **Human-in-the-loop / approval** | **Approval gates** (`permissions.ask`) on high-risk/outward ops — merge-to-main, board deletes, force-push — routine autonomy preserved | Foundation→Enterprise | **Yes** (via R10) |
| R7 | **Supply-chain integrity** | **Pinned** `bats-core` (was unpinned HEAD); **OpenSSF Scorecard** workflow; **MCP locked** to the approved server; AI-BOM documented | Foundation | Partial |
| R8 | **Integrity & recovery** | Config integrity (version control + PR/CI gate + managed policy); **memory treated as untrusted**; rollback via git/checkpoints | Foundation | Partial (signing deferred) |
| R9 | **Governance & incident response** | Acceptable/prohibited-actions catalog, **shadow-AI policy**, and an actionable **incident-response runbook** | Foundation | Documented |
| **R10** | **Central enforcement (governance keystone)** | **Managed settings**: an admin policy that **overrides every user/project setting and CLI flag and cannot be removed** — enforces the deny-list, no-bypass, MCP/marketplace locks. Deployed via **MDM** | Enterprise | **Yes — non-overridable** |

---

## 5 · The GRC keystone — enforceable, non-overridable policy

The single most important control for governance: **R10 / managed settings.**

- Deployed to an OS-protected path (macOS plist · Linux `/etc/claude-code` · Windows registry) via **MDM/Group Policy/Jamf/Intune/Ansible**.
- **Precedence:** managed settings win over user, project, local, and CLI configuration. Deny rules are **cumulative** — a developer can add *more* restriction but **cannot remove** a managed one.
- Enforces, non-overridably: credential-file denies, `sudo` deny, **permission-bypass disabled**, approval gates, **MCP servers locked** to the approved list, plugin marketplaces restricted.
- Deliberately **not** enabled (with documented rationale): `allowManagedPermissionRulesOnly` (would break unattended autonomy) and `strictPluginOnlyCustomization` (would disable our own user-scoped agents).

**For GRC:** this is the mechanism that turns "we have a policy" into "developers provably cannot bypass it."

---

## 6 · Evidence & traceability — how we *prove* it

This is the part GRC should care most about: **compliance is automated and evidenced, not attested by hand.**

- Every control is a **Requirement** on the board with **BDD acceptance behavior**.
- Each Requirement is proven by an **automated test** (`# @verifies REQ-<id>`).
- On every release, the pipeline **harvests passing tests → stamps a Requirement Delivery (RD)** with: result (Pass/Fail), the release version, method (Automated Test), date, and pipeline evidence.
- Result: a **live control-attestation matrix** — for any control you can point to its Requirement → its test → the RD stamped `Pass` at a specific released version.

Supporting evidence streams:
- **Attribution:** every board mutation records the acting `RUNNER_ID` in `System.History`.
- **Traceability:** request → agent actions; OpenTelemetry for tool-call telemetry.
- **Audit trail:** git history, PRs, the board, and a daily read-only **board-hygiene audit**.

---

## 7 · The "impossible vs. tedious" test, applied honestly

| Control | Barrier type |
|---|---|
| Managed deny-list / no-bypass (non-overridable) | **Impossible** — hard barrier, can't be removed |
| MCP locked to approved server | **Impossible** |
| Sandbox network allowlist | **Impossible** for non-allowed egress |
| Short-lived tokens (expire ≈1h) | Shrinks the window (hard-ish) |
| Approval gates on merge/delete/force-push | Hard stop pending human |
| Prompt-injection isolation contract | **Guidance** — relies on model discipline + platform classifiers |
| Observability / attribution | Detection, not prevention |

We do not claim hard barriers where we have guidance. The strongest *technical* anti-injection defenses (constitutional classifiers, model-level spotlighting) live in the **Claude platform** we run on — we benefit from them but did not build them.

---

## 8 · Compliance alignment

- **NIST SP 800-207 (Zero Trust):** never-trust/verify, assume-breach, least-privilege are realized as per-action auth (short-lived tokens), segmentation (sandbox + least agency), and centralized policy enforcement.
- **OWASP Top 10 for Agentic Applications:** we address prompt injection (R3), excessive agency (R2/R6), identity/privilege abuse (R1/R6), supply chain (R7), memory/context poisoning (R3/R8).
- **NSA ZIG / CISA Zero Trust Maturity Model:** Foundation maturity reached across pillars; central enforcement (R10) supports the "governance" pillar.
- **Regulated-industry fit:** least-necessary permissions, action verification, and damage containment — the eBook's stated targets for healthcare/finance/government — are in place at Foundation.

---

## 9 · Honest gaps & roadmap to Enterprise/Advanced

| Area | Today (Foundation) | Next (Enterprise / Advanced) |
|---|---|---|
| Identity | per-session logical id; short-lived AAD locally | per-subagent identity (platform-limited); **CI via OIDC federation** (no PAT); cert/HSM-backed |
| Permissions | deny-list + no-bypass | curated **allowlist** (`allowManagedPermissionRulesOnly`) |
| Prompt injection | isolation contract (guidance) | platform constitutional classifiers (in use); custom guards |
| Supply chain | pinned deps + Scorecard + MCP lock | **self-hosted, signed MCP**; full AI-BOM; reachability analysis |
| Integrity | version control + managed policy | **signed configs / immutable images**; memory tamper-detection |
| Observability | OTel + attribution | **SIEM correlation + anomaly detection**; agentic SOAR |
| Enforcement | managed policy (template) | **deployed org-wide via MDM** (an admin action) |

---

## 10 · Asks for Security & GRC

1. **Approve the managed-settings policy** (`managed-settings.example.json`) as the org standard.
2. **Deploy it via MDM** to all developer machines (the one admin action that activates non-overridable enforcement). See `docs/usage/governance.md`.
3. **Adopt the incident-response runbook** (`docs/usage/incident-response.md`) and assign owners.
4. **Decide the Enterprise priorities** from §9 (we recommend: CI OIDC, signed configs, SIEM correlation).
5. **Treat the RD attestation matrix as the control evidence** for audits.

---

### Appendix · Where to verify each claim in the repo

- Controls & tests: `tests/requirements/req-377…385,408.bats` (every control has a test)
- Policy: `settings.example.json`, `managed-settings.example.json`
- Docs: `docs/usage/{governance,incident-response,sandboxing,observability,integrity,supply-chain}.md`
- Agent contracts: `docs/agent-conventions.md`, `agents/orchestration/*.md`
- Evidence model: `scripts/record-verification.sh` + the board's Requirement Deliveries
- Schema/board model: `docs/work-item-schema.md`

*This briefing reflects the implemented state as of release v0.23.0. The framework is Anthropic's "Zero Trust for AI Agents"; this is our interpretation and applied control set, offered as our own security posture, not as compliance assurance.*
