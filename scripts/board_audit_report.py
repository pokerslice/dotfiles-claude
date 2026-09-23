#!/usr/bin/env python3
"""board_audit_report.py — analyse board records and print a grouped report.

Reads a JSON array of work-item records on stdin (produced by board-audit.sh),
applies the four hygiene checks, and prints one section per check. Pure
read-only analysis: no network, no board mutation.

Each record: {id, type, state, title, created, changed, parent, children}
"""
import json
import os
import re
import sys
from datetime import datetime, timezone

DUP_WINDOW_MIN = int(os.environ.get("DUP_WINDOW_MIN", "15"))
STALE_DAYS = int(os.environ.get("STALE_DAYS", "14"))
ORG = os.environ.get("AZDO_ORG", "")
PROJECT = os.environ.get("AZDO_PROJECT", "")

# Terminal states — an item here is "done"; it should not be flagged as open.
# Derived from the board's workitemtypestates categories: only the "Completed"
# and "Removed" categories are terminal. Story uses Released (Completed); Epic/
# Feature use Closed (Completed); Removed is Removed. NOTE: "Resolved" and
# "Deployed" are InProgress/Resolved categories — NOT terminal — so they are
# deliberately excluded (a Deployed child under a Closed parent is a real flag).
CLOSED_STATES = {"Closed", "Released", "Removed", "Done", "Completed"}
# Open states a container may legitimately sit in while still expecting children.
OPEN_PARENT_STATES = {"New", "Active"}

# Types that MUST hang under a parent in the requirement-to-release model.
PARENT_REQUIRED = {"Agent Enabled Feature", "Feature",
                   "Agent Enabled User Story", "User Story"}
# Container types expected to have children when New/Active. Includes the
# Agent-Enabled Epic/Requirement WITs the audit now fetches (else a childless
# Agent Enabled Epic — the board's predominant Epic type — goes unflagged).
CONTAINER_TYPES = {"Epic", "Agent Enabled Epic",
                   "Requirement", "Agent Enabled Requirement",
                   "Agent Enabled Feature", "Feature"}

# Epic-completion certification (REQ-615). "Terminal" here means the work-item is
# DONE for completion purposes, per its type's own workflow — distinct from
# CLOSED_STATES above (which the stale check uses). A Story is done at Deployed or
# Released; a Feature/Epic at Resolved or Closed; a Requirement at Approved (or
# retired). An Epic is certified complete only when its whole subtree is terminal,
# nothing that belongs to its scope is orphaned, and every linked Requirement is
# approved — otherwise the check names what blocks and refuses to certify.
TERMINAL_BY_TYPE = {
    "Agent Enabled User Story": {"Deployed", "Released", "Closed", "Removed"},
    "User Story":               {"Deployed", "Released", "Closed", "Removed"},
    "Agent Enabled Feature":    {"Resolved", "Closed", "Removed"},
    "Feature":                  {"Resolved", "Closed", "Removed"},
    "Agent Enabled Epic":       {"Resolved", "Closed", "Removed"},
    "Epic":                     {"Resolved", "Closed", "Removed"},
    "Agent Enabled Requirement": {"Approved", "Deprecated", "Retired",
                                  "Closed", "Removed"},
    "Requirement":              {"Approved", "Deprecated", "Retired",
                                 "Closed", "Removed"},
}
_TERMINAL_FALLBACK = {"Closed", "Released", "Removed", "Done", "Completed"}
REQ_TYPES = {"Agent Enabled Requirement", "Requirement"}


def is_terminal(rec):
    return rec.get("state", "") in TERMINAL_BY_TYPE.get(
        rec.get("type", ""), _TERMINAL_FALLBACK)


def epic_complete(records, by_id, epic_id):
    """Certify Epic completion (REQ-615). Returns (report_lines, blocking_count).

    blocking_count == 0  => the Epic is certified complete (exit 0).
    blocking_count  > 0  => named blockers; NOT certified (exit non-zero).
    """
    epic = by_id.get(epic_id)
    if not epic:
        return ([f"Epic #{epic_id} was not found in the scanned set — cannot "
                 "certify (widen the audit's WIQL or check the id)."], 1)

    # Walk the subtree via Hierarchy-Forward children.
    seen, stack, subtree = set(), list(epic.get("children") or []), []
    unreadable = []
    while stack:
        cid = stack.pop()
        if cid in seen:
            continue
        seen.add(cid)
        c = by_id.get(cid)
        if not c:
            unreadable.append(cid)
            continue
        subtree.append(c)
        stack.extend(c.get("children") or [])
    subtree_ids = {c["id"] for c in subtree} | {epic_id}

    non_terminal, rollup_pending, unapproved, orphans_in_scope = [], [], [], []
    empty_subtree = []

    # A childless Epic is NOT "complete" — an empty subtree must never certify
    # (it is the same condition the hygiene mode flags as CHILDLESS). Guard first.
    if not subtree and not unreadable:
        empty_subtree.append(
            f"  Epic #{epic_id} has no descendants in scope — nothing to "
            "certify (a childless epic is not complete).")

    # Unapproved linked Requirement — a blocker regardless of the linker's own
    # state. Check the Epic's OWN Related links too, not just descendants'.
    for c in [epic] + subtree:
        for rid in (c.get("related") or []):
            rq = by_id.get(rid)
            if rq and rq.get("type") in REQ_TYPES and not is_terminal(rq):
                unapproved.append(line(c, f"links Requirement #{rid} which is "
                                          f"{rq.get('state')} (not Approved)"))

    for c in subtree:
        if is_terminal(c):
            continue
        all_kids = c.get("children") or []
        kids = [by_id[k] for k in all_kids if k in by_id]
        has_unreadable_kid = any(k not in by_id for k in all_kids)
        if kids and not has_unreadable_kid and all(is_terminal(k) for k in kids):
            # Container whose work is all done — only its state lags. Mechanical
            # roll-up, not a drain. (The epic itself is excluded: its state is
            # what certification resolves, so it is never a blocker here.) Not
            # labelled roll-up-pending if a child is unreadable — the real
            # problem is that missing child, already counted in `unreadable`.
            rollup_pending.append(line(
                c, "all children terminal but this container is not — "
                   "roll its state up"))
        elif not all_kids:
            # A non-terminal leaf (Story, or a truly empty container) — real work.
            non_terminal.append(line(c, f"non-terminal ({c.get('state')}) — "
                                        "drain or retire it"))
        # A container with non-terminal (or unreadable) children is not listed
        # itself — those children are the blockers and appear on their own.

    # Orphans in scope: a parent-required item with no parent that is Related to
    # (or a Related-child of) the epic subtree — it belongs here but isn't linked.
    for r in records:
        if r.get("parent") or r.get("type") not in PARENT_REQUIRED:
            continue
        rels = set(r.get("related") or [])
        if rels & subtree_ids:
            orphans_in_scope.append(line(
                r, "related to this epic's scope but has NO parent link — "
                   "re-parent (then drain/retire) before certifying"))

    lines = []
    lines.append("=" * 64)
    lines.append(f" Epic completion — #{epic_id} "
                 f"[{epic.get('type','?')}/{epic.get('state','?')}] "
                 f"{epic.get('title','').strip()}")
    lines.append(f" Subtree: {len(subtree)} descendant(s)")
    lines.append("=" * 64)

    def sec(name, items):
        lines.append("")
        lines.append(f"## {name}  ({len(items)})")
        lines.extend(items if items else ["  ✓ none"])

    if empty_subtree:
        sec("BLOCKING — empty subtree", empty_subtree)
    sec("BLOCKING — non-terminal descendants (need work)", non_terminal)
    sec("BLOCKING — descendant links an unapproved Requirement", unapproved)
    sec("BLOCKING — orphan in scope (no parent link)", orphans_in_scope)
    sec("ROLL-UP-PENDING — container state lags its terminal children",
        rollup_pending)
    if unreadable:
        sec("UNREADABLE — subtree ids not in the scanned model set "
            "(missing, or a non-model child e.g. a Task)",
            [f"  #{u}" for u in unreadable])

    blocking = (len(empty_subtree) + len(non_terminal) + len(unapproved)
                + len(orphans_in_scope) + len(rollup_pending) + len(unreadable))
    lines.append("")
    lines.append("=" * 64)
    if blocking == 0:
        lines.append(f" ✓ CERTIFIED: Epic #{epic_id} is complete — every "
                     "descendant is terminal, none orphaned, all Requirements "
                     "approved.")
    else:
        lines.append(f" ✗ NOT CERTIFIED: {blocking} item(s) block a clean close "
                     f"of Epic #{epic_id} (see above).")
    lines.append("=" * 64)
    return (lines, blocking)


def parse_dt(s):
    if not s:
        return None
    s = s.replace("Z", "+00:00")
    try:
        return datetime.fromisoformat(s)
    except ValueError:
        return None


def norm_title(t):
    return re.sub(r"\s+", " ", (t or "").strip().lower())


def url(wid):
    if ORG and PROJECT:
        return f"  https://dev.azure.com/{ORG}/{PROJECT}/_workitems/edit/{wid}"
    return ""


def line(rec, issue):
    return (f"  #{rec['id']} [{rec.get('type','?')}/{rec.get('state','?')}] "
            f"{rec.get('title','').strip()}\n      → {issue}")


def main():
    records = json.load(sys.stdin)
    by_id = {r["id"]: r for r in records}
    now = datetime.now(timezone.utc)

    # Epic-completion certification mode (REQ-615): report + exit non-zero unless
    # the whole subtree is terminal. Distinct from the hygiene report below.
    epic_id_env = os.environ.get("EPIC_COMPLETE_ID", "")
    if epic_id_env:
        try:
            epic_id = int(epic_id_env)
        except ValueError:
            print(f"EPIC_COMPLETE_ID is not a numeric id: {epic_id_env!r}",
                  file=sys.stderr)
            sys.exit(2)
        lines, blocking = epic_complete(records, by_id, epic_id)
        print("\n".join(lines))
        sys.exit(1 if blocking else 0)

    orphans, childless, stale_open, stale_idle = [], [], [], []

    for r in records:
        typ = r.get("type", "")
        state = r.get("state", "")
        is_closed = state in CLOSED_STATES

        # --- ORPHANS: parent-required type with no parent, still live ---------
        if typ in PARENT_REQUIRED and not is_closed and not r.get("parent"):
            orphans.append(line(r, "no parent link — model requires one"))

        # --- CHILDLESS: container in an open state with zero children ---------
        if (typ in CONTAINER_TYPES and state in OPEN_PARENT_STATES
                and not r.get("children")):
            childless.append(line(r, f"{state} container with no child items"))

        # --- STALE (open child under closed parent) --------------------------
        pid = r.get("parent")
        if pid and pid in by_id and not is_closed:
            if by_id[pid].get("state") in CLOSED_STATES:
                stale_open.append(line(
                    r, f"open child of CLOSED parent #{pid} "
                       f"({by_id[pid].get('state')})"))

        # --- STALE (non-terminal item untouched for STALE_DAYS) --------------
        if not is_closed:
            changed = parse_dt(r.get("changed"))
            if changed:
                age = (now - changed).days
                if age >= STALE_DAYS:
                    stale_idle.append(line(
                        r, f"untouched {age}d (>= {STALE_DAYS}d) in '{state}'"))

    # --- DUPLICATES: group live items by normalized title -------------------
    groups = {}
    for r in records:
        if r.get("state") in CLOSED_STATES:
            continue
        groups.setdefault(norm_title(r.get("title")), []).append(r)
    dup_blocks = []
    for title, items in groups.items():
        if len(items) < 2 or not title:
            continue
        items.sort(key=lambda x: x["id"])
        times = [parse_dt(i.get("created")) for i in items]
        hot = False
        ts = sorted([t for t in times if t])
        for a, b in zip(ts, ts[1:]):
            if abs((b - a).total_seconds()) <= DUP_WINDOW_MIN * 60:
                hot = True
        tag = "  ⚠ HOT (created close together)" if hot else ""
        block = [f'  "{items[0].get("title","").strip()}" '
                 f'— {len(items)} live copies{tag}']
        for i in items:
            block.append(f"      #{i['id']} [{i.get('type','?')}/"
                         f"{i.get('state','?')}] created {i.get('created','?')}")
        dup_blocks.append("\n".join(block))

    # ------------------------------------------------------------------------
    # Render
    # ------------------------------------------------------------------------
    stamp = now.strftime("%Y-%m-%d %H:%M UTC")
    total = (len(orphans) + len(dup_blocks) + len(childless)
             + len(stale_open) + len(stale_idle))
    out = []
    out.append("=" * 64)
    out.append(f" Board hygiene audit — {PROJECT} — {stamp}")
    out.append(f" Scanned {len(records)} work items | {total} finding(s)")
    out.append("=" * 64)

    def section(name, items, empty="none"):
        out.append("")
        out.append(f"## {name}  ({len(items)})")
        if items:
            out.extend(items)
        else:
            out.append(f"  ✓ {empty}")

    section("ORPHANS — parent-required item with no parent", orphans,
            "no orphaned Features/Stories")
    section("DUPLICATES — same-title live items", dup_blocks,
            "no duplicate titles")
    section("CHILDLESS — open container with no children", childless,
            "no empty containers")
    section("STALE — open child under closed parent", stale_open,
            "no open children under closed parents")
    section(f"STALE — non-terminal item idle ≥ {STALE_DAYS}d", stale_idle,
            "nothing stuck")

    out.append("")
    out.append("=" * 64)
    out.append(" Report-only. No board items were modified.")
    out.append("=" * 64)
    print("\n".join(out))


if __name__ == "__main__":
    main()
