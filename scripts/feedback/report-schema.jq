# report-schema.jq — the harness-feedback/1 report schema, as a fixed jq program.
#
# Input: one report. Output: a JSON array of error strings; [] means the report
# is schema-valid. Every value from the report that appears in an error is
# rendered with @json, so a hostile key or value cannot put a raw control
# sequence into a diagnostic.
#
#   jq -f scripts/feedback/report-schema.jq report.json      # -> []
#
# Normative description: docs/feedback-port.md § Report schema. The port
# (scripts/feedback/port.sh validate_payload / submit) runs this AND the checks
# a schema cannot express: that the text is already in sanitized form, and that
# the flags are the ones its text actually produces.
#
# Every pattern is anchored with \A and \z, never ^ and $: in jq's regex
# dialect $ also matches before a final newline, so "drain\n" would pass a
# $-anchored name check.

# The character rules shared with the sanitizer (fb_forbidden_cp), resolved
# relative to THIS file and nowhere else (an explicit search path replaces
# jq's default one, which starts with the working directory). The port runs
# this file through _fb_jq, which also keeps a $HOME/.jq out of it.
include "text" {search: "./"};

def keyset: ["schema", "harness", "class", "context", "origin", "text", "flags", "created_at"];
def ident: type == "string" and test("\\A[a-z0-9][a-z0-9_-]{0,63}\\z");
def hexn($n): type == "string" and test("\\A[0-9a-f]{" + ($n | tostring) + "}\\z");
def instruction_names: ["ignore-instructions", "role-reassignment", "prompt-markup", "delimiter-sequence", "command-execution", "approval-claim", "exfiltration"];

if type != "object" then ["report is not a JSON object"]
else
  . as $r
  | [
      ((keys - keyset)[] | "unknown key: \(@json)"),
      ((keyset - keys)[] | "missing key: \(@json)"),

      (if $r.schema != "harness-feedback/1" then "schema must be \"harness-feedback/1\"" else empty end),

      (if ($r.harness | type) != "object" then "harness must be an object"
       else
         (($r.harness | keys) - ["version", "sha"])[] | "unknown harness key: \(@json)"
       end),
      (if ($r.harness | type) == "object" then
         (if ($r.harness.version | type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\\z")) then empty
          else "harness.version must match ^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$ (whole string)" end),
         (if $r.harness.sha == null or ($r.harness.sha | hexn(40)) then empty
          else "harness.sha must be 40 lowercase hex characters or null" end)
       else empty end),

      (if ($r.class | type == "string") and ($r.class as $c | any(["question", "bug", "feature", "friction"][]; . == $c)) then empty
       else "class must be one of question|bug|feature|friction" end),

      (if ($r.context | type) != "object" then "context must be an object"
       else
         ((($r.context | keys) - ["skill", "phase"])[] | "unknown context key: \(@json)"),
         (if ($r.context.skill | ident) then empty else "context.skill must match ^[a-z0-9][a-z0-9_-]{0,63}$ (whole string)" end),
         (if ($r.context.phase | ident) then empty else "context.phase must match ^[a-z0-9][a-z0-9_-]{0,63}$ (whole string)" end)
       end),

      (if $r.origin == null then empty
       elif ($r.origin | type) != "object" then "origin must be null or an object"
       elif (($r.origin | keys) != ["mode", "value"]) then "origin must have exactly the keys mode and value"
       elif $r.origin.mode == "fingerprint" then
         (if ($r.origin.value | hexn(64)) then empty else "origin.value (fingerprint) must be 64 lowercase hex characters" end)
       elif $r.origin.mode == "url" then
         (if ($r.origin.value | type == "string" and test("\\A[a-z0-9]([a-z0-9.-]*[a-z0-9])?(/[A-Za-z0-9._~-]+)+\\z")) | not
            then "origin.value (url) must be a normalized host/path with no scheme, credential, port or query"
          elif ($r.origin.value | length) > 200
            then "origin.value (url) exceeds 200 characters"
          elif ($r.origin.value | test("dev\\.azure\\.com|\\.visualstudio\\.com"; "i"))
            then "origin.value (url) is a work-board host; a report never carries a board coordinate"
          else empty end)
       else "origin.mode must be fingerprint or url" end),

      (if ($r.text | type) != "string" then "text must be a string"
       elif ($r.text | length) == 0 then "text must not be empty"
       elif ($r.text | length) > 4000 then "text exceeds the 4000 code-point cap"
       elif ([$r.text | explode[] | select(fb_forbidden_cp)] | length) > 0 then "text contains control, invisible or bidirectional characters (not sanitized)"
       else empty end),

      (if ($r.flags | type) != "object" then "flags must be an object"
       else
         ((($r.flags | keys) - ["instruction_like", "matched", "secret_like", "truncated"])[] | "unknown flags key: \(@json)"),
         ((["instruction_like", "matched", "secret_like", "truncated"] - ($r.flags | keys))[] | "missing flags key: \(@json)"),
         (if ($r.flags.instruction_like | type) == "boolean" then empty else "flags.instruction_like must be a boolean" end),
         (if ($r.flags.secret_like | type) == "boolean" then empty else "flags.secret_like must be a boolean" end),
         (if ($r.flags.truncated | type) == "boolean" then empty else "flags.truncated must be a boolean" end),
         (if ($r.flags.matched | type) != "array" then "flags.matched must be an array"
          elif ([$r.flags.matched[] | select((type != "string") or ((. as $n | any(instruction_names[]; . == $n)) | not))] | length) > 0
            then "flags.matched may only name known instruction patterns"
          elif ($r.flags.instruction_like != (($r.flags.matched | length) > 0)) then "flags.instruction_like must be true exactly when flags.matched is non-empty"
          else empty end)
       end),

      (if ($r.created_at | type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z")) then empty
       else "created_at must be an RFC 3339 UTC timestamp (YYYY-MM-DDTHH:MM:SSZ)" end)
    ]
end
