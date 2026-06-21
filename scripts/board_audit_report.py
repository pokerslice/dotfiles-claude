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
# Container types expected to have children when New/Active.
CONTAINER_TYPES = {"Epic", "Requirement", "Agent Enabled Feature", "Feature"}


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
