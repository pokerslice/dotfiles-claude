#!/usr/bin/env bash
# PreToolUse guard: refuse to spawn the `orchestrator` agent as a subagent.
#
# Why: Claude Code allows exactly ONE level of subagent nesting. A subagent
# cannot spawn further subagents (the Task/Agent tool is unavailable inside
# one). The orchestrator's whole job is to dispatch specialists, so if it runs
# as a subagent it silently degrades to doing everything inline and
# self-reviewing — defeating the independent-review obligation of a drain.
# The orchestrator must therefore be played by the TOP-LEVEL session, which
# dispatches feature-builder/test-writer/pr-reviewer/security-reviewer as its
# own direct children.
#
# Fires on Task/Agent tool calls; denies (exit 2) only when
# tool_input.subagent_type == "orchestrator". Fails open on any parse error so
# it can never wedge normal tool use.

input="$(cat)"

subagent="$(printf '%s' "$input" | jq -r '.tool_input.subagent_type // empty' 2>/dev/null)"

if [ "$subagent" = "orchestrator" ]; then
  echo "BLOCKED: never spawn the 'orchestrator' as a subagent. Claude Code permits only one level of nesting, so a subagent-orchestrator cannot dispatch specialists (Task/Agent is unavailable inside subagents) and silently degrades to inline self-review — skipping the independent pr-reviewer/security-reviewer pass a drain requires. Orchestrate from the TOP-LEVEL session instead: run the classify->dispatch loop yourself and spawn feature-builder/test-writer/pr-reviewer/security-reviewer as direct Agent calls. (For a heavy parallel-review fan-out, use the Workflow tool.)" >&2
  exit 2
fi

exit 0
