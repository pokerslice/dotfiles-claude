# Golden-Path Producer Contract

**Status:** Draft v0.1 · **Owner:** Developer Experience / Platform
**Intended home:** the IDP / platform docs (drafted here because the agent config implements it).

## Purpose

This is the single interface between **anyone who produces code** and the
golden-path delivery system. A *producer* is **a human developer or an AI
agent — no distinction**. The pipeline and the planning system enforce this
contract identically for both; neither producer gets a privileged path to prod.

Two consequences, stated once:

- **Controls live at the boundary, not in the producer.** Compliance
  (NIS2 / DORA / GDPR), vulnerability gating, and `REQ → release` traceability
  are owned by the **pipeline** (enforcement) and the **planning system**
  (record). This document only states what a producer must *hand them*.
- **If it isn't enforced, it isn't a control.** Every clause below names where
  it is enforced. Honor-system clauses are explicitly marked `[hygiene]`.

The keywords **MUST / MUST NOT / SHOULD** carry their RFC-2119 meaning.

---

## The contract

### 1. Identity & authentication
- Every change MUST be attributable to an **authenticated enterprise identity**
  (SSO). Agents act under an issued runner identity, never a shared one.
- Producers MUST authenticate with **short-lived tokens** (AAD via `az login` /
  workload identity). Static PATs or long-lived API keys MUST NOT be used or
  stored in any file. — *Enforced by: identity provider + auth telemetry → SIEM.*

### 2. Linkage to the record (planning)
- Every change MUST trace to a **Requirement / Story in the planning system**
  (Azure DevOps). The branch and PR MUST reference the work-item id.
- The planning system is the **single source of truth** for requirements.
  A producer MUST NOT invent a parallel backlog. — *Enforced by: branch policy +
  PR-to-work-item link check.*

### 3. Traceability annotation (`REQ → release`)
- Any test that proves a requirement MUST carry `@verifies REQ-<id>` and be named
  `REQ-<id>: <assertion>`. This annotation is the **durable link** the pipeline
  harvests to stamp the release.
- The annotation is **producer-agnostic**: human-written and agent-written tests
  follow the identical form, so human code is exactly as traceable as agent code.
  — *Enforced by: pipeline harvests `@verifies`; build flags a Story whose tests
  carry no link.*

### 4. Tests & quality bar
- Non-trivial changes MUST ship with tests. The **full suite MUST be green** —
  there is no "pre-existing / unrelated" failure; fix it or stop and escalate.
- Skipped / `xfail` / suppressed tests MUST reference a linked waiver work item.
  — *Enforced by: pipeline test stage (hard gate).*

### 5. Branch, commit & review discipline
- **Conventional Commits**; branch named `type/short-description`.
- Producers MUST NOT push to `main`/`master`. All change lands via **PR**.
- Each PR MUST pass **review** before merge; merge happens only through pipeline
  policy. — *Enforced by: branch protection + required reviewers.*

### 6. Security & compliance gates
- The pipeline's gates — **secret scan, SAST, SCA/dependency, container image
  scan, SBOM, license** — MUST pass. A producer MUST NOT suppress a finding
  without a linked, approved **waiver**.
- Secrets, tokens, or credentials MUST NOT appear in source, tests, fixtures, or
  logs. — *Enforced by: pipeline security gates + pre-commit/push-protection.*

### 7. Data protection (GDPR)
- Real or production **PII MUST NOT** enter code, tests, fixtures, or logs; use
  synthetic data.
- Changes that touch personal-data handling MUST be flagged for DPIA review on
  the work item. — *Enforced by: secret/PII scan + reviewer checklist.*

### 8. Container & deployment standardization
- Artifacts MUST be built by the **golden-path pipeline** from **approved base
  images** — not from local or ad-hoc builds.
- Deployment to **ARO / ACA** happens **only through the pipeline**. Producers
  MUST NOT deploy to a shared environment by hand. — *Enforced by: pipeline is
  the sole deploy identity; environments reject other principals.*

### 9. Provenance & evidence (DORA / NIS2)
- Every release MUST carry its **evidence pack**: producing identity, linked
  REQ(s), gate results, signed artifact + SBOM. The audit trail MUST be
  immutable and queryable. — *Enforced by: pipeline emits evidence → SIEM /
  artifact store.*

### 10. Scope discipline `[hygiene]`
- A producer SHOULD change only what the linked work item covers and surface any
  necessary scope expansion on the work item rather than absorbing it silently.

---

## Definition of Done — pipeline acceptance

A unit of work is accepted when **all** hold:

- [ ] Linked to a Requirement / Story in the planning system
- [ ] Requirement-proving tests carry `@verifies REQ-<id>`
- [ ] Full test suite green; no unwaived skips
- [ ] All security & compliance gates pass (no unwaived suppressions)
- [ ] No secrets / real PII introduced
- [ ] Conventional commits; landed via reviewed PR; no direct push to `main`
- [ ] Built and deployed only through the golden-path pipeline
- [ ] Evidence pack emitted for the release

## How agents conform

Agents implement this contract — **nothing more is granted to them**. The agent
config (`agents/**`, `CLAUDE.md`) is just one *implementation* of the producer
side: it emits `@verifies`-annotated tests, conventional commits, and PRs, and is
denied merge/force-push so it is forced through the same branch policy and gates
as a human. The agent **never** writes verification evidence or release
provenance directly — it hands annotated tests to the pipeline, which owns the
write-back.

---

## Enforcement map (compliance cross-reference)

| Clause | Enforced at | Primary regime |
|---|---|---|
| 1 Identity & auth | IdP + SIEM telemetry | NIS2, DORA |
| 2 Work-item linkage | Branch policy / PR check | DORA (traceability) |
| 3 `@verifies` traceability | Pipeline harvest | DORA, NIS2 |
| 4 Tests green | Pipeline test gate | DORA |
| 5 Branch / review | Branch protection | NIS2, DORA |
| 6 Security gates | Pipeline + pre-commit | NIS2, DORA |
| 7 Data protection | Scan + reviewer checklist | GDPR |
| 8 Container / deploy | Pipeline-only deploy identity | NIS2 |
| 9 Provenance / evidence | Pipeline → SIEM / artifact store | DORA, NIS2 |

> Bind the generic gate names in §6 (SAST, SCA, container scan, SBOM, license) to
> your actual tool stack when this moves into the IDP docs.
