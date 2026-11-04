# item-section.jq — one named section of a work item, as plain text (drain
# SKILL.md § 1 and § 2c). Item text is attacker-written, so it reaches a shell only
# as the contents of a FILE: the board port writes the item document to one, and
# this filter reads that file — the text never appears in a command line, a
# heredoc or a quoted literal.
#
#   bash "$BOARD" get_item "$id" >"$ITEM"
#   jq -nRrs -f item-section.jq --arg section Approach --arg story '' "$ITEM"
#   jq -nRrs -f item-section.jq --arg section Approach --arg story "STORY-$id" docs/exec-plan.md
#
# Always read raw (-R), whole (-s) and with -n: the filter parses the document
# itself, so an empty or truncated file is an error, never an empty section.
# DEFERRED: AB#834 (R30, R32, SR-29, SR-30, SR-31, SR-32, CR31, CR32, CR33, CR34, CR35, CR36, CR37, CR39, CR40)
#   --arg story ''        the file is the JSON document `get_item` printed. Its
#                         description is .fields["System.Description"]
#                         (azuredevops), .description (mock) or .body (github);
#   --arg story STORY-<id> the file is docs/exec-plan.md (file mode,
#                         templates/exec-plan.md): the `### [<state>] STORY-<id>:`
#                         heading, compared literally, to the next heading of
#                         level 1-3; fences are tracked from the file's first
#                         line, so a heading inside another Story's fence is text.
#
# Which form a description is in — markdown first:
#   1. an ATX heading titled <section> outside a fence (`## Approach`, or
#      `#### Approach` in an exec plan) ⇒ markdown, whatever else the text holds
#      (a body that mentions `<h2>` in prose or a code span stays markdown);
#   2. otherwise, when the description IS HTML — it is Azure DevOps'
#      System.Description (an HTML field), or its first non-blank character opens a
#      tag (`<` then a letter, `/` or `!`), as the port writes `--description-html`
#      (docs/work-item-schema.md: one `<h2>` per section) ⇒ HTML, read from its
#      `<h2>` <section> heading;
#   3. otherwise, a markdown description with no such ATX heading has no section
#      — unless an `<h2>` <section> heading is in it: then the filter cannot tell
#      which form holds the plan, and that is an error (exit 5), never a plan
#      silently dropped.
# Output: the section's text, or NOTHING when the item has no such section or the
# section is blank — the same answer, "no Approach" (an Azure DevOps Bug keeps its
# content in Repro Steps): SKILL.md § 1 shows `root cause: not labelled` and § 2c
# dispatches `none`. A section ends at the next heading of the same or a higher
# level (in HTML, the next `<h1>` or `<h2>`).
#
# Markdown follows CommonMark where it decides what is text: a fence opens with
# three or more backticks or tildes (a backtick fence's info string holds no
# backtick) and closes only with the same character, at least as many, and nothing
# but spaces after; a code span is a backtick run closed by the next run of the
# same length on its line (spans are taken one line at a time). Inside a fence or
# a code span nothing is a heading or a comment. `<!--` elsewhere opens a comment,
# which runs to the next `-->`, across lines; a `<!--` with no `-->` after it is
# literal text, never the rest of the document.
# HTML is normalised: comments dropped (a `<!--` with no `-->` after it is text),
# raw whitespace (LF, CR, TAB) folded to one space as a browser folds it — except
# inside <pre>, whose line breaks and spaces are kept — <br> and every block tag (p,
# div, li, h1-6, tr, pre, blockquote, ul, ol, table) ending a line, td and th
# separating cells with a space, <code> and </code> as a backtick, every other tag
# stripped, entities decoded (named, decimal, hex), each line trimmed, blank runs
# squeezed to one. Then, in both forms, every line-breaking code point left — CR
# (markdown), VT, FF, U+001C-001E, U+0085 NEL, U+2028, U+2029, decoded entities
# included — is a line break, so a "first line" is the first line every later
# reader sees too. Blank lines at either end are dropped.
#
# Errors (jq exit 5, which the caller turns into a STOP): a document larger than
# 256 KiB (262,144 bytes), an empty document, one that is not a JSON object, a
# description that is not text, no such Story block in file mode, the ambiguous
# case above, a --arg probe other than `labels`. An object with none of the three
# description fields reads as an item with no description: no section.
#
# Probe mode (--arg probe labels; drain SKILL.md § 1 and § 2c pass it). Nothing
# changes when a section is placed, blank or not. When NO <section> heading is
# placed, the filter tests the text it renders for a label it cannot place — the
# one parser, so the probe and the extractor agree on what is text:
#   - HTML (the Azure DevOps field, or a description that opens with a tag): the
#     rendering above, comments dropped, entities decoded — except that table
#     cells and definition terms (td, th, dt, dd) and the other block-level tags
#     (section, details, summary, …) end a line too, text inside <pre> and <code>
#     is left out, and a quoted attribute value is part of its tag, never text;
#   - markdown (a description that, comments set aside, does not open with a tag,
#     and file mode's Story block from `story_block`): the md_records lines
#     outside fences, comments removed, each line cut at its first backtick (code
#     span text never starts a line), inline tags rendered as above;
#   - then the code points untrusted-block.jq drops (its `dropped`, copied below)
#     and the Unicode tag block are dropped, `*` and `_` emphasis marks removed,
#     Unicode spaces made spaces, case folded.
# A LABEL is a rendered line — or a markdown table cell — that, after leading
# list, quote and heading markers (`#`, `-`, `+`, `>`, `1.`, `1)` and spaces), is
# the section name alone or the name and `:` (spaces allowed before it), with
# anything after the colon. That closed set is all it matches: a sentence that
# uses the word is no label, and neither are `Approach — plan`, look-alike letters
# or `## Approach (draft)`. A label found is exit 6 — distinct from 5 so the
# caller can name it ("the item names an Approach the extractor cannot place")
# instead of "could not be read"; jq has no exit 6 of its own. No label: the existing
# behaviour, no output. The message is fixed; no item text reaches stderr.
#
# Cost: the input is attacker-shaped, so every pass is a linear scan or a C builtin
# (split, join, explode, implode, indices, sort — sorting is the one n log n step,
# with whitespace folding's log n passes); no gsub (quadratic in its match count on
# jq 1.6) and nothing appended to an array held inside a reduce or foreach state
# (each append copies it on jq 1.6): output is collected with `[foreach …]` and
# sections are sliced once by index. Every regex runs on a short, bounded slice or
# is one scan of a single character class, which cannot backtrack. Measured on jq
# 1.6, doubling the input a little more than doubles the time (100k lines in about
# 3 s); the 256 KiB cap bounds what is left. The probe runs only when no section is
# placed and adds the same kind of passes: one sort of the positions of < > " ',
# one foreach over them, one explode of the rendered text, and one anchored,
# possessive regex per line that holds the section name.

def NL: [10] | implode;
def CAP: 262144;

# Every line-breaking code point becomes LF; CRLF is one break.
def breaks:
  split("\r\n") | join("\n")
  | explode
  | map(if . == 13 or . == 11 or . == 12 or (. >= 28 and . <= 30) or . == 133
           or . == 8232 or . == 8233 then 10 else . end)
  | implode;

def hexval:
  ascii_downcase | explode
  | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 else $c - 48 end));

def named_entity:
  {"lt": "<", "gt": ">", "amp": "&", "quot": "\"", "apos": "'", "nbsp": " ",
   "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’",
   "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "middot": "·",
   "bull": "•", "copy": "©", "reg": "®", "trade": "™"}[.];

def codepoint:
  if . >= 1 and . <= 1114111 and (. < 55296 or . > 57343) then [.] | implode
  else "�" end;

# One pass over the `&` pieces: `&amp;lt;` decodes to `&lt;`, never to `<`.
def decode_entities:
  split("&")
  | .[0] + (.[1:] | map(
      . as $p
      | ([$p[0:12] | capture("^(?<e>#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,7});")]
         | .[0].e) as $e
      | if $e == null then "&" + $p
        elif ($e | startswith("#x")) or ($e | startswith("#X")) then ($e[2:] | hexval | codepoint) + $p[($e | length) + 1:]
        elif $e | startswith("#") then ($e[1:] | tonumber | codepoint) + $p[($e | length) + 1:]
        elif ($e | named_entity) != null then ($e | named_entity) + $p[($e | length) + 1:]
        else "&" + $p end) | join(""));

# Linear trims (explode + index): a regex trim backtracks on a long run of spaces.
def trim_ws:
  explode as $c
  | [range(0; $c | length) | select($c[.] != 32 and $c[.] != 9)] as $k
  | if ($k | length) == 0 then "" else $c[$k[0]:($k[-1] + 1)] | implode end;
def rtrim_ws:
  explode as $c
  | [range(0; $c | length) | select($c[.] != 32 and $c[.] != 9)] as $k
  | if ($k | length) == 0 then "" else $c[0:($k[-1] + 1)] | implode end;

def trim_ends:
  split("\n") as $l
  | [range(0; $l | length) | select($l[.] | test("[^ \t]"))] as $k
  | if ($k | length) == 0 then "" else $l[$k[0]:($k[-1] + 1)] | join("\n") end;

# Lines in, lines out: a run of blank lines is one, and none leads.
def squeeze_blank:
  [foreach .[] as $l ({b: true, k: null};
     if $l == "" and .b then .k = null else .k = $l | .b = ($l == "") end;
     select(.k != null) | .k)];

# --- HTML ------------------------------------------------------------------
# Comments first, as an HTML parser takes them (a `<!--` inside <code> is still a
# comment): each runs to the next `-->`; a `<!--` with no `-->` anywhere after it
# is literal text.
def html_comments:
  split("<!--") as $p
  | [range(0; $p | length) | select($p[.] | index("-->") != null)] as $c
  | (if ($c | length) == 0 then 0 else $c[-1] end) as $last
  | $p[0] + ([range(1; $p | length) as $i
      | if $p[$i] | index("-->") != null then $p[$i] | split("-->") | .[1:] | join("-->")
        elif $i < $last then ""                     # inside a comment that closes later
        else "<!--" + $p[$i] end] | join(""));

# Tokens: {tag: "<lower-case name, / for a closing tag>"} or {text: "..."}. A `<`
# with no `>` after it is text.
def tagname:
  .[0:16] | ascii_downcase
  | ([capture("^[ \t\n]*(?<n>/?[a-z][a-z0-9]*)")] | .[0].n) // "?";

# DEFERRED: AB#827 (SR-24)
def html_tokens:
  split("<")
  | [{text: .[0]}]
    + [.[1:][] | split(">") as $q
       | if ($q | length) <= 1 then {text: ("<" + .)}      # jq: "" | split(">") is []
         else {tag: ($q[0] | tagname)}, {text: ($q[1:] | join(">"))} end];

def block_tag:
  . as $n
  | ["br", "p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "pre",
   "blockquote", "ul", "ol", "table"] | index([$n]) != null;

# A token as text. Inside <pre> spaces and tabs become U+00A0 so the fold below
# leaves them (U+00A0 is a space again after it) and raw line breaks stay.
def render($pre):
  if .tag then
    (.tag | ltrimstr("/")) as $n
    | if $n == "code" then "`"
      elif $n | block_tag then NL
      elif $n == "td" or $n == "th" then " "
      else "" end
  elif $pre then .text | explode | map(if . == 32 or . == 9 then 160 else . end) | implode
  else .text | explode | map(if . == 10 or . == 13 or . == 9 then 32 else . end) | implode end;

def heading_text:
  decode_entities | breaks | explode | map(if . == 10 or . == 160 then 32 else . end) | implode
  | trim_ws | ascii_downcase;

# The section's text, or null when no `<h2>` $name heading is found. It ends at the
# next <h1> or <h2>.
def html_section($name):
  html_comments | html_tokens
  | [foreach .[] as $k ({st: 0, h: "", pre: 0, o: null};     # 0 outside, 1 in a heading, 2 in the section, 3 done
      .o = null
      | if .st == 3 then .
        elif .st == 2 and ($k.tag == "h1" or $k.tag == "h2") then .st = 3
        elif $k.tag == "h2" then .st = 1 | .h = ""
        elif .st == 1 then
          if $k.tag == "/h2" then (if (.h | heading_text) == $name then .st = 2 | .o = "" else .st = 0 end)
          elif $k.text then .h = (.h + $k.text)[0:400]      # bounded: a heading is short
          else . end
        elif .st == 2 then
          (if $k.tag == "pre" then .pre += 1 elif $k.tag == "/pre" and .pre > 0 then .pre -= 1 else . end)
          | (.pre > 0) as $inpre | .o = ($k | render($inpre))
        else . end;
      select(.o != null) | .o)]
  | if length == 0 then null
    else join("")
    | until(contains("  ") | not; split("  ") | join(" "))    # whitespace runs fold, as a browser folds them
    | decode_entities | breaks
    | explode | map(if . == 160 then 32 else . end) | implode
    | split("\n") | map(trim_ws) | squeeze_blank
    | join("\n") end;     # an open and a close tag make one paragraph break, not two

# The rule-2 test: Azure DevOps' field, or a description that opens with a tag.
def opens_with_tag:
  .[0:4096] | test("\\A[ \t\n]*<[A-Za-z/!]");

# --- markdown --------------------------------------------------------------
# Lines are lexed once, from the first line, into records {t: text with comments
# removed, h: {level, title} for an ATX heading outside a fence, else null; c: true
# on a fence's lines, its opening and closing lines included}.

# The length of the run of code point $c in $e from $i.
def run_len($e; $i; $c):
  ((first(range($i; $e | length) | select($e[.] != $c))) // ($e | length)) - $i;

# An opening fence: {c, n}, else null.
def fence_open:
  if .[0:6] | test("\\A {0,3}(```|~~~)") then
    explode as $e
    | ([range(0; 4) | select($e[.] != 32)] | .[0]) as $i
    | $e[$i] as $c | run_len($e; $i; $c) as $n
    | if $c == 96 and ($e[($i + $n):] | index(96)) != null then null      # info string with a backtick
      else {c: $c, n: $n} end
  else null end;

# A closing fence for $f: same character, at least as long, nothing but spaces after.
def fence_close($f):
  if .[0:4] | test("\\A {0,3}[`~]") then
    explode as $e
    | ([range(0; 4) | select($e[.] != 32)] | .[0]) as $i
    | if $e[$i] != $f.c then false
      else run_len($e; $i; $f.c) as $n
        | $n >= $f.n and ($e[($i + $n):] | all(. == 32 or . == 9)) end
  else false end;

# An ATX heading's {level, title}, else null.
def md_heading:
  (.[0:300] | [capture("\\A {0,3}(?<h>#{1,6})(?<t>([ \t].*)?)\\z")] | .[0])
  | if . == null then null
    else {level: (.h | length),
          title: (.t | trim_ws | explode | until(length == 0 or .[-1] != 35; .[0:-1]) | implode
                  | trim_ws | ascii_downcase)} end;

# One line outside a fence and outside a comment: code spans kept as written,
# comments removed. $later: a `-->` is on some later line. Output {t, open}: open
# when a comment opened here runs on past the line.
def md_inline($later):
  if index("`") == null and index("<!--") == null then {t: ., open: false}
  else
    explode as $e
    | ($e | length) as $len
    | ($e | indices([96])) as $b
    | ($b | length) as $nb
    | ($e | indices([45, 45, 62])) as $c
    | [range(0; $nb) | select(. == 0 or $b[. - 1] != $b[.] - 1)] as $st
    | [range(0; $st | length) as $r | {s: $b[$st[$r]], n: (($st[$r + 1] // $nb) - $st[$r]), r: $r}] as $runs
    | ([$runs | group_by(.n)[] | . as $g | range(0; $g | length) | {r: $g[.].r, nx: $g[. + 1].r}]
       | sort_by(.r) | map(.nx)) as $next
    | (($runs | map({p: .s, r: .r})) + ($e | indices([60, 33, 45, 45]) | map({p: ., o: true})) | sort_by(.p)) as $ev
    | [foreach ($ev[], {p: $len, end: true}) as $v ({pos: 0, skip: 0, open: false, o: null};
        .o = null
        | if .open then .
          elif $v.end then .o = {a: .pos, z: $len}
          elif $v.p < .skip then .
          elif $v.o then
            ($c | bsearch($v.p + 4)) as $x | (if $x >= 0 then $x else -1 - $x end) as $ci
            | if $ci < ($c | length) then .o = {a: .pos, z: $v.p} | .pos = $c[$ci] + 3 | .skip = .pos
              elif $later then .o = {a: .pos, z: $v.p, open: true} | .open = true
              else .skip = $v.p + 4 end                         # never closed: literal text
          elif $next[$v.r] != null then .skip = $runs[$next[$v.r]].s + $runs[$next[$v.r]].n   # a code span, as written
          else .skip = $runs[$v.r].s + $runs[$v.r].n end;          # a run with no closer is literal
        select(.o != null) | .o)] as $out
    | {t: ($out | map($e[.a:.z] | implode) | join("")), open: ($out | any(.open == true))}
  end;

def md_records:
  breaks | split("\n") as $l
  | ([range(0; $l | length) | select($l[.] | index("-->") != null)] | if length == 0 then -1 else .[-1] end) as $last
  | [foreach range(0; $l | length) as $i ({f: null, com: false, o: null};
      $l[$i] as $s
      | .o = null
      | if .f != null then .f as $f | .o = {t: $s, h: null, c: true} | (if $s | fence_close($f) then .f = null else . end)
        elif .com then
          ($s | explode) as $e | ($e | indices([45, 45, 62])) as $c
          | if ($c | length) == 0 then .                       # the whole line is in the comment
            else ($e[($c[0] + 3):] | implode | md_inline($i < $last)) as $r
              | .o = {t: $r.t, h: null} | .com = $r.open end
        elif ($s | fence_open) != null then .f = ($s | fence_open) | .o = {t: $s, h: null, c: true}
        else ($s | md_inline($i < $last)) as $r
          | .o = {t: $r.t, h: (if $s[0:4] | test("\\A {0,3}#") then $r.t | md_heading else null end)}
          | .com = $r.open
        end;
      select(.o != null) | .o)];

# Records in: the lines of the first section titled $name, to the next heading of
# the same or a higher level; null when there is no such heading.
def md_section($name):
  . as $r
  | (first(range(0; $r | length) | select($r[.].h != null and $r[.].h.title == $name)) // null) as $s
  | if $s == null then null
    else $r[$s].h.level as $lv
      | ((first(range($s + 1; $r | length) | select($r[.].h != null and $r[.].h.level <= $lv))) // ($r | length)) as $z
      | $r[($s + 1):$z] | map(.t | rtrim_ws) | join("\n") end;

# File mode: the records of the `### [<state>] <story>:` block, to the next
# heading of level 1-3.
def story_block($story):
  . as $r
  | (first(range(0; $r | length) | select($r[.].h.level == 3 and ($r[.].t | startswith("### ["))
            and (($r[.].t | split("] ")[1:] | join("] ")) | startswith($story + ":")))) // null) as $s
  | if $s == null then error("item-section.jq: no \($story) block")
    else ((first(range($s + 1; $r | length) | select($r[.].h != null and $r[.].h.level <= 3))) // ($r | length)) as $z
      | $r[($s + 1):$z] end;

# --- probe mode -------------------------------------------------------------
# untrusted-block.jq's `dropped`, copied (that file has a main body, so it cannot
# be included); ab-886 pins the two definitions identical.
def dropped:
  (. <= 8) or (. >= 11 and . <= 31) or (. >= 127 and . <= 159) or . == 173
  or . == 847 or . == 6158 or (. >= 8203 and . <= 8207) or (. >= 8234 and . <= 8238)
  or (. >= 8288 and . <= 8292) or (. >= 8294 and . <= 8297)
  or (. >= 65024 and . <= 65039) or . == 65279;
# The probe drops the Unicode tag block too, which untrusted-block.jq keeps.
def invisible: dropped or (. >= 917504 and . <= 917631);
def spacey: . == 9 or . == 160 or . == 5760 or (. >= 8192 and . <= 8202) or . == 8239 or . == 8287 or . == 12288;

# A `<` opens a tag only before a letter, `/` or `!`, as in a browser.
def tag_start: (. >= 65 and . <= 90) or (. >= 97 and . <= 122) or . == 47 or . == 33;

# Tokens as html_tokens makes them, but a quoted attribute value (a `"` or `'`
# straight after `=`, or `= `) is part of its tag: `<a title="<p>x">` is one tag,
# never a <p>. One linear pass over the positions of < > " ' ; a tag still open at
# the end of the document is dropped, as a browser drops it.
def html_tokens_q:
  explode as $e
  | ($e | length) as $n
  | ([$e | indices([60]), indices([62]), indices([34]), indices([39])] | add | sort) as $ev
  | [foreach ($ev[], $n) as $p ({m: 0, s: 0, q: 0, o: null};     # m: 0 text, 1 in a tag, 2 in a quoted value
      .o = null
      | if $p == $n then (if .m == 0 then .o = {text: ($e[.s:$n] | implode)} else . end)
        elif .m == 0 then
          (if $e[$p] == 60 and (($e[$p + 1] // 0) | tag_start)
           then .o = {text: ($e[.s:$p] | implode)} | .m = 1 | .s = $p + 1 else . end)
        elif .m == 1 then
          (if $e[$p] == 62 then .o = {tag: ($e[.s:([.s + 16, $p] | min)] | implode | tagname)} | .m = 0 | .s = $p + 1
           elif ($e[$p] == 34 or $e[$p] == 39) and ($e[$p - 1] == 61 or ($e[$p - 1] == 32 and $e[$p - 2] == 61))
           then .m = 2 | .q = $e[$p]
           else . end)
        elif $e[$p] == .q then .m = 1
        else . end;
      select(.o != null) | .o)];

def probe_break:
  . as $n
  | ["td", "th", "dt", "dd", "dl", "hr", "section", "article", "header", "footer", "main", "nav",
     "aside", "details", "summary", "caption", "figure", "figcaption", "address", "thead",
     "tbody", "tfoot"] | index([$n]) != null;

# Tokens in, text out: render's rules, with every block-level tag a line break and
# nothing of <pre> or <code> but the backtick <code> stands for. $md: raw line
# breaks are kept (markdown lines), else folded to a space (HTML).
def probe_render($md):
  [foreach .[] as $k ({c: 0, o: ""};
     if $k.tag then
       ($k.tag | ltrimstr("/")) as $t
       | (if $t == "pre" or $t == "code" then
            (if $k.tag == $t then .c += 1 elif .c > 0 then .c -= 1 else . end)
          else . end)
       | .o = (if $t == "code" then "`" elif ($t | block_tag) or ($t | probe_break) then NL else "" end)
     elif .c > 0 then .o = ""
     elif $md then .o = $k.text
     else .o = ($k.text | split("\n") | join(" ") | split("\r") | join(" ")) end;
     .o)]
  | join("");

def html_probe_text: html_comments | html_tokens_q | probe_render(false) | decode_entities | breaks;

# Records in: the lines outside fences, each cut after its first backtick.
def md_probe_text:
  map(select(.c != true) | .t | if index("`") == null then . else split("`")[0] + "`" end)
  | join("\n")
  | (if index("<") != null then html_tokens_q | probe_render(true) else . end)
  | decode_entities | breaks;

# Invisible code points and `*`/`_` dropped, Unicode spaces made spaces, case
# folded. Printable ASCII (with TAB and LF) holds none of the others, so it takes
# the C builtins; anything else takes the one per-code-point pass.
def probe_norm:
  if test("[^\\t\\n -~]") then
    explode | map(if . == 42 or . == 95 or invisible then empty elif spacey then 32 else . end) | implode
  else split("*") | join("") | split("_") | join("") | split("\t") | join(" ") end
  | ascii_downcase;

# Text in: true when a line, or a markdown table cell, is the $name label.
def labelled($name):
  ("\\A(?:[ #>+-]|[0-9]{1,9}[.)])*+" + $name + " *+(?::|\\z)") as $re
  | probe_norm
  | split("\n")
  | any(.[]; index($name) != null
        and (if test("\\A *\\|") then any(split("|")[]; test($re)) else test($re) end));

# {s, d, html, rec} in (see the main body): only when no section was placed.
def probe_hit($name):
  (if .d != null and (.html or (.d | opens_with_tag)) then .d | html_probe_text | labelled($name) else false end)
  or (if .rec != null and (.d == null or (.d | html_comments | opens_with_tag | not))
      then .rec | md_probe_text | labelled($name) else false end);

($ARGS.named.section // error("item-section.jq: --arg section is required") | ascii_downcase) as $name
| ($ARGS.named.story // "") as $story
| ($ARGS.named.probe // "") as $probe
| if $probe == "" or ($probe == "labels" and ($name | test("\\A[a-z][a-z ]{0,40}\\z"))) then .
  else error("item-section.jq: --arg probe takes only labels, with a plain section name") end
| [inputs] as $in
| if ($in | length) != 1 or ($in[0] | type) != "string" then error("item-section.jq: run with -nRrs") else $in[0] end
| if utf8bytelength > CAP then error("item-section.jq: the document is larger than 256 KiB") else . end
| if test("[^ \t\r\n]") | not then error("item-section.jq: empty item document") else . end
# {s: the section, null when none is placed; what the probe reads: d the
# description, html when it is read as HTML, rec its markdown records (file mode: the block's)}
| if $story != "" then
    md_records | story_block($story) | {s: md_section($name), rec: .}
  else
    # DEFERRED: AB#827 (SR-25)
    fromjson
    | if type != "object" then error("item-section.jq: not an item document") else . end
    | ((.fields | type) == "object" and (.fields | has("System.Description"))) as $az
    | (if $az then .fields["System.Description"]
       elif has("description") then .description
       elif has("body") then .body
       else null end)
    | if . == null then {s: null}
      elif type != "string" then error("item-section.jq: the description is not text")
      else . as $d
        | ($d | md_records) as $rec
        | ($rec | md_section($name)) as $md
        | if $md != null then {s: $md}
          elif $az or ($d | opens_with_tag) then {s: ($d | html_section($name)), d: $d, html: true, rec: $rec}
          elif ($d | html_section($name)) != null then
            error("item-section.jq: a markdown description holds its \($name) section only as an <h2> tag — which form is the plan cannot be told")
          else {s: null, d: $d, html: false, rec: $rec} end
      end
  end
| . as $r
| ($r.s // "" | trim_ends) as $out
| if $out != "" then $out
  elif $probe != "" and $r.s == null and ($r | probe_hit($name)) then
    "item-section.jq: the document holds the label `\($name)` where this filter cannot place it\n" | halt_error(6)
  else empty end
