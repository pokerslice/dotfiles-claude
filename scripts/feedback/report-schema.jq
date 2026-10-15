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

def keyset: ["schema", "harness", "class", "context", "origin", "text", "flags", "created_at"];
def ident: type == "string" and test("^[a-z0-9][a-z0-9_-]{0,63}$");
def hexn($n): type == "string" and test("^[0-9a-f]{" + ($n | tostring) + "}$");
def instruction_names: ["ignore-instructions", "role-reassignment", "prompt-markup", "delimiter-sequence", "command-execution", "approval-claim", "exfiltration"];
# Code points the sanitizer removes: C0 except LF, DEL, C1, ALM, LRM/RLM,
# LS/PS and the bidi embeddings/overrides, and the bidi isolates.
def forbidden_cp:
  . < 10 or (. > 10 and . < 32) or (. >= 127 and . <= 159)
  or . == 1564 or . == 8206 or . == 8207
  or (. >= 8232 and . <= 8238) or (. >= 8294 and . <= 8297);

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
         (if ($r.harness.version | type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$")) then empty
          else "harness.version must match ^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$" end),
         (if $r.harness.sha == null or ($r.harness.sha | hexn(40)) then empty
          else "harness.sha must be 40 lowercase hex characters or null" end)
       else empty end),

      (if ($r.class | type == "string") and ($r.class as $c | any(["question", "bug", "feature", "friction"][]; . == $c)) then empty
       else "class must be one of question|bug|feature|friction" end),

      (if ($r.context | type) != "object" then "context must be an object"
       else
         ((($r.context | keys) - ["skill", "phase"])[] | "unknown context key: \(@json)"),
         (if ($r.context.skill | ident) then empty else "context.skill must match ^[a-z0-9][a-z0-9_-]{0,63}$" end),
         (if ($r.context.phase | ident) then empty else "context.phase must match ^[a-z0-9][a-z0-9_-]{0,63}$" end)
       end),

      (if $r.origin == null then empty
       elif ($r.origin | type) != "object" then "origin must be null or an object"
       elif (($r.origin | keys) != ["mode", "value"]) then "origin must have exactly the keys mode and value"
       elif $r.origin.mode == "fingerprint" then
         (if ($r.origin.value | hexn(64)) then empty else "origin.value (fingerprint) must be 64 lowercase hex characters" end)
       elif $r.origin.mode == "url" then
         (if ($r.origin.value | type == "string" and test("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(/[A-Za-z0-9._~-]+)+$")) then empty
          else "origin.value (url) must be a normalized host/path with no scheme, credential, port or query" end)
       else "origin.mode must be fingerprint or url" end),

      (if ($r.text | type) != "string" then "text must be a string"
       elif ($r.text | length) == 0 then "text must not be empty"
       elif ($r.text | length) > 4000 then "text exceeds the 4000 code-point cap"
       elif ([$r.text | explode[] | select(forbidden_cp)] | length) > 0 then "text contains control or bidirectional characters (not sanitized)"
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

      (if ($r.created_at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) then empty
       else "created_at must be an RFC 3339 UTC timestamp (YYYY-MM-DDTHH:MM:SSZ)" end)
    ]
end
