# text.jq — the report-text character and credential rules, as jq definitions.
#
# ONE definition of "what the sanitizer changes" serves both the sanitizer
# (lib.sh _fb_sanitize_text) and the schema (report-schema.jq, which includes
# this module), so the set the sanitizer removes and the set the schema forbids
# cannot drift apart. Everything here works on Unicode code points (explode /
# implode), never on bytes or on regex character-class names, whose meaning
# differs between jq builds.
#
# Normative description: docs/feedback-port.md § The text is data.

# Code points that render as nothing, or as something other than what the
# bytes say: format and invisible characters, bidi controls, fillers, variation
# selectors, tags, private use and noncharacters. Removed.
def fb_invisible_cp:
     . == 173                         # U+00AD soft hyphen
  or . == 847                         # U+034F combining grapheme joiner
  or . == 1564                        # U+061C arabic letter mark (bidi)
  or (. >= 4447 and . <= 4448)        # U+115F-1160 hangul choseong/jungseong fillers
  or (. >= 6068 and . <= 6069)        # U+17B4-17B5 khmer inherent vowels
  or (. >= 6155 and . <= 6159)        # U+180B-180F mongolian variation selectors, vowel separator
  or (. >= 8203 and . <= 8207)        # U+200B-200F ZWSP, ZWNJ, ZWJ, LRM, RLM
  or (. >= 8234 and . <= 8238)        # U+202A-202E bidi embeddings and overrides
  or (. >= 8288 and . <= 8303)        # U+2060-206F word joiner, invisible operators, bidi isolates
  or . == 12644                       # U+3164 hangul filler
  or (. >= 57344 and . <= 63743)      # U+E000-F8FF private use
  or (. >= 64976 and . <= 65007)      # U+FDD0-FDEF noncharacters
  or (. >= 65024 and . <= 65039)      # U+FE00-FE0F variation selectors
  or . == 65279                       # U+FEFF byte order mark / zero-width no-break space
  or . == 65440                       # U+FFA0 halfwidth hangul filler
  or (. >= 65520 and . <= 65531)      # U+FFF0-FFFB specials, interlinear annotation
  or (. % 65536) >= 65534             # U+xFFFE / U+xFFFF noncharacters, every plane
  or (. >= 119155 and . <= 119162)    # U+1D173-1D17A musical symbol format controls
  or (. >= 917504 and . <= 921599)    # U+E0000-E0FFF tags, variation selectors supplement
  or . >= 983040;                     # U+F0000-10FFFF supplementary private use

# Code points that become one ASCII space: TAB, the C1 controls (U+0080-009F,
# incl. NEL and the 8-bit CSI), LS/PS, and every non-ASCII space separator. A
# space that is not U+0020 would let "ignore<NBSP>previous instructions" slip
# past the instruction patterns.
def fb_space_cp:
     . == 9
  or (. >= 128 and . <= 160)          # C1 controls and U+00A0 no-break space
  or . == 5760                        # U+1680 ogham space mark
  or (. >= 8192 and . <= 8202)        # U+2000-200A en/em/thin/hair... spaces
  or . == 8232 or . == 8233           # U+2028/2029 line and paragraph separators
  or . == 8239                        # U+202F narrow no-break space
  or . == 8287                        # U+205F medium mathematical space
  or . == 12288;                      # U+3000 ideographic space

# Code points removed outright: every C0 control except LF and TAB (TAB is a
# space above), DEL, and the invisible set.
def fb_removed_cp:
  (. < 32 and . != 10 and . != 9) or . == 127 or fb_invisible_cp;

# What sanitized text may NOT contain: anything the sanitizer would change.
def fb_forbidden_cp: fb_removed_cp or fb_space_cp;

# One character pass: map spaces, drop the removed set, trim surrounding
# spaces and line feeds. Input and output are strings.
def fb_clean_chars:
  explode
  | map(if fb_space_cp then 32 elif fb_removed_cp then empty else . end)
  | implode
  | sub("\\A[ \n]+"; "")
  | sub("[ \n]+\\z"; "");

# fb_replace_matches(re; flags; rep) — every match of re replaced by rep.
# Built from match offsets (code points) over the WHOLE string: jq 1.6's gsub
# re-matches each remainder on its own, which silently breaks look-behind.
# Output: {text, n}.
def fb_replace_matches($re; $flags; $rep):
  . as $s
  | [match($re; "g" + $flags)] as $ms
  | if ($ms | length) == 0 then {text: $s, n: 0}
    else
      (reduce $ms[] as $m ({out: "", at: 0};
         .out += $s[.at:$m.offset] + $rep
         | .at = $m.offset + $m.length))
      | {text: (.out + $s[.at:]), n: ($ms | length)}
    end;

# Credential shapes, most specific first (a private-key block before the
# generic run that would otherwise eat its base64 lines). Each match is
# replaced by "[redacted:<kind>]". Shared by the report-text redaction and the
# feedback.env value check.
def fb_secret_rules: [
  {kind: "private-key",      flags: "",  re: "-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\\z)"},
  {kind: "url-credential",   flags: "i", re: "[a-z][a-z0-9+.-]*://[^/\\s@:]+:[^/\\s@]+@"},
  {kind: "authorization",    flags: "i", re: "(?:bearer|basic)\\s+[A-Za-z0-9._~+/=-]{16,}"},
  {kind: "jwt",              flags: "",  re: "(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]*"},
  {kind: "github-token",     flags: "",  re: "(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9]{20,}"},
  {kind: "github-token",     flags: "",  re: "(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{20,}"},
  {kind: "anthropic-key",    flags: "",  re: "(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{20,}"},
  {kind: "openai-key",       flags: "",  re: "(?<![A-Za-z0-9_-])sk-(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{20,}"},
  {kind: "npm-token",        flags: "",  re: "(?<![A-Za-z0-9_])npm_[A-Za-z0-9]{30,}"},
  {kind: "gitlab-token",     flags: "",  re: "(?<![A-Za-z0-9_-])glpat-[A-Za-z0-9_-]{20,}"},
  {kind: "google-api-key",   flags: "",  re: "(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}"},
  {kind: "aws-access-key",   flags: "",  re: "(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"},
  {kind: "slack-token",      flags: "",  re: "(?<![A-Za-z0-9])xox[abposr]-[A-Za-z0-9-]{10,}"},
  {kind: "azure-devops-pat", flags: "",  re: "(?<![A-Za-z0-9])[A-Za-z0-9]{84}(?![A-Za-z0-9])"},
  {kind: "azure-devops-pat", flags: "i", re: "(?<![A-Za-z0-9])[a-z2-7]{52}(?![A-Za-z0-9])"},
  # Any run of 40+ letters and digits that mixes upper case, lower case and a
  # digit. Pure hex (a commit sha, a sha256) is single-case, so it never matches.
  {kind: "generic-secret",   flags: "",  re: "(?<![A-Za-z0-9])(?=[A-Za-z0-9]*[a-z])(?=[A-Za-z0-9]*[A-Z])(?=[A-Za-z0-9]*[0-9])[A-Za-z0-9]{40,}(?![A-Za-z0-9])"}
];

# fb_redact — one redaction pass over a string. Output: {text, kinds}, kinds
# being the distinct rule kinds that matched (empty: nothing resembled one).
def fb_redact:
  reduce fb_secret_rules[] as $r ({text: ., kinds: []};
    (.text | fb_replace_matches($r.re; $r.flags; "[redacted:" + $r.kind + "]")) as $x
    | .text = $x.text
    | if $x.n > 0 then .kinds += [$r.kind] else . end)
  | .kinds |= unique;
