# Observability and Audit Logging

How to enable and interpret agent activity observability for security, debugging, and traceability.

## What is captured

The dotfiles-claude agent runtime integrates with Claude Code's OpenTelemetry support to capture:

- **Tool invocations** — every Bash, Read, Write, Edit, MCP tool call, with parameters and results.
- **Timing and latency** — span durations for agent dispatch, specialist work, verification runs.
- **Attribution** — every action carries the **runner identity** (`RUNNER_ID`, the per-session identity from REQ-337) and, when applicable, a **request/trigger id** for correlation across subagent dispatches.

## How to enable OpenTelemetry

Claude Code supports OpenTelemetry export when the runtime is configured with the appropriate environment variables. Set these in your shell or in a session-scoped launcher script:

```bash
# Enable Claude Code telemetry export
export CLAUDE_CODE_ENABLE_TELEMETRY=1

# Configure OpenTelemetry exporter (OTLP endpoint)
export OTEL_EXPORTER_OTLP_ENDPOINT="https://your-otlp-collector.example.com:4317"

# Optional: set service name and environment
export OTEL_SERVICE_NAME="dotfiles-claude-orchestrator"
export OTEL_RESOURCE_ATTRIBUTES="environment=production,team=platform"

# Optional: configure authentication if your collector requires it
export OTEL_EXPORTER_OTLP_HEADERS="x-api-key=YOUR_API_KEY"
```

Replace `https://your-otlp-collector.example.com:4317` with your actual OTLP collector endpoint. Common backends include:

- **Honeycomb** — `https://api.honeycomb.io:443` (use `x-honeycomb-team` header)
- **Datadog** — `https://trace.agent.datadoghq.com:4317`
- **Jaeger** — typically `http://localhost:4317` (local collector)
- **Grafana Cloud** — check your Grafana Cloud instance for the endpoint
- **New Relic** — `https://otlp.nr-data.net:4317` (use `api-key` header)

When telemetry is enabled, every agent session exports traces to the configured endpoint. The orchestrator's dispatch loop creates a root span; each specialist subagent invocation is a child span.

## Attribution and traceability

Every action is stamped with:

- **Runner identity (`RUNNER_ID`)** — the per-session identity set at orchestrator startup. Defaults to `${CLAUDE_SESSION_ID:-$(hostname)-$$}`. Override with `export RUNNER_ID=<unique>` (e.g., `alice-mbp`, `ci-runner-3`) to distinguish runners.
- **Request/trigger id** — correlation ID carried through dispatch handoffs so a chain of actions (orchestrator → specialist → verification → board update) is traceable back to the originating work item.

The runner identity is already written to `System.AssignedTo` and `System.History` when the orchestrator claims or updates a board work item (see `orchestrator.md` § Atomic claim protocol). The telemetry traces extend that attribution to every tool call and subagent action.

### Example: tracing a Story's execution

When the orchestrator picks up Story 413, the trace structure looks like:

```
orchestrator.drain (RUNNER_ID=alice-mbp, story_id=413)
  ├─ claim_item (story=413, runner=alice-mbp)
  ├─ dispatch:docs-writer (story=413, trigger=413)
  │   ├─ Read(docs/agent-conventions.md)
  │   ├─ Edit(docs/agent-conventions.md)
  │   ├─ Write(docs/usage/observability.md)
  │   └─ Bash(bats tests/requirements/req-381.bats)
  ├─ verify (story=413, command=bats tests/requirements/)
  └─ update_item (story=413, state=Deployed, runner=alice-mbp)
```

Every span carries `RUNNER_ID` and `story_id` attributes, so filtering the traces by runner or story gives the full action chain.

## What is deferred (higher-tier / external)

The agent runtime provides **structured observability** — the raw data for forensics and debugging. Real-time **anomaly detection** and **SIEM correlation** are platform/external capabilities, not built into the agent itself. Examples of higher-tier functionality:

- **Anomaly detection** — flagging unusual tool invocation patterns, access to sensitive paths, or out-of-policy actions.
- **SIEM integration** — correlating agent traces with network logs, IdP events, and board audit logs to detect supply-chain injection attempts or compromised sessions.
- **Alerting** — real-time notification when a runner accesses credential files, runs privileged commands, or transitions a high-value work item.

These capabilities belong in your organization's observability platform (Datadog, Splunk, Elastic, Honeycomb, etc.) as downstream consumers of the OTLP traces. The agent runtime exports the telemetry; the platform analyzes it.

## Security posture

Observability is one layer of the Zero Trust model (Epic 376):

- **R1 (REQ-337)** — Per-session runner identity and attribution (captured in `System.History` and telemetry traces).
- **R4 (REQ-378)** — Deny-by-default permissions (credential-file denies, no bypass mode).
- **R5 (REQ-381)** — Observability: action logging, traceability, OpenTelemetry export (this document).

Together, these provide auditability (who did what, when) and fail-closed boundaries (what cannot be done). The deny-list enforcement happens at the Claude Code runtime; the observability data proves compliance after the fact.

## Troubleshooting

### Traces not appearing in the collector

1. **Check the endpoint.** Verify `OTEL_EXPORTER_OTLP_ENDPOINT` is reachable from the runner's network.
2. **Check authentication.** If your collector requires an API key, ensure `OTEL_EXPORTER_OTLP_HEADERS` is set.
3. **Check the telemetry toggle.** `CLAUDE_CODE_ENABLE_TELEMETRY` must be `1` or `true`.
4. **Check Claude Code version.** OpenTelemetry support is available in Claude Code 0.x and later (verify your version).

### High trace volume

Agent sessions generate many spans (every tool call is a span). If the volume is too high for your collector's quota:

- **Sample by runner.** Configure probabilistic sampling in the OTLP collector (keep 10% of traces, but always keep traces where `runner_id` matches a watchlist or `error=true`).
- **Filter at the exporter.** Set `OTEL_TRACES_SAMPLER=parentbased_traceidratio` and `OTEL_TRACES_SAMPLER_ARG=0.1` to sample 10% of traces at the source.

### Correlating board updates with telemetry

Board updates carry `System.History` with the runner identity and timestamp. To correlate a board mutation with its trace:

1. Query the board API or UI for the `System.History` entry (shows `RUNNER_ID` and change timestamp).
2. Query your telemetry backend for traces where `runner_id=<RUNNER_ID>` and `timestamp ≈ <change timestamp>`.
3. The root span is the orchestrator's drain; follow the child spans to the board update operation.

## Additional resources

- [Agent conventions](../agent-conventions.md) — the observability/audit-logging standard all agents honor.
- [Orchestrator](../../home/agents/orchestration/orchestrator.md) — runner identity, claim protocol, `System.History` attribution.
- [Governance](governance.md) — centrally-enforced deny-list and managed settings.
- [Work-item schema](../work-item-schema.md) — `System.History` field definition.
