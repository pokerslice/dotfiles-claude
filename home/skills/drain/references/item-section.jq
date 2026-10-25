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
#   --arg story ''        the file is the JSON document `get_item` printed. Its
#                         description is .fields["System.Description"]
#                         (azuredevops), .description (mock) or .body (github);
#   --arg story STORY-<id> the file is docs/exec-plan.md (file mode,
#                         templates/exec-plan.md): the `### [<state>] STORY-<id>:`
#                         block, compared literally.
# A description holding an `<h2>` heading is HTML (docs/work-item-schema.md: one
# `<h2>` per section — what Azure DevOps stores and what /refine writes through
# the port on every board); anything else is markdown (`## Approach`, or
# `#### Approach` in an exec plan), where fenced code is never read as a heading.
#
# Output: the section's text, or nothing when the item has no such section (an
# Azure DevOps Bug keeps its content in Repro Steps). HTML is normalised: comments
# dropped, raw whitespace (LF, CR, TAB) folded to one space as a browser folds
# it, <br> and every block tag (p, div, li, h1-6, tr, pre, blockquote, ul, ol,
# table) ending a line, <code> and </code> as a backtick, every other tag
# stripped, entities decoded (named, decimal, hex), each line trimmed. Then, in
# both forms, every line-breaking code point left — CR (markdown), VT, FF,
# U+001C-001E, U+0085 NEL, U+2028, U+2029, decoded entities included — is a line
# break, so a "first line" is the first line every later reader sees too. Blank
# lines at either end are dropped. A document of any other shape is an error
# (exit 5): the caller STOPs.
#
# No gsub and no global match: jq 1.6's gsub is quadratic in its match count, and
# this input is attacker-shaped. split/join are linear C builtins; every regex
# below runs on a short, bounded slice or is one scan that cannot backtrack.

def NL: [10] | implode;

# Every line-breaking code point becomes LF; CRLF is one break.
def breaks:
  split("\r\n") | join("\n")
  | explode
  | map(if . == 13 or . == 11 or . == 12 or (. >= 28 and . <= 30) or . == 133
           or . == 8232 or . == 8233 then 10 else . end)
  | implode;

# Comments go first, in both forms: the template's own Approach comment holds
# `<command>` and `<cause>`.
def drop_comments:
  split("<!--") | .[0] + (.[1:] | map(split("-->") | .[1:] | join("-->")) | join(""));

def hexval:
  ascii_downcase | explode
  | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 else $c - 48 end));

def named_entity:
  {"lt": "<", "gt": ">", "amp": "&", "quot": "\"", "apos": "'", "nbsp": " ",
   "mdash": "\u2014", "ndash": "\u2013", "hellip": "\u2026", "lsquo": "\u2018", "rsquo": "\u2019",
   "ldquo": "\u201c", "rdquo": "\u201d", "laquo": "\u00ab", "raquo": "\u00bb", "middot": "\u00b7",
   "bull": "\u2022", "copy": "\u00a9", "reg": "\u00ae", "trade": "\u2122"}[.];

def codepoint:
  if . >= 1 and . <= 1114111 and (. < 55296 or . > 57343) then [.] | implode
  else "\ufffd" end;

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

# --- HTML ------------------------------------------------------------------
# Tokens: {tag: "<lower-case name, / for a closing tag>"} or {text: "..."}. A `<`
# with no `>` after it is text.
def tagname:
  .[0:16] | ascii_downcase
  | ([capture("^[ \t\n]*(?<n>/?[a-z][a-z0-9]*)")] | .[0].n) // "?";

def html_tokens:
  split("<")
  | [{text: .[0]}]
    + [.[1:][] | split(">") as $q
       | if ($q | length) <= 1 then {text: ("<" + .)}      # jq: "" | split(">") is []
         else {tag: ($q[0] | tagname)}, {text: ($q[1:] | join(">"))} end];

def block_tag:
  ltrimstr("/") as $n
  | ["br", "p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "pre",
     "blockquote", "ul", "ol", "table"] | index([$n]) != null;

def render:
  if .tag then
    if (.tag | ltrimstr("/")) == "code" then "`"
    elif .tag | block_tag then NL
    else "" end
  else .text | explode | map(if . == 10 or . == 13 or . == 9 then 32 else . end) | implode end;

def heading_text:
  decode_entities | breaks | explode | map(if . == 10 or . == 160 then 32 else . end) | implode
  | trim_ws | ascii_downcase;

def html_section($name):
  drop_comments | html_tokens
  | reduce .[] as $k ({st: 0, h: "", b: ""};     # 0 outside, 1 in a heading, 2 in the section, 3 done
      if .st == 3 then .
      elif $k.tag == "h2" then (if .st == 2 then .st = 3 else .st = 1 | .h = "" end)
      elif .st == 1 then
        if $k.tag == "/h2" then (if (.h | heading_text) == $name then .st = 2 else .st = 0 end)
        elif $k.text then .h += $k.text
        else . end
      elif .st == 2 then .b += ($k | render)
      else . end)
  | .b | until(contains("  ") | not; split("  ") | join(" "))    # whitespace runs fold, as a browser folds them
  | decode_entities | breaks
  | explode | map(if . == 160 then 32 else . end) | implode
  | split("\n") | map(trim_ws)
  | reduce .[] as $l ([]; if $l == "" and (length == 0 or .[-1] == "") then . else . + [$l] end)
  | join("\n");     # an open and a close tag make one paragraph break, not two

# --- markdown --------------------------------------------------------------
# An ATX heading outside a fence: {level, title}, else null.
def md_heading:
  if .[0:4] | test("^ {0,3}#") then
    (.[0:300] | [capture("^ {0,3}(?<h>#{1,6})(?<t>([ \t].*)?)$")] | .[0])
    | if . == null then null
      else {level: (.h | length),
            title: (.t | trim_ws | explode | until(length == 0 or .[-1] != 35; .[0:-1]) | implode
                    | trim_ws | ascii_downcase)} end
  else null end;
def md_fence: test("^ {0,3}(```|~~~)");

# Input: lines. Output: the lines of the first section titled $name, up to the
# next heading of the same or a higher level.
def md_section($name):
  reduce .[] as $l ({st: 0, lvl: 0, fence: false, out: []};
    if .st == 2 then .
    elif .fence then (if ($l | md_fence) then .fence = false else . end)
                     | if .st == 1 then .out += [$l] else . end
    elif ($l | md_fence) then .fence = true | if .st == 1 then .out += [$l] else . end
    else ($l | md_heading) as $h
      | if .st == 0 then (if $h != null and $h.title == $name then .st = 1 | .lvl = $h.level else . end)
        elif $h != null and $h.level <= .lvl then .st = 2
        else .out += [$l] end
    end)
  | .out | map(rtrim_ws) | join("\n");

# File mode: the lines of the `### [<state>] <story>:` block, to the next heading
# of level 1-3.
def story_block($story):
  reduce .[] as $l ({st: 0, fence: false, out: []};
    if .st == 2 then .
    elif .st == 0 then
      (if ($l | startswith("### [")) and (($l | split("] ")[1:] | join("] ")) | startswith($story + ":"))
       then .st = 1 else . end)
    elif .fence then .out += [$l] | (if ($l | md_fence) then .fence = false else . end)
    elif ($l | md_fence) then .out += [$l] | .fence = true
    elif (($l | md_heading) // {level: 9}).level <= 3 then .st = 2
    else .out += [$l] end)
  | if .st == 0 then error("item-section.jq: no \($story) block") else .out end;

($ARGS.named.section // error("item-section.jq: --arg section is required") | ascii_downcase) as $name
| ($ARGS.named.story // "") as $story
| [inputs] as $in
| if ($in | length) != 1 or ($in[0] | type) != "string" then error("item-section.jq: run with -nRrs") else $in[0] end
| if test("[^ \t\r\n]") | not then error("item-section.jq: empty item document") else . end
| if $story != "" then
    breaks | drop_comments | split("\n") | story_block($story) | md_section($name)
  else
    fromjson
    | if type != "object" then error("item-section.jq: not an item document") else . end
    | (if (.fields | type) == "object" and (.fields | has("System.Description")) then .fields["System.Description"]
       elif has("description") then .description
       elif has("body") then .body
       else null end)
    | if . == null then ""
      elif type != "string" then error("item-section.jq: the description is not text")
      elif test("<[hH]2[ \t\n/>]") then html_section($name)
      else breaks | drop_comments | split("\n") | md_section($name) end
  end
| trim_ends
| if . == "" then empty else . end
