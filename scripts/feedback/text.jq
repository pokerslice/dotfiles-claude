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
# bytes say. Removed. As of Unicode 16.0 this is, completely:
#   - every Default_Ignorable_Code_Point (DerivedCoreProperties.txt);
#   - every format character, General_Category Cf (bidi controls, zero-width
#     characters, tags, the Arabic/Kaithi number signs, the Egyptian hieroglyph
#     and shorthand format controls);
#   - private use (Co) and the noncharacters.
# tests/harness/feedback-port.bats enumerates those sets from a fixed Unicode 16
# range list and checks every code point; a range missing here fails it.
def fb_invisible_cp:
     . == 173                         # U+00AD soft hyphen (Cf, DI)
  or . == 847                         # U+034F combining grapheme joiner (DI)
  or (. >= 1536 and . <= 1541)        # U+0600-0605 arabic number signs (Cf)
  or . == 1564                        # U+061C arabic letter mark (Cf, bidi)
  or . == 1757                        # U+06DD arabic end of ayah (Cf)
  or . == 1807                        # U+070F syriac abbreviation mark (Cf)
  or (. >= 2192 and . <= 2193)        # U+0890-0891 arabic pound/piastre mark above (Cf)
  or . == 2274                        # U+08E2 arabic disputed end of ayah (Cf)
  or (. >= 4447 and . <= 4448)        # U+115F-1160 hangul choseong/jungseong fillers (DI)
  or (. >= 6068 and . <= 6069)        # U+17B4-17B5 khmer inherent vowels (DI)
  or (. >= 6155 and . <= 6159)        # U+180B-180F mongolian variation selectors, vowel separator (DI)
  or (. >= 8203 and . <= 8207)        # U+200B-200F ZWSP, ZWNJ, ZWJ, LRM, RLM (Cf)
  or (. >= 8234 and . <= 8238)        # U+202A-202E bidi embeddings and overrides (Cf)
  or (. >= 8288 and . <= 8303)        # U+2060-206F word joiner, invisible operators, bidi isolates (Cf, DI)
  or . == 12644                       # U+3164 hangul filler (DI)
  or (. >= 57344 and . <= 63743)      # U+E000-F8FF private use (Co)
  or (. >= 64976 and . <= 65007)      # U+FDD0-FDEF noncharacters
  or (. >= 65024 and . <= 65039)      # U+FE00-FE0F variation selectors (DI)
  or . == 65279                       # U+FEFF byte order mark / zero-width no-break space (Cf)
  or . == 65440                       # U+FFA0 halfwidth hangul filler (DI)
  or (. >= 65520 and . <= 65531)      # U+FFF0-FFFB specials (DI), interlinear annotation (Cf)
  or (. % 65536) >= 65534             # U+xFFFE / U+xFFFF noncharacters, every plane
  or . == 69821                       # U+110BD kaithi number sign (Cf)
  or . == 69837                       # U+110CD kaithi number sign above (Cf)
  or (. >= 78896 and . <= 78911)      # U+13430-1343F egyptian hieroglyph format controls (Cf)
  or (. >= 113824 and . <= 113827)    # U+1BCA0-1BCA3 shorthand format controls (Cf)
  or (. >= 119155 and . <= 119162)    # U+1D173-1D17A musical symbol format controls (Cf)
  or (. >= 917504 and . <= 921599)    # U+E0000-E0FFF tags, variation selectors supplement (Cf, DI)
  or . >= 983040;                     # U+F0000-10FFFF supplementary private use (Co)

# Code points that become one ASCII space: TAB, the C1 controls (U+0080-009F,
# incl. NEL and the 8-bit CSI), LS/PS (Zl, Zp), every non-ASCII space separator
# (Zs), and the blank symbols that render as an empty cell. A space that is not
# U+0020 would let "ignore<NBSP>previous instructions" slip past the
# instruction patterns.
def fb_space_cp:
     . == 9
  or (. >= 128 and . <= 160)          # C1 controls and U+00A0 no-break space
  or . == 5760                        # U+1680 ogham space mark
  or (. >= 8192 and . <= 8202)        # U+2000-200A en/em/thin/hair... spaces
  or . == 8232 or . == 8233           # U+2028/2029 line and paragraph separators
  or . == 8239                        # U+202F narrow no-break space
  or . == 8287                        # U+205F medium mathematical space
  or . == 10240                       # U+2800 braille pattern blank
  or . == 12288                       # U+3000 ideographic space
  or . == 119129;                     # U+1D159 musical symbol null notehead (blank)

# Code points removed outright: every C0 control except LF and TAB (TAB is a
# space above), DEL, and the invisible set.
def fb_removed_cp:
  (. < 32 and . != 10 and . != 9) or . == 127 or fb_invisible_cp;

# What sanitized text may NOT contain: anything the sanitizer would change.
def fb_forbidden_cp: fb_removed_cp or fb_space_cp;

# fb_rtrim_cps($set) / fb_trim_cps($set) — an array of code points without the
# trailing (or leading and trailing) members of $set. By index, in one pass:
# a regex such as "[ \n]+\z" retries from every position of a long inner run,
# which is quadratic in the length of the text.
def fb_rtrim_cps($set):
  . as $a
  | (first(range($a | length - 1; -1; -1) as $i
           | $a[$i] as $c | select(any($set[]; . == $c) | not) | $i + 1) // 0) as $b
  | $a[0:$b];
def fb_trim_cps($set):
  . as $a
  | (first(range(0; $a | length) as $i
           | $a[$i] as $c | select(any($set[]; . == $c) | not) | $i) // ($a | length)) as $s
  | $a[$s:] | fb_rtrim_cps($set);

# One character pass: map spaces, drop the removed set, trim surrounding
# spaces and line feeds. Input and output are strings.
def fb_clean_chars:
  explode
  | map(if fb_space_cp then 32 elif fb_removed_cp then empty else . end)
  | fb_trim_cps([32, 10])
  | implode;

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
# generic run that would otherwise eat its base64 lines; every prefixed token
# before the keyword rule, which would otherwise swallow it). Each match is
# replaced by "[redacted:<kind>]". Shared by the report-text redaction and the
# feedback.env value check.
#
# Every rule's cost is bounded by the raw cap (FEEDBACK_RAW_MAX), not claimed
# linear: each one can only START at a fixed prefix or at the start of a run (a
# look-behind), and the runs it scans end at a character its class excludes
# (possessive *+ / ++ where a backtrack could never help), so no rule
# backtracks across the text. Many matches are not linear: jq 1.6's
# match(...; "g") and fb_replace_matches cost O(text x matches). The suite
# checks each worst case scales linearly in CPU time up to the cap, and that
# the most matches any text can have stay bounded there.
#
# DEFERRED: AB#763 — extra credential shapes (providers and token formats not listed below) are not redacted yet.
def fb_secret_rules: [
  {kind: "private-key",      flags: "",  re: "-----BEGIN [A-Z ]*PRIVATE KEY(?: BLOCK)?-----[\\s\\S]*?(?:-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----|\\z)"},
  {kind: "url-credential",   flags: "i", re: "(?<![a-z0-9+.-])[a-z][a-z0-9+.-]*+://[^/\\s@:]++:[^/\\s@]++@"},
  {kind: "slack-webhook",    flags: "i", re: "hooks\\.slack\\.com/(?:services|workflows|triggers)/[A-Za-z0-9_/-]{8,}"},
  {kind: "authorization",    flags: "i", re: "(?:bearer|basic)\\s++[A-Za-z0-9._~+/=-]{16,}"},
  {kind: "jwt",              flags: "",  re: "(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]*"},
  {kind: "github-token",     flags: "",  re: "(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9]{20,}"},
  {kind: "github-token",     flags: "",  re: "(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{20,}"},
  {kind: "anthropic-key",    flags: "",  re: "(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{20,}"},
  {kind: "openai-key",       flags: "",  re: "(?<![A-Za-z0-9_-])sk-(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{20,}"},
  {kind: "stripe-key",       flags: "",  re: "(?<![A-Za-z0-9_])[rs]k_(?:live|test)_[A-Za-z0-9]{24,}"},
  {kind: "huggingface-token", flags: "", re: "(?<![A-Za-z0-9_])hf_[A-Za-z0-9]{30,}"},
  {kind: "sendgrid-key",     flags: "",  re: "(?<![A-Za-z0-9_-])SG\\.[A-Za-z0-9_-]{16,}\\.[A-Za-z0-9_-]{16,}"},
  {kind: "google-oauth-secret", flags: "", re: "(?<![A-Za-z0-9_-])GOCSPX-[A-Za-z0-9_-]{20,}"},
  {kind: "digitalocean-token", flags: "", re: "(?<![A-Za-z0-9_])do[opr]_v1_[a-f0-9]{64}"},
  {kind: "shopify-token",    flags: "",  re: "(?<![A-Za-z0-9_])shp(?:at|ca|pa|ss)_[a-fA-F0-9]{32}"},
  {kind: "age-secret-key",   flags: "",  re: "(?<![A-Za-z0-9-])AGE-SECRET-KEY-1[0-9A-Z]{58}"},
  {kind: "npm-token",        flags: "",  re: "(?<![A-Za-z0-9_])npm_[A-Za-z0-9]{30,}"},
  {kind: "gitlab-token",     flags: "",  re: "(?<![A-Za-z0-9_-])glpat-[A-Za-z0-9_-]{20,}"},
  {kind: "google-api-key",   flags: "",  re: "(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}"},
  {kind: "aws-access-key",   flags: "",  re: "(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"},
  {kind: "slack-token",      flags: "",  re: "(?<![A-Za-z0-9])xox[abposr]-[A-Za-z0-9-]{10,}"},
  {kind: "azure-devops-pat", flags: "",  re: "(?<![A-Za-z0-9])[A-Za-z0-9]{84}(?![A-Za-z0-9])"},
  {kind: "azure-devops-pat", flags: "i", re: "(?<![A-Za-z0-9])[a-z2-7]{52}(?![A-Za-z0-9])"},
  # A credential written as an assignment, whatever its shape: password=...,
  # token: ..., api_key = .... The value is 8+ non-space characters, and is
  # never an earlier redaction (so "token: [redacted:github-token]" settles).
  {kind: "assigned-secret",  flags: "i", re: "(?:password|passwd|secret|token|api[_-]?key)\\s*+[:=]\\s*+(?!\\[redacted:)\\S{8,}"},
  # Any run of 40+ base64 characters that mixes upper case, lower case and a
  # digit. Pure hex (a commit sha, a sha256) is single-case, so it never matches.
  {kind: "generic-secret",   flags: "",  re: "(?<![A-Za-z0-9+/])(?=[A-Za-z0-9+/]*[a-z])(?=[A-Za-z0-9+/]*[A-Z])(?=[A-Za-z0-9+/]*[0-9])[A-Za-z0-9+/]{40,}(?![A-Za-z0-9+/])"}
];

# fb_redact — one redaction pass over a string. Output: {text, kinds}, kinds
# being the distinct rule kinds that matched (empty: nothing resembled one).
def fb_redact:
  reduce fb_secret_rules[] as $r ({text: ., kinds: []};
    (.text | fb_replace_matches($r.re; $r.flags; "[redacted:" + $r.kind + "]")) as $x
    | .text = $x.text
    | if $x.n > 0 then .kinds += [$r.kind] else . end)
  | .kinds |= unique;
