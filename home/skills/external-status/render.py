#!/usr/bin/env python3
"""render.py — build the external status page from two inputs.

  python3 -I render.py [--strict] <snapshot.json> <narrative.json> <out.html>

snapshot.json  facts, from collect.sh (board, forge, repo). Every number on the
               page is computed here from it; nothing numeric is typed by hand.
narrative.json judgement, written by the skill run: plain-language intro,
               principles, theme mapping of PRs, batch summaries, roadmap
               horizons, attention items. Text only, plus the ids it points at.

WHY THE SPLIT. The agent writes words; the numbers come from the board and the
forge. So the narrative is checked for figures: a number in a narrative text
field (a count, a date, a duration, "24th", "3x", "10k", "5ms", "2wk"), or a
bare JSON number anywhere a reference field is not, is named on stderr, and
with --strict the page is refused (exit 65, nothing written). Ids are not figures: "AB#12", "#12", an id list such as "AB#12, 13"
or "AB#12/13", and digits inside a word or a version ("v2", "R0-R3", "v1.2.3")
pass. Only the reference fields are exempt from the check, by their place in
the narrative (themes[].id/loop/prs, loop[].id, batch_notes.*.theme,
attention[].level/figure, roadmap.*[].epic/feature) and only when they hold
the reference shape; the same key anywhere else is text and is checked.

The page is self-contained HTML (Google Fonts only), theme-aware, and safe:
every string from either input is HTML-escaped and never decoded first, so
board text such as "<script>" or "&amp;" shows as the characters it is. No URL
is taken from data: links are built from the snapshot's repo_url and
item_url_base, only when those start with https://, and otherwise (a mock
board, a forge with no https:// repository URL, anything else) ids render as
plain text. Whether pull requests were read at all is the snapshot's answer
(forge.platform set and no forge.note), never a vendor name.

Work outside the Epics. A Story with no parent Epic or Feature on the page is
a normal part of delivery, so it is a peer of the Epics: a roadmap row with
the same progress bar (open, in progress, delivered, from the profile's
states; a closed Story, or one in a state the profile does not name, is counted
apart and is not in the bar), a share of the Stories delivered
in the recent window beside each Epic's ("Where delivery went": the shares add
up to every Story delivered there), and a count per kind. The kind is the collector's, from the
title's leading conventional prefix; this file only counts it. A delivered
Story is placed in the window by the date it entered its current state where
the board records one (its latest state change, not its first delivery: a move
from one delivered state to another dates it again, and the page says so),
else by its last change (the page says which, and how many); a date more than
a day after generated_at is no date. When no delivered Story is dated (a board
whose projection reads no dates, delivery_dates false), the page says the
window cannot be computed: an unknown is never shown as a zero. A share row is
labelled by the narrative's roadmap label for that Epic or Feature (the first
one with any text), else by its board title only when the board names this
component for it (component_own is not false), else by its id alone; a label
left empty once its bidirectional controls and blanks are stripped is no
label. A Story share that points at an Epic or Feature the snapshot does not
list is refused (65), never shown as an untitled row. Board text in a label is
stripped of bidirectional controls and isolated (<bdi>), so it cannot reorder
the id beside it, and only that text is cut with an ellipsis: the id and the
"(Feature, no Epic here)" tag are never clipped. Unstamped Stories the collector
left to another component (every Epic and Feature parent is that component's)
are in none of these views; the page gives their count beside the roadmap,
never an id or a title.

Progress of an Epic or Feature. The bar is the delivered Stories over those not
closed. A closed Story is called closed WITHOUT DELIVERY only when the profile
lists its state as that (undelivered_states); otherwise only "closed". Another
component's Stories are in no figure, and the item says how many there are
(other_component_stories): an item with none of this project's Stories counted
reads "complete", "not broken into stories yet" or "every story closed" only when
that number is known to be zero (null: the collector could not tell), and
"complete" only when the board's own state for the item is a finished one as
well. A roadmap entry whose Epic or Feature the snapshot does not hold is said to
be not on this page, never not on the board: the collector leaves out another
component's.

Batches. Only the newest batch can be the current one, and only while one of
its items is still only claimed AND (its newest marker is younger than
CURRENT_DAYS, or one of its claimed items has an open PR). An older
claimed-only item is shown in Recent batches as "unfinished". A Story's PR is
found by the PR numbers its own comments recorded for that batch, or by a
branch name the drain gives it (<type>/<title slug>, worktree-<type>+<title
slug>, or <type>/<id>-...), never by a title; PRs from forks never reach the
snapshot. The stepper shows only what the snapshot proves: claimed, PR open,
its CI verdict, landed (the PR is merged). A current-batch item that reported
an outcome shows that outcome's pill instead of the stepper.

Stdlib only. Exit codes: 0 page written · 64 usage · 65 refused (--strict
figure, or a narrative that does not fit the snapshot's shape).
"""
import html
import json
import re
import sys
from datetime import datetime, timedelta, timezone

THEME_ID = re.compile(r"\A[a-z][a-z0-9-]{0,31}\Z")
LEVELS = {"warn", "info"}
CURRENT_DAYS = 7
DRAIN_TYPES = ("feat", "fix", "chore", "docs")
# An id ("#12", "AB#12") and the ids listed straight after it ("AB#12, 13",
# "AB#12/13", "AB#12 and 13"): a continuation counts as an id only when a list
# separator, a closing mark or the end follows it, so "AB#12, 98 open" still
# shows its figure. Ids are blanked before the figure scan.
ID_LIST = re.compile(
    r"[A-Za-z]*#\d+"
    r"(?:\s*(?:,|/|&|\band\b)\s*#?\d+(?=\s*(?:[,/&)\].;:!?]|\band\b|$)))*")
# A digit run (with decimals or a time) and an optional unit or ordinal
# suffix, that is not part of a word or a version ("v2", "R3", "v1.2.3").
FIGURE = re.compile(
    r"(?<![\w#.,:])\d+(?:[.,:]\d+)*(?:(?i:st|nd|rd|th|ms|wk|x|k|m|s|h|d|w))?(?!\w)")
# The kinds collect.sh derives for a Story outside the Epics (from its title's
# leading conventional prefix), in the order the page lists them; anything else
# in a snapshot is counted as other.
KINDS = (
    ("fix", "corrects existing behaviour"),
    ("feature", "adds a capability"),
    ("chore", "upkeep: settings, dependencies, clean-up"),
    ("docs", "documentation only"),
    ("retro", "mechanisms from a retrospective"),
    ("other", "no fix, feat, chore or docs prefix"),
)
FIGURES = {
    "unmapped_changes": "recent changes not mapped to a theme",
    "failing_open_prs": "open changes with failing checks",
    "open_prs": "open changes",
}
# Figures an attention item may no longer carry, and why. Stories with no parent
# are shown beside the Epics as a peer (AB#857), never as a risk: an attention
# item naming this figure is refused under --strict; otherwise the item is
# shown without the figure (its text and the work item it names are kept).
RETIRED_FIGURES = {
    "unparented_open_stories": "Stories outside the Epics are shown beside the roadmap, not as a risk",
}
# The longest delivery window the page accepts (ten years); a longer one is a
# malformed snapshot, not a window.
MAX_WINDOW_DAYS = 3650
# Unicode bidirectional controls (Bidi_Control): stripped from board text that
# shares a line with a computed id, so a title cannot reorder that id.
BIDI = re.compile("[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]")


def esc(s):
    return html.escape(str(s if s is not None else ""), quote=True)


def parse_ts(s):
    return datetime.fromisoformat(str(s).replace("Z", "+00:00"))


def batch_date(b):
    return datetime.strptime(b["started"], "%Y%m%dT%H%M%SZ").replace(tzinfo=timezone.utc)


def fmt_day(d):
    return f"{d.day} {d.strftime('%b %Y')}"


def has_figure(text):
    return FIGURE.search(ID_LIST.sub(" ", text)) is not None


def _plain_id(v):
    return isinstance(v, str) and THEME_ID.match(v) is not None


def _int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def is_ref(path, v):
    """True when the narrative value at `path` (a tuple of keys and indexes) is
    a reference field in its reference shape, so it is not prose."""
    n = len(path)
    if n == 3 and path[0] == "themes" and isinstance(path[1], int):
        if path[2] == "id":
            return isinstance(v, str)  # refused below unless it is a THEME_ID
        if path[2] == "loop":
            return isinstance(v, list) and all(_plain_id(x) for x in v)
        if path[2] == "prs":
            return isinstance(v, list) and all(_int(x) for x in v)
    if n == 3 and path[0] == "loop" and isinstance(path[1], int) and path[2] == "id":
        return _plain_id(v)
    if n == 3 and path[0] == "batch_notes" and isinstance(path[1], str) and path[2] == "theme":
        return _plain_id(v)
    if n == 3 and path[0] == "attention" and isinstance(path[1], int) and path[2] in ("level", "figure"):
        return isinstance(v, str)  # a level is refused below unless known; a figure only names a computed value
    if n == 4 and path[0] == "roadmap" and isinstance(path[2], int) and path[3] in ("epic", "feature"):
        return _int(v)
    return False


def path_str(path):
    out = ""
    for k in path:
        out += f"[{k}]" if isinstance(k, int) else (f".{k}" if out else str(k))
    return out


def figures_in(node, path=()):
    """Yield (path, text) for every narrative text field holding a figure."""
    if path and is_ref(path, node):
        return
    if isinstance(node, dict):
        for k, v in node.items():
            yield from figures_in(v, path + (k,))
    elif isinstance(node, list):
        for i, v in enumerate(node):
            yield from figures_in(v, path + (i,))
    elif isinstance(node, str) and has_figure(node):
        yield path_str(path), node
    elif isinstance(node, (int, float)) and not isinstance(node, bool):
        # A bare JSON number in a prose position is a figure too (it renders).
        yield path_str(path), str(node)


def drain_slug(title, item_id):
    """The drain's branch slug for a title (drain references/change-flow.md):
    ASCII-lowercased, every other byte '-', runs collapsed, trimmed, cut to 40."""
    out = []
    for c in str(title or "").encode("utf-8"):
        if 65 <= c <= 90:
            out.append(chr(c + 32))
        elif 97 <= c <= 122 or 48 <= c <= 57:
            out.append(chr(c))
        else:
            out.append("-")
    slug = re.sub(r"-+", "-", "".join(out)).strip("-")[:40].rstrip("-")
    return slug or f"ab-{item_id}"


def drain_branch(item, ref):
    """True when a head branch name is one the drain gives this item."""
    ref = str(ref or "")
    slug = drain_slug(item.get("title"), item["id"])
    for t in DRAIN_TYPES:
        if ref in (f"{t}/{slug}", f"worktree-{t}+{slug}"):
            return True
    return re.fullmatch(r"(?:%s)/%d(?:-[a-z0-9-]*)?" % ("|".join(DRAIN_TYPES), int(item["id"])), ref) is not None


def parse_ts_or_none(s):
    """A board change date, or None when there is none or it does not parse."""
    if not isinstance(s, str):
        return None
    try:
        t = parse_ts(s)
    except ValueError:
        return None
    return t if t.tzinfo is not None else None


def shares(counts):
    """Whole percentages for the counts that add up to exactly 100 (largest
    remainder; ties go to the earlier entry). An empty or all-zero list gets
    all zeros."""
    total = sum(counts)
    if total <= 0:
        return [0] * len(counts)
    raw = [c * 100 / total for c in counts]
    out = [int(r) for r in raw]
    order = sorted(range(len(counts)), key=lambda i: (-(raw[i] - out[i]), i))
    for i in order[:100 - sum(out)]:
        out[i] += 1
    return out


def board_text(s, n=255):
    """Board or profile text for one inline run: bidirectional
    controls stripped, cut to n characters, escaped, and isolated."""
    return f"<bdi>{esc(BIDI.sub('', str(s))[:n])}</bdi>"


# DEFERRED: AB#861 — empty-label: zero-width and other format characters (category Cf) are not stripped, so a label of only those is an invisible <bdi></bdi> beside the id.
def label_text(s):
    """Text usable as a label: bidirectional controls stripped and blanks
    trimmed, or None when nothing is left (or there is no text)."""
    if s is None:
        return None
    t = BIDI.sub("", str(s)).strip()
    return t or None


# DEFERRED: AB#862 — literal-null-state: the literal null is filtered here and in collect.sh state_names; the source is load-process.sh reading a missing profile key as the text null, fixed once there.
def state_names(v):
    """A snapshot's list of state names as a set, without blanks or the literal
    text null (what a missing profile key reads as): neither names a state."""
    if not isinstance(v, list):
        return set()
    return {x for x in v if isinstance(x, str) and x.strip() and x != "null"}


def plural(n, one, many):
    return f"{n} {one if n == 1 else many}"


def https_or_none(u):
    return u if isinstance(u, str) and u.startswith("https://") else None


def refuse(msg):
    print(f"render.py: {msg}", file=sys.stderr)
    sys.exit(65)


def main(snap_p, narr_p, out_p, strict):
    S = json.load(open(snap_p, encoding="utf-8"))
    N = json.load(open(narr_p, encoding="utf-8"))

    hits = list(figures_in(N))
    for p, text in hits:
        print(f"render.py: figure in narrative {p}: {text[:80]!r} (numbers come from the snapshot)", file=sys.stderr)
    if hits and strict:
        refuse(f"--strict: {len(hits)} narrative field(s) carry figures; nothing written")
    for t in N["themes"]:
        if not THEME_ID.match(str(t.get("id", ""))):
            refuse(f"theme id {str(t.get('id'))[:40]!r} is not [a-z][a-z0-9-]*")
    for a in N.get("attention", []):
        if a.get("level") not in LEVELS:
            refuse(f"attention level {str(a.get('level'))[:20]!r} is not one of {sorted(LEVELS)}")
    retired = [a for a in N.get("attention", []) if a.get("figure") in RETIRED_FIGURES]
    for a in retired:
        print(f"render.py: attention item {str(a.get('title'))[:40]!r} names the retired figure "
              f"{a['figure']!r}: {RETIRED_FIGURES[a['figure']]}"
              + ("" if strict else "; the item is shown without it"), file=sys.stderr)
    if retired and strict:
        refuse(f"--strict: {len(retired)} attention item(s) name a retired figure; nothing written")

    now = parse_ts(S["generated_at"])
    board = S.get("board") or {}
    forge = S.get("forge") or {}
    repo_url = https_or_none(forge.get("repo_url"))
    item_base = https_or_none(board.get("item_url_base"))
    platform = board.get("platform") or "unknown"
    prefix = "AB#" if platform == "azuredevops" else "#"
    # PRs were read when the snapshot names a forge and carries no note saying
    # they were not: a fact of the snapshot, never of which vendor the forge is
    # (a mock, or any other forge that lists proposals, has real PR data too).
    forge_platform = forge.get("platform")
    prs_read = isinstance(forge_platform, str) and forge_platform != "" and not forge.get("note")
    DONE = state_names(S.get("done_states"))

    prs = {p["number"]: p for p in S["merged_prs"]}
    open_prs = S.get("open_prs", [])
    recent = [p for p in S["merged_prs"] if parse_ts(p["mergedAt"]) >= now - timedelta(days=30)]

    # --- epics and progress -------------------------------------------------
    # How a STORY counts, in every bar and row of the page: the profile's states,
    # as the collector read them. DONE is for Epics and Features only (a Resolved
    # Epic is finished, a Resolved Story is not). A snapshot from before these
    # lists has the one list for both.
    DELIVERED = state_names(S.get("delivered_states"))
    IN_PROGRESS = state_names(S.get("in_progress_states"))
    OPEN = state_names(S.get("open_states"))
    STORY_DONE = DONE if S.get("delivered_states") is None else DELIVERED
    CLOSED = state_names(S["closed_states"]) if S.get("closed_states") is not None else DONE - STORY_DONE - IN_PROGRESS - OPEN
    # The closed states the profile says end a Story WITHOUT delivery. Of any
    # other closed Story (and in a snapshot from before this list) the page
    # says only that it is closed.
    UNDELIVERED = state_names(S.get("undelivered_states"))
    def bucket(state):
        if state in STORY_DONE:
            return "delivered"
        if state in UNDELIVERED:
            return "undelivered"
        if state in CLOSED:
            return "closed"
        if state in IN_PROGRESS:
            return "in progress"
        if state in OPEN:
            return "open"
        # A state the profile does not name: not known to be open work.
        return "other"
    # An Epic's or Feature's (done, total, closed, of those without delivery). A
    # closed Story is neither outstanding nor delivered, so it is not in the total. One
    # in a state the profile does not name is in it, as not done: with no count
    # of its own here, leaving it out would overstate the progress.
    def feat_counts(f):
        n = {}
        for state, k in (f.get("stories") or {}).items():
            n[bucket(state)] = n.get(bucket(state), 0) + k
        cut = n.get("undelivered", 0)
        closed = n.get("closed", 0) + cut
        return n.get("delivered", 0), sum(n.values()) - closed, closed, cut
    # How many Stories under an Epic (its Features included) or a Feature are
    # another component's, so in none of its figures: a count, or None when that
    # is not known (null, or a snapshot from before this field). Anything else is refused.
    def others_of(item):
        n = item.get("other_component_stories")
        if n is not None and not (_int(n) and n >= 0):
            raise ValueError(f"other_component_stories {str(n)[:20]!r} is not a count")
        return n
    epics = {e["id"]: e for e in S["epics"]}
    feats = {f["id"]: f for e in S["epics"] for f in e["features"]}
    feats.update({f["id"]: f for f in S.get("features_without_epic", [])})
    def progress(ref):
        """(item, done, total, closed, of those without delivery, another
        component's) of a roadmap entry; item is None when the snapshot does not hold it."""
        kind = "epic" if ref.get("epic") is not None else "feature"
        item = (epics if kind == "epic" else feats).get(ref.get(kind))
        if item is None:
            return None, 0, 0, 0, 0, None
        parts = [feat_counts(x) for x in [item] + (item["features"] if kind == "epic" else [])]  # an Epic's own Stories, then its Features'
        return (item, *(sum(p) for p in zip(*parts)), others_of(item))
    def no_bar_text(item, lane, closed, cut, others):
        """What an item with no open, in-progress or delivered Story says (HTML)."""
        without = " undelivered" if closed and cut == closed else ""
        if others:
            if closed:
                return f"{closed} closed{without}, +{others} other"
            return "1 story, not this project's" if others == 1 else f"{others} stories, none this project's"
        if others is None:
            return f"{closed} closed{without}" if closed else "no stories counted"
        if closed:
            return f"every story closed{without}"
        if lane == "shipped" and item.get("state") in DONE:
            return "&#10003; complete"
        return "not broken into stories yet"

    # Every kept Epic and Feature the board names no component for
    # (component_stamped is false), whether or not the roadmap names it: the
    # collector keeps them as this project's, so the page says how many board
    # items it took on trust, once per id. The KPI counts include them.
    unstamped = {e["id"] for e in S["epics"] if e.get("component_stamped") is False}
    unstamped |= {f["id"] for f in feats.values() if f.get("component_stamped") is False}
    closed_epics = [e for e in S["epics"] if e["state"] in DONE]
    active_epics = [e for e in S["epics"] if e["state"] not in DONE]

    # --- work outside the Epics, and where delivery went ---------------------
    # Every figure here is computed from the snapshot's Story facts. An older
    # snapshot without these facts gets neither view.
    # DEFERRED: AB#861 — malformed-container-treated-as-absent: a non-list, non-null outside_stories reads as an older snapshot instead of being refused.
    # DEFERRED: AB#861 — partial-snapshot-silent-misread: outside_stories alone marks the newer facts; one without open_states shows open Stories as not counted.
    has_outside = isinstance(S.get("outside_stories"), list)
    outside = S["outside_stories"] if has_outside else []
    parented = S.get("parented_stories")
    parented = [] if parented is None else parented
    # Every Story fact is an object, or the snapshot is malformed: refused, so
    # no Story silently drops out of the counts and the shares.
    if not isinstance(parented, list) or not all(isinstance(x, dict) for x in outside + parented):
        raise ValueError("outside_stories and parented_stories must be lists of objects")
    # Unstamped Stories whose Epic and Feature parents all belong to another
    # component: the collector leaves them to it and gives a count only. A
    # value that is not a count is refused, never read as none.
    left_other = S.get("left_to_other_component")
    left_other = 0 if left_other is None else left_other
    if not (_int(left_other) and left_other >= 0):
        raise ValueError(f"left_to_other_component {str(left_other)[:20]!r} is not a count")
    out_n = {"open": 0, "in progress": 0, "delivered": 0, "closed": 0, "undelivered": 0, "other": 0}
    # DEFERRED: AB#861 — unhashable-snapshot-value: a list or object state or kind is hashed here and below, so the page is refused instead of the value counting as other.
    for x in outside:
        out_n[bucket(x.get("state"))] += 1
    out_all = sum(out_n.values())
    # The bar fills like an Epic's: the delivered Stories, over those open, in
    # progress and delivered. A closed one, or one in a state the profile
    # does not name, is in neither number, and the row counts it apart.
    out_total = out_all - out_n["closed"] - out_n["undelivered"] - out_n["other"]
    out_done = out_n["delivered"]
    # Stories under the page's Epics and Features that no bar counts, said once.
    road_cut = sum(1 for x in parented if bucket(x.get("state")) == "undelivered")
    road_closed = road_cut + sum(1 for x in parented if bucket(x.get("state")) == "closed")
    kind_keys = [k for k, _ in KINDS]
    kind_n = {k: [0, 0] for k in kind_keys}  # [Stories, delivered]
    for x in outside:
        k = x.get("kind") if x.get("kind") in kind_n else "other"
        kind_n[k][0] += 1
        kind_n[k][1] += 1 if x.get("state") in DELIVERED else 0
    # Where delivery went: each delivered Story placed in the window by the
    # date it entered its current state where the board records one, else by
    # its last change; a date more than a day after generated_at is no date.
    # DEFERRED: AB#861 — delivery-window-coupled: the Story window reuses the merged-PR read window; a board delivery window of its own decouples them.
    win_days = forge.get("merged_window_days")
    if has_outside and not (_int(win_days) and 0 < win_days <= MAX_WINDOW_DAYS):
        raise ValueError(f"forge.merged_window_days {str(win_days)[:20]!r} is not a whole number of days from 1 to {MAX_WINDOW_DAYS}")
    win_from = now - timedelta(days=win_days) if has_outside else now
    latest = now + timedelta(days=1)
    loose_ids = {f["id"] for f in S.get("features_without_epic", [])}
    share_n = {}  # ("epic", id) | ("feature", id) | ("outside", None) -> delivered Stories in the window
    delivered = undated = by_last_change = 0
    def tally(key, x):
        nonlocal delivered, undated, by_last_change
        if x.get("state") not in DELIVERED:
            return
        delivered += 1
        basis = "state"
        t = parse_ts_or_none(x.get("state_changed"))
        if t is None or t > latest:
            basis, t = "changed", parse_ts_or_none(x.get("changed"))
        if t is None or t > latest:
            undated += 1
        elif t >= win_from:
            share_n[key] = share_n.get(key, 0) + 1
            by_last_change += basis == "changed"
    for x in parented:
        # A Story share names an Epic or a Feature with no Epic the snapshot
        # lists, or the snapshot is inconsistent: refused, never an untitled row.
        if _int(x.get("epic")):
            if x["epic"] not in epics:
                raise ValueError(f"parented Story {str(x.get('id'))[:12]} delivers into Epic {x['epic']}, which the snapshot does not list")
            tally(("epic", x["epic"]), x)
        elif _int(x.get("feature")):
            if x["feature"] not in loose_ids:
                raise ValueError(f"parented Story {str(x.get('id'))[:12]} delivers into Feature {x['feature']}, which is not a Feature with no Epic")
            tally(("feature", x["feature"]), x)
        else:
            raise ValueError(f"parented Story {str(x.get('id'))[:12]} names no Epic or Feature it delivers into")
    for x in outside:
        tally(("outside", None), x)
    # The window can be computed only when the board's projection reads dates
    # and at least one delivered Story carries one; otherwise it is unknown.
    window_known = board.get("delivery_dates") is not False and not (delivered and undated == delivered)
    if share_n:
        share_n.setdefault(("outside", None), 0)  # beside any Epic row the peer row is shown, even at zero
    share_rows = sorted(share_n.items(), key=lambda kv: (-kv[1], {"epic": 0, "feature": 1, "outside": 2}[kv[0][0]], kv[0][1] or 0))
    share_total = sum(n for _, n in share_rows)
    share_pct = shares([n for _, n in share_rows])
    unlisted = len(epics) + len(loose_ids) - sum(1 for (k, _), _n in share_rows if k != "outside")
    # A share row's label: the narrative's first roadmap label for it that has
    # any text, else its board title only when the board names this component
    # for it (or stamps none: component_own null), else its id alone.
    road_label = {}
    for k in ("shipped", "now", "next", "later"):
        for ref in N["roadmap"][k]:
            for kind in ("epic", "feature"):
                lab = label_text(ref.get("label"))
                if _int(ref.get(kind)) and lab:
                    road_label.setdefault((kind, ref[kind]), lab)
    def own_title(item):
        # component_own is false for another component's item and for an
        # unstamped one on a board that stamps (component_stamped false implies it).
        return item.get("component_own") is not False

    # --- themes: weekly delivery strip (6 weeks, to scale) -------------------
    weeks = 6
    wk0 = now - timedelta(weeks=weeks)
    def weekly(nums):
        bins = [0] * weeks
        for n in nums:
            p = prs.get(n)
            if not p: continue
            t = parse_ts(p["mergedAt"])
            if t < wk0: continue
            i = min(weeks - 1, int((t - wk0).days // 7)); bins[i] += 1
        return bins
    theme_bins = {t["id"]: weekly(t["prs"]) for t in N["themes"]}
    vmax = max([max(b) for b in theme_bins.values()] + [1])
    theme_of_pr = {n: t["id"] for t in N["themes"] for n in t["prs"]}
    loop_hits = {s["id"]: 0 for s in N["loop"]}
    for t in N["themes"]:
        n30 = sum(1 for n in t["prs"] if n in prs and parse_ts(prs[n]["mergedAt"]) >= now - timedelta(days=30))
        for step in t["loop"]:
            loop_hits[step] = loop_hits.get(step, 0) + n30
    unmapped = [p for p in recent if p["number"] not in theme_of_pr]

    figure_values = {
        "unmapped_changes": len(unmapped),
        "failing_open_prs": sum(1 for p in open_prs if p.get("checks") == "failing"),
        "open_prs": len(open_prs),
    }

    # --- links: built from the snapshot's bases, never taken from data --------
    def pr_ref(n, title=None):
        label = f"#{esc(n)}"
        tip = f' title="{esc(BIDI.sub("", str(title)))}"' if title else ""
        if repo_url:
            return f'<a href="{esc(repo_url)}/pull/{esc(n)}"{tip}>{label}</a>'
        return f'<span{tip}>{label}</span>'
    def wi(i):
        if item_base:
            return f'<a class="wi" href="{esc(item_base)}{esc(i)}">{esc(prefix)}{esc(i)}</a>'
        return f'<span class="wi">{esc(prefix)}{esc(i)}</span>'
    themes_by_id = {t["id"]: t for t in N["themes"]}
    theme_idx = {t["id"]: i % 6 for i, t in enumerate(N["themes"])}
    def theme_chip(tid):
        t = themes_by_id.get(tid)
        return f'<span class="chip t-{esc(tid)}">{esc(t["name"])}</span>' if t else ""

    batches = S["batches"]

    # A Story's PRs: the numbers its own comments recorded for this batch, or a
    # head branch the drain names for it. Never a title match.
    def item_prs(item):
        nums = set(n for n in item.get("prs", []) if _int(n))
        opened = [p for p in open_prs if p.get("number") in nums or drain_branch(item, p.get("headRefName"))]
        landed = [p for p in S["merged_prs"] if p.get("number") in nums or drain_branch(item, p.get("headRefName"))]
        return opened, landed

    def batch_age(b):
        last = b.get("last")
        return now - (parse_ts(last) if last else batch_date(b))

    current = None
    if batches:
        b0 = batches[0]
        claimed = [i for i in b0["items"] if i["outcome"] == "claimed"]
        if claimed and (batch_age(b0) <= timedelta(days=CURRENT_DAYS) or any(item_prs(i)[0] for i in claimed)):
            current = b0
    finished = [b for b in batches if b is not current]

    def stepper(item):
        opened, landed = item_prs(item)
        op = opened[0] if opened else None
        checks = op["checks"] if op else None
        if landed:
            steps = [("Claimed", "done"), ("PR open", "done"), ("Landed", "done")]
        else:
            steps = [
                ("Claimed", "done"),
                ("PR open", "done" if op else "now"),
                ("CI", {"passing": "done", "failing": "bad", "pending": "now", "none": "now"}.get(checks, "todo")),
                ("Landed", "todo"),
            ]
        lis = "".join(f'<li class="st-{s}"><span class="dot"></span>{esc(n)}</li>' for n, s in steps)
        shown = landed or opened
        link = (" &middot; PR " + " ".join(pr_ref(p["number"]) for p in shown)) if shown else ""
        ci = f' &middot; CI {esc(checks)}' if checks and not landed else ""
        return f'<ol class="stepper" aria-label="Delivery steps">{lis}</ol><p class="small muted">{wi(item["id"])}{link}{ci}</p>'

    # --- HTML ---------------------------------------------------------------
    o = []
    w = o.append
    w(f"""<title>{esc(N["project"]["name"])} Status</title>
<meta name="claude:viewport-fit-sides" content="cover">
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Bricolage+Grotesque:opsz,wght@12..96,500;12..96,700&family=Source+Sans+3:wght@400;600&family=JetBrains+Mono:wght@400;600&display=swap">
<style>
/* Layout: a single readable column; summary first (intro, numbers, current batch), then detail (batches, themes, roadmap). */
:root {{
  --bg:#f5f7f8; --panel:#ffffff; --fg:#14202b; --muted:#5a6772; --line:#dbe1e6;
  --accent:#0d6b70; --accent-soft:#e2f1f1; --ok:#2e7a4d; --warn:#a86a12; --bad:#b03a3a; --todo:#c2cad1;
  --t-0:#0d6b70; --t-1:#5b4fb0; --t-2:#a8571b; --t-3:#2e7a4d; --t-4:#9c3d76; --t-5:#6b6f1a;
  --display:"Bricolage Grotesque", "Avenir Next", system-ui, sans-serif;
  --body:"Source Sans 3", "Segoe UI", system-ui, sans-serif;
  --mono:"JetBrains Mono", ui-monospace, Menlo, monospace;
}}
@media (prefers-color-scheme: dark) {{ :root:not([data-theme="light"]) {{
  --bg:#0f1519; --panel:#161e24; --fg:#e4eaee; --muted:#9aa7b1; --line:#2a353e;
  --accent:#4fb4b9; --accent-soft:#16302f; --ok:#5cb784; --warn:#d9a24a; --bad:#e07373; --todo:#3a4650;
  --t-0:#4fb4b9; --t-1:#9d93e6; --t-2:#e09a5f; --t-3:#5cb784; --t-4:#d98bba; --t-5:#c4c86a; color-scheme:dark; }} }}
:root[data-theme="dark"] {{
  --bg:#0f1519; --panel:#161e24; --fg:#e4eaee; --muted:#9aa7b1; --line:#2a353e;
  --accent:#4fb4b9; --accent-soft:#16302f; --ok:#5cb784; --warn:#d9a24a; --bad:#e07373; --todo:#3a4650;
  --t-0:#4fb4b9; --t-1:#9d93e6; --t-2:#e09a5f; --t-3:#5cb784; --t-4:#d98bba; --t-5:#c4c86a; color-scheme:dark; }}
body {{ background:var(--bg); color:var(--fg); font:16px/1.55 var(--body); }}
.wrap {{ max-width:1040px; margin:0 auto; padding-block:28px 64px; padding-left:max(16px, env(safe-area-inset-left, 0px)); padding-right:max(16px, env(safe-area-inset-right, 0px)); display:grid; gap:44px; }}
h1,h2,h3 {{ font-family:var(--display); text-wrap:balance; margin:0; line-height:1.15; }}
h1 {{ font-size:clamp(30px, 5vw, 44px); font-weight:700; letter-spacing:-0.01em; }}
h2 {{ font-size:24px; font-weight:700; }}
h3 {{ font-size:17px; font-weight:700; }}
p {{ margin:0; max-width:68ch; }}
a {{ color:var(--accent); text-underline-offset:2px; }}
a:focus-visible {{ outline:2px solid var(--accent); outline-offset:2px; }}
.eyebrow {{ font:600 12px/1 var(--mono); letter-spacing:.08em; text-transform:uppercase; color:var(--muted); }}
.muted {{ color:var(--muted); }} .small {{ font-size:14px; }}
.mono {{ font-family:var(--mono); font-size:13px; }}
section {{ display:grid; gap:16px; min-width:0; }}
.head {{ display:grid; gap:12px; }}
.meta {{ display:flex; flex-wrap:wrap; gap:8px 18px; font:13px var(--mono); color:var(--muted); }}
.lede {{ font-size:19px; }}
.principles {{ display:grid; grid-template-columns:repeat(auto-fit, minmax(230px, 1fr)); gap:14px 24px; }}
.principles div {{ border-top:2px solid var(--accent); padding-top:10px; display:grid; gap:4px; }}
.principles b {{ font-family:var(--display); font-size:16px; }}
.principles span {{ font-size:15px; color:var(--muted); }}
.kpis {{ display:grid; grid-template-columns:repeat(auto-fit, minmax(150px, 1fr)); gap:12px; }}
.kpi {{ background:var(--panel); border:1px solid var(--line); border-radius:6px; padding:14px 16px; display:grid; gap:2px; }}
.kpi .n {{ font:700 30px/1.1 var(--display); font-variant-numeric:tabular-nums; }}
.kpi .l {{ font-size:13px; color:var(--muted); }}
.loop {{ display:flex; flex-wrap:wrap; gap:8px; align-items:stretch; }}
.step {{ flex:1 1 120px; background:var(--panel); border:1px solid var(--line); border-radius:6px; padding:10px 12px; display:grid; gap:4px; align-content:start; min-width:0; }}
.step b {{ font-family:var(--display); font-size:15px; }}
.step span {{ font-size:13px; color:var(--muted); }}
.heat {{ display:flex; gap:3px; flex-wrap:wrap; min-height:8px; }}
.heat i {{ width:8px; height:8px; border-radius:2px; background:var(--accent); display:block; }}
.card {{ background:var(--panel); border:1px solid var(--line); border-radius:8px; padding:18px 20px; display:grid; gap:12px; min-width:0; }}
.current {{ border-left:4px solid var(--accent); }}
.stepper {{ list-style:none; margin:0; padding:0; display:flex; flex-wrap:wrap; gap:6px 0; }}
.stepper li {{ display:flex; align-items:center; gap:6px; font-size:13px; padding-right:14px; position:relative; color:var(--muted); }}
.stepper .dot {{ width:12px; height:12px; border-radius:50%; border:2px solid var(--todo); background:var(--panel); flex:none; }}
.stepper .st-done {{ color:var(--fg); }} .stepper .st-done .dot {{ background:var(--ok); border-color:var(--ok); }}
.stepper .st-now {{ color:var(--fg); font-weight:600; }} .stepper .st-now .dot {{ border-color:var(--warn); background:var(--warn); box-shadow:0 0 0 3px color-mix(in srgb, var(--warn) 25%, transparent); }}
.stepper .st-bad .dot {{ background:var(--bad); border-color:var(--bad); }}
.tablebox {{ overflow-x:auto; border:1px solid var(--line); border-radius:8px; background:var(--panel); }}
table {{ border-collapse:collapse; width:100%; font-size:15px; }}
th, td {{ text-align:left; padding:10px 14px; border-bottom:1px solid var(--line); vertical-align:top; }}
th {{ font:600 12px var(--mono); letter-spacing:.06em; text-transform:uppercase; color:var(--muted); white-space:nowrap; }}
tr:last-child td {{ border-bottom:0; }}
td.when {{ white-space:nowrap; font:13px var(--mono); color:var(--muted); font-variant-numeric:tabular-nums; }}
.pill {{ display:inline-block; font:600 12px/1 var(--mono); padding:4px 8px; border-radius:999px; white-space:nowrap; }}
.p-delivered {{ background:color-mix(in srgb, var(--ok) 16%, transparent); color:var(--ok); }}
.p-claimed {{ background:color-mix(in srgb, var(--warn) 18%, transparent); color:var(--warn); }}
.p-unfinished {{ background:color-mix(in srgb, var(--muted) 18%, transparent); color:var(--muted); }}
.p-rejected, .p-blocked {{ background:color-mix(in srgb, var(--bad) 16%, transparent); color:var(--bad); }}
.chip {{ display:inline-block; font-size:12px; padding:2px 8px; border-radius:4px; border:1px solid currentColor; white-space:nowrap; }}
{"".join(f".t-{t['id']} {{ color:var(--t-{theme_idx[t['id']]}); }} .bar-{t['id']} {{ fill:var(--t-{theme_idx[t['id']]}); }}" for t in N["themes"])}
.themes {{ display:grid; grid-template-columns:repeat(auto-fit, minmax(300px, 1fr)); gap:14px; }}
.theme {{ border-top:4px solid currentColor; }}
.theme h3 {{ color:var(--fg); }}
.theme p {{ font-size:15px; color:var(--muted); }}
.theme .prs {{ font:13px var(--mono); display:flex; flex-wrap:wrap; gap:4px 10px; }}
.theme svg text {{ fill:var(--muted); font:11px var(--mono); }}
.roadbox {{ overflow-x:auto; border:1px solid var(--line); border-radius:8px; background:var(--panel); padding:12px; }}
.roadbox svg {{ display:block; min-width:760px; width:100%; height:auto; }}
.roadbox text {{ font-family:var(--body); fill:var(--fg); }}
.roadbox .lane {{ fill:var(--muted); font:600 12px var(--mono); letter-spacing:.08em; }}
.roadbox .sub {{ fill:var(--muted); font-size:12px; }}
.share {{ display:grid; gap:8px; background:var(--panel); border:1px solid var(--line); border-radius:8px; padding:14px 16px; }}
.share .row {{ display:grid; grid-template-columns:minmax(0, 2fr) minmax(0, 3fr) auto; gap:12px; align-items:center; font-size:15px; }}
.share .lbl {{ min-width:0; display:flex; align-items:baseline; gap:.35em; white-space:nowrap; }}
.share .lbl > * {{ flex:none; }}
.share .lbl > bdi {{ flex:0 1 auto; min-width:0; overflow:hidden; text-overflow:ellipsis; }}
.share .bar {{ height:10px; border-radius:5px; background:color-mix(in srgb, var(--todo) 45%, transparent); overflow:hidden; }}
.share .bar i {{ display:block; height:100%; border-radius:5px; background:var(--accent); }}
.share .v {{ font:13px var(--mono); color:var(--muted); font-variant-numeric:tabular-nums; white-space:nowrap; }}
.attn {{ display:grid; gap:10px; }}
.attn > div {{ display:grid; grid-template-columns:4px 1fr; gap:14px; background:var(--panel); border:1px solid var(--line); border-radius:6px; padding:12px 14px 12px 0; }}
.attn > div::before {{ content:""; border-radius:0 3px 3px 0; background:var(--warn); }}
.attn > div.info::before {{ background:var(--accent); }}
.attn > div > div {{ min-width:0; }}
.attn p {{ font-size:15px; color:var(--muted); }}
.attn b {{ display:block; font-size:16px; }}
footer {{ font-size:13px; color:var(--muted); border-top:1px solid var(--line); padding-top:16px; display:grid; gap:6px; }}
@media (prefers-reduced-motion: no-preference) {{ .stepper .st-now .dot {{ animation:pulse 2s ease-in-out infinite; }} @keyframes pulse {{ 50% {{ box-shadow:0 0 0 6px color-mix(in srgb, var(--warn) 10%, transparent); }} }} }}
</style>
<div class="wrap">
""")
    P = N["project"]
    sha = S.get("main_sha")
    if sha and repo_url:
        sha_ref = f'<a href="{esc(repo_url)}/commit/{esc(sha)}">{esc(sha)}</a>'
    else:
        sha_ref = esc(sha or "unknown")
    comp_meta = f"<span>board component: {board_text(board['component'])}</span>" if board.get("component") else ""
    w(f"""<header class="head">
  <span class="eyebrow">Delivery status &middot; {esc(fmt_day(now))}</span>
  <h1>{esc(P['name'])}</h1>
  <p class="lede">{esc(P['tagline'])}.</p>
  <div class="meta"><span>{esc(S.get('default_branch') or 'main')} @ {sha_ref}</span>{comp_meta}<span>generated {esc(S['generated_at'])}</span></div>
</header>
<section aria-labelledby="about">
  <h2 id="about">What it is</h2>
  <p>{esc(P['what'])}</p>
  <p><b>Purpose.</b> {esc(P['purpose'])}</p>
  <div class="principles">{"".join(f"<div><b>{esc(x['name'])}</b><span>{esc(x['text'])}</span></div>" for x in P['principles'])}</div>
</section>
""")
    inv = S["inventory"]
    branch = esc(S.get("default_branch") or "main")
    na = "n/a"
    kpis = [
        (len(recent) if prs_read else na, f"changes landed on {branch}, last 30 days"),
        (len(open_prs) if prs_read else na, "changes in flight (open PRs)"),
        (len(active_epics), f"active roadmap Epics ({len(closed_epics)} closed)"),
    ]
    if inv.get("test_suites"):
        kpis.append((inv["test_suites"], "test suites in the verification bar"))
    if inv.get("agents") or inv.get("skills") or inv.get("hooks"):
        kpis.append((f"{inv['agents']} / {inv['skills']} / {inv['hooks']}", "agents / skills / hooks shipped"))
    tiles = "".join(f'<div class="kpi"><span class="n">{esc(n)}</span><span class="l">{l}</span></div>' for n, l in kpis)
    fnote = f'<p class="small muted">{esc(forge["note"])}.</p>' if forge.get("note") else ""
    trunc = forge.get("truncated") or {}
    cut = [k for k in ("merged", "open") if trunc.get(k) is True]
    if cut:
        fnote += (f'<p class="small muted"><b>Incomplete:</b> the forge had more {" and ".join(cut)} pull requests '
                  'than were asked for (or may have had), so the pull-request counts are lower bounds.</p>')
    w(f"""<section aria-labelledby="glance">
  <h2 id="glance">At a glance</h2>
  <div class="kpis">{tiles}</div>{fnote}
</section>
""")
    # the loop, with where the last 30 days of work landed
    w('<section aria-labelledby="loop"><h2 id="loop">How work flows, and where recent work landed</h2>'
      '<p class="muted small">Each square is one change in the last 30 days that strengthened that stage of the loop.</p><div class="loop">')
    for s in N["loop"]:
        hits = loop_hits.get(s["id"], 0)
        w(f'<div class="step"><b>{esc(s["label"])}</b><span>{esc(s["text"])}</span><div class="heat" title="{esc(hits)} changes">{"<i></i>" * hits}</div></div>')
    w("</div></section>")

    # current batch
    w('<section aria-labelledby="now"><h2 id="now">Current batch</h2>')
    if current:
        note = N["batch_notes"].get(current["batch"], {})
        w(f'<p class="eyebrow">Started {esc(fmt_day(batch_date(current)))} &middot; <span class="mono">{esc(current["batch"])}</span></p>')
        if note:
            w(f'<p><b>{esc(note.get("summary", ""))}</b> <span class="muted">{esc(note.get("why", ""))}</span> {theme_chip(note.get("theme"))}</p>')
        for it in current["items"]:
            # Only a still-claimed item is in progress; one that reported an
            # outcome shows it, with the same pill as Recent batches.
            if it["outcome"] == "claimed":
                body = stepper(it)
            else:
                links = (" &middot; PR " + " ".join(pr_ref(n) for n in it["prs"])) if it["prs"] else ""
                body = (f'<p><span class="pill p-{esc(it["outcome"])}">{esc(it["outcome"])}</span></p>'
                        f'<p class="small muted">{wi(it["id"])}{links}</p>')
            w(f'<div class="card current"><h3>{board_text(it["title"] or "")}</h3>{body}</div>')
    else:
        w('<p class="muted">No batch is in flight.</p>')
    w("</section>")

    # recent batches
    w(f'<section aria-labelledby="batches"><h2 id="batches">Recent batches</h2>'
      f'<p class="muted small">The last {len(finished)} finished batches recorded on the board, newest first. A batch is one approved run of the delivery loop; an item marked unfinished was claimed and never reported an outcome.</p>'
      '<div class="tablebox"><table><thead><tr><th>Started</th><th>What changed</th><th>Area</th><th>Outcome</th><th>Change</th></tr></thead><tbody>')
    for b in finished:
        note = N["batch_notes"].get(b["batch"], {})
        for it in b["items"]:
            links = " ".join(pr_ref(n) for n in it["prs"]) or "&mdash;"
            outcome = "unfinished" if it["outcome"] == "claimed" else it["outcome"]
            w(f'<tr><td class="when">{esc(batch_date(b).strftime("%d %b"))}</td>'
              f'<td>{esc(note["summary"]) if "summary" in note else board_text(it["title"] or "")}<div class="small muted">{wi(it["id"])} &middot; {esc(note.get("why", ""))}</div></td>'
              f'<td>{theme_chip(note.get("theme"))}</td><td><span class="pill p-{esc(outcome)}">{esc(outcome)}</span></td><td class="mono">{links}</td></tr>')
    E = N.get("earlier")
    if E:
        w(f'<tr><td class="when">earlier</td><td colspan="4"><b>{esc(E["label"])}.</b> <span class="muted">{esc(E["text"])}</span></td></tr>')
    w("</tbody></table></div></section>")

    # themes
    w('<section aria-labelledby="themes"><h2 id="themes">What the batches add up to</h2>'
      f'<p class="muted">Individual batches are small. Grouped by the part of the architecture they strengthen, the last {weeks} weeks look like this. Bars show changes landed per week.</p><div class="themes">')
    bw, bh, gap = 26, 34, 6
    for t in N["themes"]:
        bins = theme_bins[t["id"]]
        svg = [f'<svg viewBox="0 0 {weeks*(bw+gap)} {bh+16}" width="{weeks*(bw+gap)}" height="{bh+16}" role="img" aria-label="Changes per week, oldest to newest: {", ".join(map(str, bins))}">']
        for i, v in enumerate(bins):
            h = round(bh * v / vmax) if v else 0
            svg.append(f'<rect x="{i*(bw+gap)}" y="{bh-h}" width="{bw}" height="{max(h,1)}" rx="2" class="bar-{t["id"]}" opacity="{1 if v else .25}"></rect>')
            if v: svg.append(f'<text x="{i*(bw+gap)+bw/2}" y="{bh+13}" text-anchor="middle">{esc(v)}</text>')
        svg.append("</svg>")
        plist = " ".join(pr_ref(n, prs[n]["title"]) for n in t["prs"] if n in prs)
        w(f'<div class="card theme t-{t["id"]}"><h3>{esc(t["name"])}</h3><p>{esc(t["summary"])}</p>{"".join(svg)}<div class="prs">{plist}</div></div>')
    w("</div>")
    if unmapped:
        w(f'<p class="small muted">Not yet mapped to a theme: {" ".join(pr_ref(p["number"], p["title"]) for p in unmapped)}.</p>')
    w("</section>")

    # roadmap svg
    lanes = [("shipped", "SHIPPED"), ("now", "NOW"), ("next", "NEXT"), ("later", "LATER")]
    W, colw, top, rowh = 1000, 250, 46, 92
    rows = max(len(N["roadmap"][k]) for k, _ in lanes)
    H = top + rows * rowh + 10 + (rowh if has_outside else 0)
    r = [f'<svg viewBox="0 0 {W} {H}" role="img" aria-label="Roadmap from shipped to later">']
    r.append(f'<line x1="10" y1="{top-14}" x2="{W-10}" y2="{top-14}" stroke="var(--line)" stroke-width="2"></line>')
    # What the cards leave out, or cannot tell, said once beside the roadmap.
    others_shown = others_known = False
    others_unknown = {}  # the ids, in card order
    r.append(f'<polygon points="{W-10},{top-19} {W},{top-14} {W-10},{top-9}" fill="var(--line)"></polygon>')
    for ci, (k, lab) in enumerate(lanes):
        x = 10 + ci * colw
        r.append(f'<text class="lane" x="{x}" y="{top-24}">{lab}</text>')
        for ri, ref in enumerate(N["roadmap"][k]):
            y = top + ri * rowh
            item, d, t, closed_n, cut_n, others = progress(ref)
            others_shown |= bool(others)
            others_known |= others is not None
            if item is not None and others is None:
                others_unknown[item["id"]] = True
            done_lane = k == "shipped"
            stroke = "var(--ok)" if done_lane else ("var(--accent)" if k == "now" else "var(--line)")
            r.append(f'<rect x="{x}" y="{y}" width="{colw-20}" height="{rowh-14}" rx="6" fill="var(--panel)" stroke="{stroke}" stroke-width="{2 if k=="now" else 1.2}"></rect>')
            rid = ref.get("epic") if ref.get("epic") is not None else ref.get("feature")
            label = ref["label"]; idtxt = f'{prefix}{rid}' if rid is not None else ""
            r.append(f'<text x="{x+12}" y="{y+22}" font-size="15" font-weight="700">{esc(label[:30])}</text>')
            sub = ref.get("when") or ref.get("text", "")
            r.append(f'<text class="sub" x="{x+12}" y="{y+40}">{esc(sub[:38])}</text>')
            if t:
                bwid = colw - 44; fill = round(bwid * d / t)
                r.append(f'<rect x="{x+12}" y="{y+52}" width="{bwid}" height="7" rx="3.5" fill="var(--todo)" opacity=".45"></rect>')
                r.append(f'<rect x="{x+12}" y="{y+52}" width="{max(fill,0)}" height="7" rx="3.5" fill="var(--ok)"></rect>')
                r.append(f'<text class="sub" x="{x+12}" y="{y+74}">{esc(d)} of {esc(t)} stories done{f", +{esc(others)} other" if others else ""} &middot; {esc(idtxt)}</text>')
            elif rid is None:
                r.append(f'<text class="sub" x="{x+12}" y="{y+62}">no board item named</text>')
            else:
                said = (no_bar_text(item, k, closed_n, cut_n, others) if item is not None
                        else f'{"Epic" if ref.get("epic") is not None else "Feature"} not on this page')
                r.append(f'<text class="sub" x="{x+12}" y="{y+62}">{said} &middot; {esc(idtxt)}</text>')
    if has_outside:
        # Work outside the Epics: a peer row of the roadmap, the same progress
        # bar as an Epic, and a neutral frame (Stories with no parent are a
        # normal state, not a warning).
        y = top + rows * rowh
        ow = W - 20
        r.append(f'<g id="outside-row"><rect x="10" y="{y}" width="{ow}" height="{rowh-14}" rx="6" fill="var(--panel)" stroke="var(--line)" stroke-width="1.2"></rect>')
        r.append(f'<text x="22" y="{y+22}" font-size="15" font-weight="700">Outside the Epics</text>')
        r.append(f'<text class="sub" x="22" y="{y+40}">Stories with no parent Epic or Feature on this page</text>')
        bwid = ow - 24; fill = round(bwid * out_done / out_total) if out_total else 0
        r.append(f'<rect x="22" y="{y+52}" width="{bwid}" height="7" rx="3.5" fill="var(--todo)" opacity=".45"></rect>')
        r.append(f'<rect x="22" y="{y+52}" width="{fill}" height="7" rx="3.5" fill="var(--ok)"></rect>')
        parts = [f'{esc(out_n["open"])} open', f'{esc(out_n["in progress"])} in progress', f'{esc(out_n["delivered"])} delivered']
        if out_n["closed"]:
            parts.append(f'{esc(out_n["closed"])} closed')
        if out_n["undelivered"]:
            parts.append(f'{esc(out_n["undelivered"])} closed without delivery')
        if out_n["other"]:
            parts.append(f'{esc(out_n["other"])} in a state the process profile does not name (not counted)')
        r.append(f'<text class="sub" x="22" y="{y+74}">{esc(out_done)} of {esc(out_total)} stories done &middot; {" &middot; ".join(parts)}</text></g>')
    r.append("</svg>")
    w('<section aria-labelledby="roadmap"><h2 id="roadmap">Roadmap</h2>'
      '<p class="muted">Progress counts this project\'s Stories under each Epic or Feature on the board. An item not broken into stories yet has none there.'
      + (' Work outside the Epics (Stories with no parent on this page: fixes, upkeep, retrospective follow-ups) is delivered beside them, in its own row.' if has_outside else '')
      + '</p>'
      + (f'<p class="small muted" id="unstamped-note">{esc(len(unstamped))} board '
         + ("item (an Epic or Feature) carries" if len(unstamped) == 1 else "items (Epics and Features) carry")
         + ' no component; '
         + ("it is" if len(unstamped) == 1 else "they are") + " included as this project's.</p>"
         if unstamped else "")
      + (f'<p class="small muted" id="left-other-note">{esc(plural(left_other, "Story carries", "Stories carry"))} '
         + 'no component on the board and ' + ("sits" if left_other == 1 else "sit")
         + " only under another component's Epics or Features; " + ("it is" if left_other == 1 else "they are")
         + " left to that component, not counted in the work outside the Epics, its kinds or where delivery went.</p>"
         if has_outside and left_other else "")
      + ('<p class="small muted" id="others-note">Stories of another component also sit under some of these items. They are not in any '
         'figure here: a count marked "other", or "not this project\'s", is how many. A full bar there does not mean the whole item is done.</p>'
         if others_shown else "")
      + ('<p class="small muted" id="others-unknown-note">'
         + (f'For some of these items ({", ".join(wi(i) for i in others_unknown)}) the data for this page does not say whether '
            'Stories of another component also sit under them, so a figure there may not cover the whole item.</p>'
            if others_known else
            'The data for this page does not say whether Stories of another component '
            'also sit under these items, so a figure here may not cover the whole item.</p>')
         if others_unknown else "")
      + (f'<p class="small muted" id="closed-note">{esc(road_closed)} of this project\'s Stories under the Epics and Features '
         + ("was" if road_closed == 1 else "were") + " closed"
         + ("" if not road_cut else " without delivery" if road_cut == road_closed else f" ({esc(road_cut)} of them without delivery)") + ", and "
         + ("is" if road_closed == 1 else "are") + " not counted in their progress.</p>"
         if road_closed else "")
      + f'<div class="roadbox">{"".join(r)}</div>'
      '<ul class="small muted" style="margin:0;padding-left:18px;display:grid;gap:4px">'
      + "".join(f'<li><b style="color:var(--fg)">{esc(x["label"])}</b>: {esc(x.get("text",""))}</li>' for k in ("now", "next", "later") for x in N["roadmap"][k])
      + "</ul></section>")

    # where delivery went, and the outside work by kind
    if has_outside:
        dnames = " or ".join(board_text(s) for s in sorted(DELIVERED)) or "a delivered state"
        span = ("week" if win_days == 7 else plural(win_days // 7, "week", "weeks")) if win_days % 7 == 0 \
            else ("day" if win_days == 1 else plural(win_days, "day", "days"))
        w('<section aria-labelledby="delivery"><h2 id="delivery">Where delivery went</h2>'
          f'<p class="muted">This project\'s Stories delivered ({dnames}) in the last {esc(span)}, by the Epic they deliver into, '
          'with the work outside the Epics as a peer. A Story is placed in the window by the date it entered its '
          'current state on the board.'
          + (' That is its latest state change, not its first delivery: a Story that moved from one delivered '
             'state to another in the window counts in it even when it was first delivered earlier.'
             if len(DELIVERED) > 1 else '')
          + '</p>')
        if not window_known:
            w(f'<p class="muted" id="delivery-total">Where delivery went in the window cannot be computed: the board '
              f'({esc(platform)}) gives no date for '
              + ("its delivered Stories" if delivered else "its Stories")
              + (f' ({esc(plural(delivered, "Story is", "Stories are"))} delivered in all, when is not known)' if delivered else '')
              + '.</p>')
        elif share_rows:
            rows_html = []
            for ((kind, rid), n), pct in zip(share_rows, share_pct):
                # Only the name (the <bdi> label text) is cut with an ellipsis
                # (the .share .lbl rules): the "(Feature, no Epic here)" tag and the
                # id beside it are flex items that never shrink.
                if kind == "outside":
                    lbl = "<b>Outside the Epics</b>"
                else:
                    item = epics[rid] if kind == "epic" else feats[rid]
                    name = road_label.get((kind, rid)) or (label_text(item.get("title")) if own_title(item) else None)
                    lbl = board_text(name, 60) if name else f'<span class="muted">{"Epic" if kind == "epic" else "Feature"}</span>'
                    if kind == "feature":
                        lbl += ' <span class="muted small">(Feature, no Epic here)</span>'
                    lbl += f" {wi(rid)}"
                rows_html.append(f'<div class="row" role="listitem" data-share="{esc(kind)}"><span class="lbl">{lbl}</span>'
                                 f'<span class="bar" aria-hidden="true"><i style="width:{pct}%"></i></span>'
                                 f'<span class="v">{esc(n)} &middot; {esc(pct)}%</span></div>')
            w(f'<div class="share" id="delivery-share" role="list" aria-label="Share of delivered Stories">{"".join(rows_html)}</div>'
              f'<p class="small muted" id="delivery-total">{esc(plural(share_total, "Story", "Stories"))} delivered in the window in all.</p>')
            if unlisted:
                w(f'<p class="small muted" id="delivery-unlisted">{esc(plural(unlisted, "Epic or Feature", "Epics and Features"))} '
                  + ("with none of these Stories delivered in the window is" if unlisted == 1 else "with none of these Stories delivered in the window are")
                  + ' not listed.</p>')
        elif undated:
            w('<p class="muted" id="delivery-total">No Story of this project with a known date was delivered in the window.</p>')
        else:
            w('<p class="muted" id="delivery-total">No Story of this project was delivered in the window.</p>')
        if window_known and by_last_change:
            w(f'<p class="small muted" id="delivery-basis">{esc(plural(by_last_change, "Story", "Stories"))} in the window '
              + ("is" if by_last_change == 1 else "are")
              + ' placed by the date ' + ("it" if by_last_change == 1 else "they")
              + ' last changed instead: the board gives no state-change date for '
              + ("it" if by_last_change == 1 else "them") + ', and any later edit moves that date.</p>')
        if window_known and undated:
            w(f'<p class="small muted" id="delivery-undated">{esc(undated)} delivered '
              + ("Story carries" if undated == 1 else "Stories carry")
              + ' no usable date on the board (none, or one after this page was generated), so '
              + ("it is" if undated == 1 else "they are") + ' not placed in the window.</p>')
        trs = "".join(f'<tr data-kind="{esc(k)}"><td class="mono">{esc(k)}</td><td>{esc(d)}</td>'
                      f'<td class="mono">{esc(kind_n[k][0])}</td><td class="mono">{esc(kind_n[k][1])}</td></tr>'
                      for k, d in KINDS)
        w('<h3 id="kinds">Work outside the Epics, by kind</h3>'
          '<p class="muted small">Every Story with no parent Epic or Feature on this page, whatever its state, by the conventional '
          'prefix of its title. These counts are all time, not only the window above.</p>'
          '<div class="tablebox"><table id="outside-kinds"><thead><tr><th>Kind</th><th>What it is</th>'
          '<th>Stories (all states)</th><th>Delivered (all time)</th></tr></thead>'
          f'<tbody>{trs}</tbody></table></div></section>')

    # attention
    w('<section aria-labelledby="attn"><h2 id="attn">Needs attention</h2><div class="attn">')
    for a in N["attention"]:
        fig = a.get("figure")
        figtxt = ""
        if fig in RETIRED_FIGURES:
            pass  # named on stderr above; the item stays, without the figure
        elif fig in FIGURES:
            figtxt = f' <span class="mono">({esc(figure_values[fig])} {esc(FIGURES[fig])})</span>'
        elif fig is not None:
            print(f"render.py: unknown attention figure {str(fig)[:40]!r} ignored (known: {', '.join(sorted(FIGURES))})", file=sys.stderr)
        w(f'<div class="{esc(a["level"])}"><div><b>{esc(a["title"])}{figtxt}</b><p>{esc(a["text"])}</p></div></div>')
    w("</div></section>")

    src_comp = f", component {board_text(board['component'])}" if board.get("component") else ""
    src_prs = f"merged and open pull requests from the forge ({esc(forge_platform)})" if prs_read else "no pull-request data"
    w(f"""<footer><span>Built by the <span class="mono">/external-status</span> skill from the board ({esc(platform)}{src_comp}), {src_prs}, and the repository at {branch} @ {esc(sha or "unknown")}.</span>
<span>Numbers are computed from that data at generation time; summaries and theme groupings are written by the agent that ran the skill.</span></footer>
</div>""")
    with open(out_p, "w", encoding="utf-8") as fh:
        fh.write("".join(o))


if __name__ == "__main__":
    args = sys.argv[1:]
    strict = bool(args) and args[0] == "--strict"
    if strict:
        args = args[1:]
    if len(args) != 3:
        print("usage: render.py [--strict] <snapshot.json> <narrative.json> <out.html>", file=sys.stderr)
        sys.exit(64)
    try:
        main(*args, strict)
    except (KeyError, TypeError, ValueError, OverflowError) as e:
        refuse(f"the snapshot or narrative does not have the expected shape ({type(e).__name__}: {str(e)[:80]})")
