#!/usr/bin/env bats
#
# @verifies REQ-381
# REQ-381 — "Zero Trust R5 — security observability: action logging, traceability, OTel"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/security.md (observability/audit-logging standard + practical guide),
#             README.md (index entry)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
CONVENTIONS="${REPO_ROOT}/docs/security.md"
OBSERVABILITY="${REPO_ROOT}/docs/security.md"
USAGE_README="${REPO_ROOT}/README.md"

@test "REQ-381: security.md documents observability/audit-logging standard" {
  content=$(cat "$CONVENTIONS")
  grep -qE "(Observability|observability)" <<<"$content"
  grep -qE "audit logging" <<<"$content"
}

@test "REQ-381: security.md documents runner identity (RUNNER_ID)" {
  content=$(cat "$CONVENTIONS")
  grep -qE "runner identity" <<<"$content"
  grep -qE "RUNNER_ID" <<<"$content"
}

@test "REQ-381: security.md documents per-session identity from REQ-337" {
  content=$(cat "$CONVENTIONS")
  grep -qE "(per-session identity|session identity)" <<<"$content"
  grep -qE "REQ-337" <<<"$content"
}

@test "REQ-381: security.md documents request/trigger id for traceability" {
  content=$(cat "$CONVENTIONS")
  grep -qE "(request.*id|trigger.*id)" <<<"$content"
  grep -qE "traceable" <<<"$content"
}

@test "REQ-381: security.md standard documents System.History attribution" {
  content=$(cat "$CONVENTIONS")
  grep -qE "System\.History" <<<"$content"
  grep -qE "attribution" <<<"$content"
}

@test "REQ-381: security.md documents tool invocations and data access logged" {
  content=$(cat "$CONVENTIONS")
  grep -qE "tool invocation" <<<"$content"
  grep -qE "data access" <<<"$content"
}

@test "REQ-381: security.md is honest about SIEM/anomaly detection being external" {
  content=$(cat "$CONVENTIONS")
  grep -qE "(anomaly detection|SIEM)" <<<"$content"
  grep -qE "(higher.tier|platform|external)" <<<"$content"
  grep -qE "not built" <<<"$content"
}

@test "REQ-381: docs/security.md exists" {
  [ -f "$OBSERVABILITY" ]
}

@test "REQ-381: security.md documents enabling Claude Code OpenTelemetry" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "CLAUDE_CODE_ENABLE_TELEMETRY" <<<"$content"
}

@test "REQ-381: security.md documents OTEL_EXPORTER_OTLP_ENDPOINT" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "OTEL_EXPORTER_OTLP_ENDPOINT" <<<"$content"
}

@test "REQ-381: security.md documents OTEL env vars for configuration" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "OTEL_SERVICE_NAME" <<<"$content"
  grep -qE "OTEL_RESOURCE_ATTRIBUTES" <<<"$content"
}

@test "REQ-381: security.md gives OTLP endpoint placeholder example" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "your-otlp-collector\.example\.com" <<<"$content"
}

@test "REQ-381: security.md documents what is captured (tool calls)" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "tool.*invocation" <<<"$content"
  grep -qE "(Bash|Read|Write|Edit)" <<<"$content"
}

@test "REQ-381: security.md documents what is captured (timing)" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "(timing|latency|duration)" <<<"$content"
}

@test "REQ-381: security.md documents attribution via RUNNER_ID" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "RUNNER_ID" <<<"$content"
  grep -qE "attribution" <<<"$content"
}

@test "REQ-381: security.md documents request/trigger id for correlation" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "(request.*id|trigger.*id)" <<<"$content"
  grep -qE "correlation" <<<"$content"
}

@test "REQ-381: security.md guide documents System.History attribution" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "System\.History" <<<"$content"
}

@test "REQ-381: security.md defers anomaly detection to external platform" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "anomaly detection" <<<"$content"
  grep -qE "(higher.tier|platform|external)" <<<"$content"
}

@test "REQ-381: security.md defers SIEM correlation to external platform" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "SIEM" <<<"$content"
  grep -qE "(platform|external)" <<<"$content"
}

@test "REQ-381: security.md clarifies what is deferred" {
  content=$(cat "$OBSERVABILITY")
  grep -qE "(deferred|not built)" <<<"$content"
}

@test "REQ-381: README.md links docs/security.md (observability home)" {
  content=$(cat "$USAGE_README")
  grep -qE "security\.md" <<<"$content"
}

@test "REQ-381: README.md mentions observability or audit" {
  content=$(cat "$USAGE_README")
  grep -qE "(Observability|observability|Audit|audit)" <<<"$content"
}
