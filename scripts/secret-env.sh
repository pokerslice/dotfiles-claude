#!/usr/bin/env bash
# secret-env.sh — print the value of ONE variable from ~/.claude/secrets.env.
#
# Exists so nobody has to put `set -a; . ~/.claude/secrets.env; set +a` in a
# shell rc. That line has two problems: it EXECUTES the file (a config file
# becomes an arbitrary-code-execution sink, re-run at every shell start), and it
# exports every secret in it into the environment of every process the shell
# ever spawns. This prints one requested value, parsed — never executed.
#
# Usage:
#   bash scripts/secret-env.sh AZURE_DEVOPS_PAT
#
# In a shell rc, export just the one variable the MCP server needs:
#   export AZURE_DEVOPS_PAT="$(bash ~/git/dotfiles-claude/scripts/secret-env.sh AZURE_DEVOPS_PAT)"
#
# Exit codes: 0 found · 1 usage · 2 no secrets file · 3 key not present.
set -euo pipefail

SECRETS_FILE="${SECRETS_FILE:-$HOME/.claude/secrets.env}"

if [ "$#" -ne 1 ] || [ -z "${1:-}" ]; then
  echo "usage: secret-env.sh <VARIABLE_NAME>   (reads $SECRETS_FILE)" >&2
  exit 1
fi
key="$1"

if [ ! -f "$SECRETS_FILE" ]; then
  echo "secret-env.sh: no such file: $SECRETS_FILE" >&2
  exit 2
fi

# Same parser as scripts/install.sh's read_env_value, deliberately duplicated:
# this script must stay standalone and sourcing install.sh to get one function
# would drag its whole preamble (and REPO_DIR resolution) into a shell rc.
# Keep the two in sync — tests/harness/secret-env.bats pins the behaviour.
found=0
value=''
while IFS= read -r line || [ -n "$line" ]; do
  line="${line%$'\r'}"
  while :; do
    case "$line" in
      ' '*|$'\t'*) line="${line#?}" ;;
      *) break ;;
    esac
  done
  case "$line" in
    ''|'#'*) continue ;;
  esac
  line="${line#export }"
  [ "${line%%=*}" = "$key" ] || continue
  found=1
  value="${line#*=}"
  case "$value" in
    \"*) value="${value#\"}"; value="${value%%\"*}" ;;
    \'*) value="${value#\'}"; value="${value%%\'*}" ;;
    *)
      case "$value" in
        *[[:space:]]#*) value="${value%%[[:space:]]#*}" ;;
      esac
      while :; do
        case "$value" in
          *' '|*$'\t') value="${value%?}" ;;
          *) break ;;
        esac
      done
      ;;
  esac
done <"$SECRETS_FILE"

if [ "$found" -eq 0 ]; then
  echo "secret-env.sh: '$key' is not set in $SECRETS_FILE" >&2
  exit 3
fi

printf '%s\n' "$value"
