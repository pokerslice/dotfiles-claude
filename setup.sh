#!/bin/bash
# setup.sh — RETIRED. Use scripts/install.sh.
#
# This script used to wire dotfiles-claude into ~/.claude by making ~/.claude a
# symlink to the repo. That is exactly the source/runtime coupling the new
# install exists to remove, and running it after install.sh would undo the
# projection. Its other steps are actively unsafe by current standards: it
# registered MCP servers with the PAT passed in argv (readable from the process
# table), installed npx packages unpinned (floating on whatever `latest` is at
# launch), and sourced secrets.env (executing a config file).
#
# The body is DELETED rather than guarded so it cannot be resurrected by
# accident or copy-pasted out of; git history has it. This file exists only to
# catch anyone following an old instruction, and is deleted next phase.
#
# Replacement:
#   bash scripts/install.sh            # apply the projection
#   bash scripts/install.sh --check    # verify it

echo "⚠ setup.sh is RETIRED and does nothing — use 'bash scripts/install.sh' instead." >&2
echo "  install.sh projects home/ into a real ~/.claude, keeps runtime state out of git," >&2
echo "  pins the MCP package, and never puts your PAT in the process table." >&2
exit 1
