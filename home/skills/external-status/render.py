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
field (a count, a date, a duration) is named on stderr, and with --strict the
page is refused (exit 65, nothing written). Ids are not figures: "AB#12",
"#12", and digits inside a word ("v2", "R0") pass.

The page is self-contained HTML (Google Fonts only), theme-aware, and safe:
every string from either input is HTML-escaped and never decoded first, so
board text such as "<script>" or "&amp;" shows as the characters it is. No URL
is taken from data: links are built from the snapshot's repo_url and
item_url_base, and where those are null (a mock board, a forge that is not
GitHub) ids render as plain text.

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
# A digit run that is not part of an id ("#12", "AB#12") or of a word ("v2").
FIGURE = re.compile(r"(?<![\w#])\d+(?:[.,:]\d+)*(?!\w)")
# Narrative keys whose values are references, not prose.
REF_KEYS = {"id", "theme", "level", "loop", "prs", "epic", "feature", "figure"}
FIGURES = {
    "unparented_open_stories": "open Stories outside any Epic or Feature",
    "unmapped_changes": "recent changes not mapped to a theme",
    "failing_open_prs": "open changes with failing checks",
    "open_prs": "open changes",
}


def esc(s):
    return html.escape(str(s if s is not None else ""), quote=True)


def parse_ts(s):
    return datetime.fromisoformat(str(s).replace("Z", "+00:00"))


def batch_date(b):
    return datetime.strptime(b["started"], "%Y%m%dT%H%M%SZ").replace(tzinfo=timezone.utc)


def fmt_day(d):
    return f"{d.day} {d.strftime('%b %Y')}"


def figures_in(node, path=""):
    """Yield (path, text) for every narrative text field holding a figure."""
    if isinstance(node, dict):
        for k, v in node.items():
            if k in REF_KEYS:
                continue
            yield from figures_in(v, f"{path}.{k}" if path else k)
    elif isinstance(node, list):
        for i, v in enumerate(node):
            yield from figures_in(v, f"{path}[{i}]")
    elif isinstance(node, str) and FIGURE.search(node):
        yield path, node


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

    now = parse_ts(S["generated_at"])
    board = S.get("board") or {}
    forge = S.get("forge") or {}
    repo_url = forge.get("repo_url")
    item_base = board.get("item_url_base")
    platform = board.get("platform") or "unknown"
    prefix = "AB#" if platform == "azuredevops" else "#"
    prs_read = forge.get("platform") == "github"
    DONE = set(S.get("done_states") or [])

    prs = {p["number"]: p for p in S["merged_prs"]}
    open_prs = S.get("open_prs", [])
    recent = [p for p in S["merged_prs"] if parse_ts(p["mergedAt"]) >= now - timedelta(days=30)]

    # --- epics and progress -------------------------------------------------
    def feat_counts(f):
        st = f.get("stories", {}) or {}
        total = sum(st.values()); done = sum(v for k, v in st.items() if k in DONE)
        return done, total
    epics = {e["id"]: e for e in S["epics"]}
    feats = {f["id"]: f for e in S["epics"] for f in e["features"]}
    feats.update({f["id"]: f for f in S.get("features_without_epic", [])})
    def progress(ref):
        if ref.get("epic") is not None:
            if ref["epic"] not in epics:
                return None, None, None, False
            d = t = 0
            for f in epics[ref["epic"]]["features"]:
                a, b = feat_counts(f); d += a; t += b
            return d, t, epics[ref["epic"]], True
        if ref.get("feature") is not None:
            if ref["feature"] not in feats:
                return None, None, None, False
            a, b = feat_counts(feats[ref["feature"]]); return a, b, feats[ref["feature"]], True
        return None, None, None, True

    closed_epics = [e for e in S["epics"] if e["state"] in DONE]
    active_epics = [e for e in S["epics"] if e["state"] not in DONE]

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
        "unparented_open_stories": sum(v for k, v in (S.get("unparented_stories") or {}).items() if k not in DONE),
        "unmapped_changes": len(unmapped),
        "failing_open_prs": sum(1 for p in open_prs if p.get("checks") == "failing"),
        "open_prs": len(open_prs),
    }

    # --- links: built from the snapshot's bases, never taken from data --------
    def pr_ref(n, title=None):
        label = f"#{esc(n)}"
        tip = f' title="{esc(title)}"' if title else ""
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
    current = next((b for b in batches if any(i["outcome"] == "claimed" for i in b["items"])), None)
    finished = [b for b in batches if b is not current]

    def stepper(item):
        mark = re.compile(re.escape(f"{prefix}{item['id']}") + r"(?!\d)")
        op = next((p for p in open_prs if mark.search(str(p.get("title", "")))), None)
        checks = op["checks"] if op else None
        steps = [
            ("Claimed", "done"),
            ("Built", "done" if op else "now"),
            ("Verified", "done" if op else "todo"),
            ("Reviewed", "done" if op else "todo"),
            ("PR open", "done" if op else "todo"),
            ("CI", {"passing": "done", "failing": "bad", "pending": "now", "none": "now"}.get(checks, "todo")),
            ("Landed", "todo"),
        ]
        lis = "".join(f'<li class="st-{s}"><span class="dot"></span>{esc(n)}</li>' for n, s in steps)
        link = f' &middot; PR {pr_ref(op["number"])}' if op else ""
        ci = f' &middot; CI {esc(checks)}' if checks else ""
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
    comp_meta = f"<span>board component: {esc(board['component'])}</span>" if board.get("component") else ""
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
        for it in current["items"]:
            note = N["batch_notes"].get(current["batch"], {})
            w(f'<div class="card current"><span class="eyebrow">Started {esc(fmt_day(batch_date(current)))} &middot; <span class="mono">{esc(current["batch"])}</span></span>'
              f'<h3>{esc(note.get("summary", it["title"] or ""))}</h3>'
              f'<p class="small muted">{esc(note.get("why", ""))} {theme_chip(note.get("theme"))}</p>{stepper(it)}</div>')
    else:
        w('<p class="muted">No batch is in flight.</p>')
    w("</section>")

    # recent batches
    w(f'<section aria-labelledby="batches"><h2 id="batches">Recent batches</h2>'
      f'<p class="muted small">The last {len(finished)} finished batches recorded on the board, newest first. A batch is one approved run of the delivery loop.</p>'
      '<div class="tablebox"><table><thead><tr><th>Started</th><th>What changed</th><th>Area</th><th>Outcome</th><th>Change</th></tr></thead><tbody>')
    for b in finished:
        note = N["batch_notes"].get(b["batch"], {})
        for it in b["items"]:
            links = " ".join(pr_ref(n) for n in it["prs"]) or "&mdash;"
            w(f'<tr><td class="when">{esc(batch_date(b).strftime("%d %b"))}</td>'
              f'<td>{esc(note.get("summary", it["title"] or ""))}<div class="small muted">{wi(it["id"])} &middot; {esc(note.get("why", ""))}</div></td>'
              f'<td>{theme_chip(note.get("theme"))}</td><td><span class="pill p-{esc(it["outcome"])}">{esc(it["outcome"])}</span></td><td class="mono">{links}</td></tr>')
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
    H = top + rows * rowh + 10
    r = [f'<svg viewBox="0 0 {W} {H}" role="img" aria-label="Roadmap from shipped to later">']
    r.append(f'<line x1="10" y1="{top-14}" x2="{W-10}" y2="{top-14}" stroke="var(--line)" stroke-width="2"></line>')
    r.append(f'<polygon points="{W-10},{top-19} {W},{top-14} {W-10},{top-9}" fill="var(--line)"></polygon>')
    for ci, (k, lab) in enumerate(lanes):
        x = 10 + ci * colw
        r.append(f'<text class="lane" x="{x}" y="{top-24}">{lab}</text>')
        for ri, ref in enumerate(N["roadmap"][k]):
            y = top + ri * rowh
            d, t, obj, found = progress(ref)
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
                r.append(f'<text class="sub" x="{x+12}" y="{y+74}">{esc(d)} of {esc(t)} stories done &middot; {esc(idtxt)}</text>')
            elif not found:
                r.append(f'<text class="sub" x="{x+12}" y="{y+62}">not on the board &middot; {esc(idtxt)}</text>')
            elif done_lane:
                r.append(f'<text class="sub" x="{x+12}" y="{y+62}">&#10003; complete {("&middot; " + esc(idtxt)) if idtxt else ""}</text>')
            else:
                r.append(f'<text class="sub" x="{x+12}" y="{y+62}">not broken into stories yet &middot; {esc(idtxt)}</text>')
    r.append("</svg>")
    w('<section aria-labelledby="roadmap"><h2 id="roadmap">Roadmap</h2>'
      '<p class="muted">Progress counts Stories under each Epic or Feature on the board. Items with no Stories yet are planned but not broken down.</p>'
      f'<div class="roadbox">{"".join(r)}</div>'
      '<ul class="small muted" style="margin:0;padding-left:18px;display:grid;gap:4px">'
      + "".join(f'<li><b style="color:var(--fg)">{esc(x["label"])}</b>: {esc(x.get("text",""))}</li>' for k in ("now", "next", "later") for x in N["roadmap"][k])
      + "</ul></section>")

    # attention
    w('<section aria-labelledby="attn"><h2 id="attn">Needs attention</h2><div class="attn">')
    for a in N["attention"]:
        fig = a.get("figure")
        figtxt = ""
        if fig in FIGURES:
            figtxt = f' <span class="mono">({esc(figure_values[fig])} {esc(FIGURES[fig])})</span>'
        elif fig is not None:
            print(f"render.py: unknown attention figure {str(fig)[:40]!r} ignored (known: {', '.join(sorted(FIGURES))})", file=sys.stderr)
        w(f'<div class="{esc(a["level"])}"><div><b>{esc(a["title"])}{figtxt}</b><p>{esc(a["text"])}</p></div></div>')
    w("</div></section>")

    src_comp = f", component {esc(board['component'])}" if board.get("component") else ""
    src_prs = "merged and open pull requests on GitHub" if prs_read else "no pull-request data"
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
    except (KeyError, TypeError, ValueError) as e:
        refuse(f"the snapshot or narrative does not have the expected shape ({type(e).__name__}: {str(e)[:80]})")
