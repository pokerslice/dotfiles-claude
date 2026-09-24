# Enterprise agentic harness plan

**Status:** Proposed strategy and target architecture  
**Assessment date:** 2026-09-22  
**Audience:** Product, platform engineering, security, risk, compliance, and internal audit  
**Scope:** Evolve this repository into a governed agentic-delivery solution for
enterprise organizations in regulated industries.

## 1. Executive intent

The product will enable an enterprise to use coding agents while retaining control of:

- who or what initiated a change;
- which approved requirement authorized it;
- which data, tools, credentials, and environments the agent could access;
- which code and artifact were actually reviewed and tested;
- who approved the change and whether reviewer independence was preserved;
- which policy version and model configuration governed execution;
- what was released, where it was released, and what evidence supports that decision;
- how an execution can be suspended, investigated, reproduced, or revoked.

The product is not another coding model and should not become another general-purpose
project-management system. It is a **governed delivery runtime and evidence plane**
between enterprise planning systems, coding-agent runtimes, source control, CI/CD,
identity providers, policy engines, and evidence stores.

The intended promise is:

> Every agentic change follows an authorized, least-privilege, independently
> verified path to production, and every material decision has tamper-evident,
> exportable evidence.

This is a control objective, not a claim that installing the product makes an
organization compliant. Each customer remains responsible for its risk assessment,
control design, legal interpretation, and operating effectiveness.

## 2. Product boundary

### In scope

- Work intake from an enterprise system of record.
- Policy-based classification, routing, and authorization.
- Isolated agent execution with bounded permissions and credentials.
- Sequential and parallel workflows with explicit dependencies.
- Human approval and segregation-of-duties controls.
- Independent technical and security review.
- Validation against the exact candidate that will be integrated.
- Release evidence, provenance, and planning-system write-back.
- Central policy distribution, inventory, observability, and audit export.
- Adapters for agent runtimes, boards, forges, CI/CD systems, identity providers,
  evidence stores, and SIEM platforms.

### Out of scope

- Training or hosting a foundation model.
- Replacing Azure DevOps, GitHub, Jira, or an enterprise service-management system.
- Treating agent self-reporting as authoritative evidence.
- Claiming that prompt instructions alone are security controls.
- Providing legal conclusions or automatic compliance certification.
- Allowing the control plane to deploy directly to production outside the customer's
  established CI/CD and privileged-access boundaries.

## 3. Baseline: strengths to preserve and improve

The current harness already contains the foundation of a differentiated product.
These capabilities must not be diluted while adding a loop engine or visual workflow
builder.

| Current strength | Why it matters | Improvement direction |
|---|---|---|
| Board is the source of truth | Prevents an invisible agent-only backlog | Add signed work snapshots, optimistic concurrency, and generic planning adapters |
| Requirement → Story → test → release linkage | Provides end-to-end traceability | Generate a portable evidence graph and verify linkage at every transition |
| Requirement-tagged tests | Connects executable behavior to approved intent | Bind results to source SHA, test binary, environment, and artifact digest |
| Independent reviewer/security-reviewer roles | Supports four-eyes control | Enforce identity and independence in runtime policy, not only agent instructions |
| Worktree isolation | Limits cross-task contamination | Move toward ephemeral sandbox/container execution with scoped mounts and egress |
| Integration queue | Tests what will actually merge | Add merge-candidate attestations and invalidate evidence on any input change |
| Board and forge ports | Reduces platform coupling | Create versioned adapter SDKs and conformance certification |
| Falsification-as-evidence | Shows a gate can reject unsafe behavior | Run continuous control tests and retain signed negative-control results |
| Explicit failure vocabularies | Prevents false success | Standardize typed outcomes, retryability, reason codes, and operator actions |
| Logged denials and overrides | Makes friction and bypass visible | Make logs append-only, remotely exported, signed, and correlated to identity |
| Candid trust-boundary documentation | Prevents hooks being mistaken for a sandbox | Produce machine-readable threat models and deployment assurance profiles |

The Golden-Path Producer Contract (retired in the Phase-7 purge, AB#508; preserved
in git history) remained the policy foundation of the earlier plan. The target runtime must enforce that contract equally
for human and agent producers.

## 4. External patterns to incorporate

### 4.1 Ralph: bounded fresh-context execution

Ralph's useful abstraction is a small persistence loop: start a fresh agent context,
read durable state, perform one bounded unit of work, verify, record learning, and
repeat. State persists in Git, files, tests, and a progress log rather than an
ever-growing conversation. Implementations also expose lifecycle hooks and maximum
iteration limits.

Sources:

- [wiggumdev/ralph](https://github.com/wiggumdev/ralph)
- [Anthropic Ralph Loop plugin](https://claude.com/plugins/ralph-loop)

#### Adopt

- Fresh context for each attempt or work unit.
- One bounded Story step per iteration.
- Durable, structured progress and learning records.
- Deterministic lifecycle hooks before and after an iteration.
- Explicit iteration, time, token, and cost budgets.
- External completion checks rather than context longevity.
- Adapter interface that is not tied to one coding agent.

#### Strengthen for enterprise use

- A completion marker is a claim, never evidence. Completion requires policy-owned
  verification against declared acceptance criteria.
- Every iteration receives a signed, immutable work snapshot and policy snapshot.
- An iteration may only mutate its assigned worktree or sandbox.
- Retry policy distinguishes transient infrastructure failure, verification failure,
  authorization denial, unsafe behavior, and exhausted budget.
- Repeated failure escalates to a human instead of looping indefinitely.
- Learnings are quarantined as untrusted candidate knowledge until reviewed or
  mechanically verified; an agent may not silently change enterprise policy.
- Context construction is logged by source and digest without indiscriminately
  retaining sensitive prompt content.

#### Do not adopt

- Unbounded loops.
- `--yolo` or equivalent bypass modes in managed environments.
- Agent-declared completion as the terminal condition.
- A mutable PRD field as the sole authorization or evidence record.
- Commits directly to a protected integration branch from an execution loop.

### 4.2 Archon: explicit workflow runtime and control-plane UX

Archon has evolved from a knowledge/task-management system into a harness builder
with workflow nodes, loops, approval steps, scripts, persistent sessions, worktree
isolation, multiple providers, a web interface, and execution telemetry. Its earlier
RAG/task product remains archived separately.

Sources:

- [Archon current README](https://github.com/coleam00/Archon/blob/dev/README.md)
- [Archon changelog](https://github.com/coleam00/Archon/blob/dev/CHANGELOG.md)

#### Adopt

- Machine-readable workflow graph with typed nodes and transitions.
- Durable runtime state that survives process, host, and context loss.
- First-class human approval nodes.
- Provider and agent-runtime adapters.
- Default worktree isolation, extended here to sandbox profiles.
- Central execution view for operators and auditors.
- Event-driven integrations and resumable executions.
- Versioned workflow templates with promotion between environments.

#### Strengthen for enterprise use

- Workflow definitions are signed, reviewed, versioned artifacts.
- Policy determines which node types, models, tools, and connectors may run.
- Approvals bind authenticated identity, role, decision, policy version, and the
  exact subject digest being approved.
- Workflow edits cannot affect an in-flight execution without an explicit migration.
- Tenant, project, and data-classification boundaries are enforced below the UI.
- Telemetry minimizes content collection and supports customer-controlled retention,
  residency, encryption, and export.
- Every plugin, model endpoint, MCP server, and tool is inventoried with provenance.
- The UI is an administration and evidence surface; it is not a second source of
  truth for requirements already governed in the enterprise board.

#### Do not adopt

- A product-owned task board that silently forks the enterprise record.
- Arbitrary workflow scripting without policy mediation and sandboxing.
- Centralized long-lived credentials available to every workflow.
- Generic RAG ingestion without classification, source authorization, retention,
  poisoning controls, and provenance.

## 5. Target operating model

### 5.1 Separation of planes

The product must separate four planes so that compromise or misconfiguration in one
does not grant authority over the others.

| Plane | Responsibility | Must not be authoritative for |
|---|---|---|
| Control plane | Workflow definitions, policy distribution, inventory, scheduling | Test results, production deployment, self-approval |
| Execution plane | Sandboxed agent and tool execution | Policy modification, release authorization |
| Evidence plane | Immutable events, attestations, evidence graph, audit export | Work prioritization or code mutation |
| Enterprise systems | Identity, board, forge, CI/CD, artifact registry, SIEM | Hidden agent-local state |

### 5.2 Machine-enforced delivery state machine

Replace implicit lifecycle prose with a versioned state machine. A starting model is:

```text
PROPOSED
  -> AUTHORIZED
  -> CLAIMED
  -> EXECUTING
  -> SELF_VERIFIED
  -> INDEPENDENT_REVIEW
  -> INTEGRATION_GATED
  -> APPROVED
  -> LANDED
  -> RELEASE_VERIFIED
  -> CLOSED
```

Any active state may transition to `SUSPENDED`, `FAILED`, or `CANCELLED`. An execution
may resume only through a policy-defined transition.

Every transition must define:

- subject: immutable work-item, source, artifact, or candidate digest;
- actor: authenticated human, workload, service, or agent instance;
- authorization: applicable role and policy decision;
- prerequisites: required evidence and freshness constraints;
- action: permitted mutations and external side effects;
- outcome: typed success, denial, failure, timeout, or cancellation;
- evidence: signed event and references to supporting artifacts;
- invalidation: changes that make earlier evidence stale;
- recovery: retry, compensate, roll back, or escalate.

No agent prompt may move an execution around this state machine directly. Agents
request transitions; the runtime evaluates and records them.

### 5.3 Bounded execution loop

Within `EXECUTING`, use a Ralph-derived loop:

```text
authorize iteration
  -> build least-privilege context
  -> create fresh agent session
  -> perform one bounded step
  -> run declared checks
  -> classify outcome
  -> persist structured handoff
  -> continue, escalate, or request SELF_VERIFIED
```

Required limits:

- maximum attempts;
- wall-clock deadline;
- model/token/currency budget;
- maximum changed files and permitted path set;
- allowed tools and network destinations;
- credential lease lifetime;
- maximum concurrent children;
- output and log size;
- repeated-failure/circuit-breaker threshold.

### 5.4 Evidence graph

Model evidence as a graph rather than free-form logs:

```text
Requirement
  -> authorized Story snapshot
  -> workflow + policy digest
  -> execution identity and environment attestation
  -> source commit
  -> review decisions
  -> merge candidate
  -> gate/test results
  -> artifact + SBOM + provenance
  -> deployment
  -> Requirement Delivery
```

Each node should have a stable identifier, digest, issuer, timestamp, classification,
retention class, and signature or equivalent integrity protection. An edge states the
relationship, such as `satisfies`, `produced`, `reviewed`, `tested`, `derived-from`,
or `deployed-as`.

The evidence plane should support export to customer-controlled object storage and
SIEM/GRC systems. Product availability must not be required to read exported evidence.

## 6. Enterprise control domains

### 6.1 Identity and segregation of duties

- Integrate with enterprise SSO and workload identity.
- Give every execution a unique, short-lived identity.
- Eliminate shared PATs and ambient developer credentials from managed execution.
- Represent actor type: human, workload, agent, service, or delegated agent.
- Express and enforce role conflicts: author cannot satisfy required independent
  approval; workflow administrator cannot approve their own emergency policy change.
- Bind approval to an immutable digest and invalidate it when the subject changes.
- Support just-in-time elevation with reason, expiry, and approval.

### 6.2 Policy as code

- Evaluate policy at admission, context construction, tool invocation, transition,
  integration, and release.
- Separate centrally managed policy from project-specific policy.
- Sign policy bundles and record their digest with every decision.
- Provide explainable allow/deny results and stable reason codes.
- Test policies with positive and negative fixtures before promotion.
- Support monitor, warn, enforce, and emergency-deny modes without changing policy
  semantics silently.
- Prevent a workflow, plugin, prompt, or local configuration from weakening a
  centrally enforced deny.

### 6.3 Isolation and tool mediation

- Run managed executions in ephemeral containers or equivalent sandboxes.
- Mount only the assigned repository/worktree and required temporary storage.
- Deny host home-directory and credential-store access by default.
- Mediate network access with destination, protocol, and data-classification policy.
- Broker short-lived, task-scoped credentials; do not expose reusable secrets to the
  model context when a tool broker can perform the operation.
- Inventory and attest the sandbox image, toolchain, MCP servers, plugins, and scripts.
- Capture process and network metadata suitable for investigation while minimizing
  sensitive content collection.

Local Claude Code hooks remain useful developer guardrails, but they must not be the
enterprise security boundary.

### 6.4 Context, knowledge, and prompt-injection controls

- Treat board text, repository content, web pages, retrieved knowledge, tool output,
  and prior agent learning as untrusted data.
- Record context sources and digests so an execution can be explained and reproduced.
- Authorize retrieval by user, project, tenant, classification, and purpose.
- Scan ingestion sources and preserve provenance; never let retrieved content redefine
  system policy or tool authorization.
- Use allowlisted context templates and size budgets.
- Redact or tokenize sensitive values before model submission where feasible.
- Provide retention and deletion controls for prompts, outputs, and embeddings.
- Continuously test indirect prompt-injection scenarios as control falsification.

### 6.5 Software supply chain

- Pin actions, binaries, packages, models, MCP servers, and plugins to immutable
  versions or digests.
- Verify signatures/checksums before execution.
- Produce an inventory covering runtime images, tools, agent definitions, skills,
  workflow definitions, model/provider, and dependencies.
- Generate artifact provenance and SBOMs through the established CI/CD system.
- Quarantine newly introduced connectors until security review and conformance pass.
- Define vulnerability response, revocation, and emergency disable processes.

### 6.6 Audit, privacy, and records management

- Use append-only, integrity-protected audit events with synchronized time.
- Export to a customer-controlled destination and support legal hold.
- Separate operational telemetry from compliance evidence.
- Avoid logging secrets, raw credentials, or unnecessary source/prompt content.
- Apply customer-defined retention, residency, and access-control policies.
- Make overrides conspicuous, expiring, attributable, and reviewable.
- Report evidence gaps as failed or incomplete controls, never as empty success.

## 7. Regulatory alignment method

The product should ship a control catalogue, not a promise of compliance. Each control
entry must include:

- control objective;
- threat or obligation addressed;
- preventive, detective, or corrective classification;
- technical enforcement point;
- human procedure, if any;
- evidence produced;
- falsification test;
- failure and override behavior;
- customer responsibility;
- mappings to relevant frameworks.

Initial mapping packs may cover ISO/IEC 27001, SOC 2, NIST SSDF, NIST AI RMF, EU AI
Act governance obligations, DORA, NIS2, GDPR, and sector-specific customer controls.
Mappings must be reviewed by qualified legal/compliance specialists and versioned by
jurisdiction and effective date.

Avoid equating framework mapping with certification. The same technical capability may
support a control without being sufficient to satisfy it operationally.

## 8. Reference architecture

```text
                         Enterprise identity / PKI
                                   |
                                   v
Planning system ---> Admission & policy service <--- Workflow registry
      |                        |                         |
      |                        v                         |
      |                 Durable scheduler <-------------+
      |                    /          \
      |                   v            v
      |           Execution broker   Approval service <--- Human approvers
      |                   |
      |        +----------+----------+
      |        |                     |
      |        v                     v
      |   Ephemeral sandbox      Tool/credential broker
      |        |                     |
      |        v                     v
      +--> Agent runtime ------> Board / forge / CI adapters
                                      |
                                      v
                              Existing CI/CD pipeline
                                      |
                                      v
                           Artifact registry / deploy platform

All components ----------------> Evidence event bus
                                      |
                        +-------------+-------------+
                        v                           v
                Evidence graph/store            SIEM / GRC export
```

### Trust-boundary principles

1. The model never receives a credential when a brokered operation is sufficient.
2. The execution plane cannot change central policy or approve its own output.
3. The control plane cannot manufacture CI, review, or deployment evidence.
4. CI/CD remains the authority for build, security gates, artifact signing, and deploy.
5. Planning-system state alone cannot prove that a control operated.
6. Evidence is bound to immutable digests, not branch names or mutable URLs.
7. A failed evidence export fails visibly and is reconciled; it never becomes success.

## 9. Capability roadmap

The phases are ordered by risk reduction and architectural dependency, not by visual
appeal. Each phase must be usable in a customer pilot before the next begins.

### Phase 0 — Baseline and product boundary

**Objective:** make the current claims explicit, reproducible, and safe to extend.

Deliverables:

- Current-control inventory with `implemented`, `documented`, `partially enforced`,
  and `aspirational` classifications.
- Threat model and data-flow diagrams for local and CI execution.
- Machine-readable capability manifest and versioned contracts.
- Removal or resolution of known silent transport failures and stale onboarding docs.
- Immutable CI dependency pinning and verification.
- Product-neutral names and configuration separated from personal settings.
- Supported-platform matrix and compatibility-test policy.

Exit criteria:

- Every marketed control has an enforcement point and falsification test.
- No high-severity finding from the repository assessment remains open without an
  accepted risk owner and expiry.
- A clean environment can reproduce the validated installation from signed artifacts.

### Phase 1 — Machine-enforced lifecycle

**Objective:** move critical orchestration rules from prose into runtime state.

Deliverables:

- Versioned delivery-state schema and transition engine.
- Typed outcome/error vocabulary shared by all adapters.
- Policy decision interface with stable reason codes.
- Immutable work and policy snapshots.
- Runtime-enforced role separation and approval freshness.
- Append-only event schema and evidence graph MVP.
- Migration adapter for the current board-driven flow.

Exit criteria:

- Invalid transitions, self-approval, stale approval, and evidence reuse are denied by
  executable negative tests.
- A process restart cannot lose or duplicate a transition.
- Every completed work item has a traversable Requirement-to-artifact evidence graph.

### Phase 2 — Governed fresh-context loop

**Objective:** gain Ralph's persistence and autonomy without relying on agent trust.

Deliverables:

- Agent-runtime adapter contract, initially Claude Code plus one second implementation.
- Fresh-context iteration runner scoped to one Story.
- Structured progress, learning, and handoff schemas.
- Attempt/time/token/cost/file/network/tool budgets.
- Retry classification, circuit breaker, cancellation, pause, and human escalation.
- External completion evaluator tied to acceptance criteria.
- Policy-controlled lifecycle hooks.

Exit criteria:

- A multi-iteration Story survives context and runner restarts without losing state.
- False completion markers, repeated failing attempts, and budget exhaustion cannot
  move work to `SELF_VERIFIED`.
- The same conformance scenario runs through two agent-runtime adapters.

### Phase 3 — Isolated execution and credential brokerage

**Objective:** establish a defensible enterprise security boundary.

Deliverables:

- Ephemeral sandbox profiles with read/write mount policy.
- Default-deny egress with audited exceptions.
- Short-lived workload identities and task-scoped credential broker.
- Approved tool/MCP/plugin registry with provenance.
- Sandbox and runtime attestations included in the evidence graph.
- Content-safe log pipeline and customer-controlled export.
- Kill switch by tenant, project, connector, model, or workflow version.

Exit criteria:

- A compromised prompt cannot read host credentials, reach an undeclared destination,
  change policy, or reuse a credential after task expiry in adversarial tests.
- Security can terminate active work and prove termination from exported events.
- No long-lived shared secret is required for the golden path.

### Phase 4 — Workflow control plane

**Objective:** gain Archon's explicit composition and operability without creating a
parallel source of truth.

Deliverables:

- Signed, versioned workflow definition format with a constrained node catalogue.
- Durable scheduler and resumable execution state.
- Approval, agent, verification, integration, wait, decision, and notification nodes.
- Workflow template promotion through development, validation, and production stages.
- Operator UI for execution state, approvals, evidence completeness, and failures.
- Adapter SDK and certification suite.
- Event/webhook interface for board, forge, CI, and SIEM integrations.

Exit criteria:

- A workflow cannot execute an unapproved node type or mutate an in-flight definition.
- UI state is reconstructable from durable events and does not become a separate
  requirements backlog.
- Failure injection demonstrates idempotent resume and compensation behavior.

### Phase 5 — Continuous control assurance

**Objective:** make control effectiveness continuously demonstrable.

Deliverables:

- Scheduled falsification suite covering identity, policy, sandbox, workflow, review,
  evidence, supply-chain, and release controls.
- Signed control-test results and drift alerts.
- Policy/workflow diff risk classification and mandatory review routing.
- Evidence completeness and control-health dashboards.
- GRC/SIEM export packs and auditor-facing evidence queries.
- Emergency-change and break-glass workflow with post-event review.

Exit criteria:

- Every preventive control has at least one maintained negative test or a documented
  reason why testing is external.
- Drift or missing evidence opens an actionable incident/control task automatically.
- An independent reviewer can reconstruct a sampled release without agent transcripts.

### Phase 6 — Regulated-industry productization

**Objective:** make deployment and operation repeatable across enterprise customers.

Deliverables:

- Single-tenant and customer-managed deployment reference architectures.
- Tenant isolation, regional deployment, encryption, backup, restore, and disaster
  recovery controls.
- Administrative RBAC, SSO/SCIM, audit APIs, retention, residency, and legal hold.
- Signed releases, upgrade/rollback channels, vulnerability-disclosure process, and
  support lifecycle.
- Control catalogue and customer responsibility matrix.
- Pilot packs for selected regulated industries.
- Independent penetration test and external assurance plan.

Exit criteria:

- Recovery objectives and tenant isolation are independently tested.
- Upgrade and rollback preserve evidence integrity and in-flight workflow safety.
- Design-partner risk, security, and audit teams accept the evidence package for a
  bounded production use case.

## 10. Cross-cutting workstreams

The roadmap phases should be delivered through persistent workstreams.

| Workstream | First outcome | Long-term outcome |
|---|---|---|
| Runtime | Durable state machine | Highly available workflow execution |
| Security | Threat model and CI hardening | Isolated execution and credential brokerage |
| Evidence | Event schema and graph MVP | Tamper-evident export and audit queries |
| Adapters | Versioned current ports | Certified ecosystem SDK |
| Policy | Transition and SoD rules | Central policy lifecycle and control packs |
| Developer experience | Reproducible installer | Self-service onboarding with safe defaults |
| Operator experience | Structured status CLI | Enterprise control-plane UI |
| Assurance | Existing falsification manifest | Continuous control validation |
| Privacy | Data inventory and minimization | Residency, retention, deletion, legal hold |
| Product | Design-partner discovery | Supported regulated-industry offering |

## 11. Prioritization rules

When roadmap choices compete, use this order:

1. Close an authorization, isolation, credential, or evidence-integrity gap.
2. Move a claimed control from prose into an enforceable boundary.
3. Make an existing decision durable, idempotent, and recoverable.
4. Improve audit reconstruction and evidence portability.
5. Reduce adoption and operating cost.
6. Add execution autonomy.
7. Add UI convenience.

No autonomy feature should ship without budgets, cancellation, evidence, and an
escalation path. No dashboard should become authoritative for a fact owned by an
enterprise source system.

## 12. Pilot strategy

Select two or three design partners with:

- an existing approved coding-agent pilot;
- Azure DevOps or GitHub with enforceable branch policies;
- a mature CI/CD pipeline and artifact registry;
- security and compliance representatives willing to define evidence needs;
- a bounded, non-safety-critical repository suitable for controlled production use;
- measurable manual change-control cost today.

### Pilot use case

Choose one repeatable change class, such as dependency maintenance, test coverage,
internal API evolution, or low-risk service enhancement. Do not begin with emergency
production response, safety-critical code, regulated decision models, or broad access
to production data.

### Pilot stages

1. **Observe:** agent proposes changes; humans perform all authoritative transitions.
2. **Constrain:** agent executes in isolation; humans approve integration and release.
3. **Automate low-risk transitions:** policy permits pre-approved actions with complete
   evidence; exceptions still escalate.
4. **Expand by evidence:** add repositories, tools, and change classes only after control
   tests and incident data support the decision.

### Success metrics

Measure both productivity and control effectiveness:

- lead time from authorized Story to verified release;
- human review and coordination time;
- percentage of executions completing within budget;
- first-pass verification rate;
- retry and escalation rate by reason;
- percentage of releases with complete evidence graphs;
- stale or invalidated evidence detected before release;
- unauthorized action attempts denied;
- overrides by reason, actor, and age;
- mean time to suspend and investigate an execution;
- audit sample reconstruction time;
- defects, security findings, and rollbacks compared with the human baseline;
- model and infrastructure cost per accepted change.

Do not use lines of code, agent activity, or number of automated tasks as primary
success measures.

## 13. Build, integrate, or defer decisions

| Capability | Decision | Reason |
|---|---|---|
| Delivery state machine | Build | Core differentiated control boundary |
| Ralph-style iteration runner | Build a small runtime | Central to durable autonomous work; keep adapter-neutral |
| General visual workflow canvas | Defer, then build/buy selectively | Not required until schemas and policy semantics stabilize |
| Enterprise board | Integrate | Existing planning system remains authoritative |
| Source control and CI/CD | Integrate | These remain authoritative delivery boundaries |
| Policy engine | Integrate behind an internal interface | Avoid coupling product semantics to one evaluator |
| Identity provider and PKI | Integrate | Enterprise authority must stay external |
| Evidence graph schema | Build; export using open formats where possible | Core differentiation and portability requirement |
| Artifact signing/SBOM | Integrate | Existing supply-chain platforms should remain authoritative |
| Sandbox orchestration | Integrate commodity runtime; build policy/profile layer | Isolation plumbing is not the differentiator |
| RAG/knowledge store | Defer | High governance cost; prove a bounded need first |
| SIEM/GRC storage | Integrate/export | Customers own retention and investigation systems |
| Model hosting | Integrate | Maintain provider choice and data-boundary flexibility |

## 14. Key risks and responses

| Risk | Consequence | Response |
|---|---|---|
| Product becomes an over-complex shell framework | Low adoption and fragile operation | Stabilize contracts, move runtime to typed implementation, retain CLI simplicity |
| UI work precedes control semantics | Attractive but unauditable system | Complete state/evidence schemas before visual composition |
| Agent instructions are marketed as controls | False assurance | Label hygiene vs enforcement and require falsification evidence |
| Central control plane becomes a privileged attack target | Cross-tenant compromise | Plane separation, least privilege, tenant isolation, signed definitions, pen testing |
| Board and runtime diverge | Duplicate or unauthorized work | Idempotency keys, concurrency tokens, reconciliation, board remains authoritative |
| Evidence store contains sensitive code/prompts | Privacy and breach impact | Metadata-first evidence, classification, minimization, encryption, retention controls |
| Retrieval introduces poisoned instructions | Tool misuse or policy bypass | Provenance, content/data separation, authorization outside the model |
| Retry loops amplify cost or unsafe behavior | Financial or security incident | Budgets, typed retries, circuit breakers, human escalation |
| Regulation is reduced to a checklist | Misleading customer claims | Qualified review, responsibility matrix, jurisdiction/version control |
| Vendor APIs change rapidly | Broken controls or silent degradation | Adapter conformance, compatibility matrix, fail-visible behavior, release qualification |

## 15. First implementation backlog

The first backlog should create foundations rather than immediately add a dashboard.

| Priority | Capability | Demonstrable result |
|---:|---|---|
| 1 | Current-control inventory | Every claim is classified and linked to enforcement/evidence |
| 2 | Threat model | Trust boundaries and top abuse cases have owners and tests |
| 3 | State-machine contract | Illegal transitions and self-approval fail executable fixtures |
| 4 | Evidence event schema | One current delivery exports a complete normalized event chain |
| 5 | Typed adapter outcomes | No adapter can collapse failure into unsupported or success |
| 6 | Signed work/policy snapshot | Execution inputs are immutable and reconstructable |
| 7 | Fresh-context runner spike | One Story completes over multiple bounded sessions |
| 8 | External completion evaluator | False agent completion cannot advance lifecycle state |
| 9 | Budget and circuit breaker | Runaway attempts stop and escalate deterministically |
| 10 | Sandbox/credential-broker spike | Agent performs one board and forge operation without receiving a reusable secret |
| 11 | Evidence export | Customer-controlled storage receives integrity-protected records |
| 12 | Second runtime adapter | Core workflow is proven independent of Claude Code |

Each backlog item should become a governed Requirement with behavior expressed as
positive and negative scenarios. Security controls require abuse-case tests, not only
happy-path acceptance tests.

## 16. Decision gates

Before moving between major phases, answer these questions with evidence:

### Gate A — from local harness to runtime

- Which current behaviors are actual controls, and which are conventions?
- Can all critical state be reconstructed without a chat transcript?
- Are work, policy, source, and evidence identities immutable and distinct?

### Gate B — before managed autonomous execution

- Can the execution be stopped externally?
- Can it operate without ambient or long-lived credentials?
- Do budgets and circuit breakers work under adversarial tests?
- Can it neither approve itself nor forge authoritative evidence?

### Gate C — before enterprise control-plane deployment

- Are tenant, identity, policy, and encryption boundaries externally reviewed?
- Can customers export and independently interpret evidence?
- Are upgrade, rollback, backup, and disaster recovery tested?
- Is every executable extension inventoried, pinned, and revocable?

### Gate D — before regulated production claims

- Has the customer mapped the technical controls into its own control framework?
- Are shared responsibilities explicit?
- Has an independent assessment tested control design and operating effectiveness?
- Are limitations and unsupported use cases contractually clear?

## 17. Product narrative

Avoid positioning the product as “more autonomous coding.” The defensible narrative is:

> Existing coding agents optimize the act of producing code. This harness governs the
> organizational act of accepting agent-produced change.

Ralph-like persistence makes execution more capable. Archon-like workflow composition
makes it more operable. The current harness's traceability, independent review,
merge-candidate verification, and falsification evidence make it suitable for controlled
enterprise adoption. The product succeeds only if those strengths become externally
enforced, machine-readable, and auditable rather than remaining dependent on a
well-behaved agent session.
