#!/usr/bin/env bash
# jq-neutral.sh — the harness's one jq (AB#1054). Sourced, not executed.
#
# jq loads $HOME/.jq into every program it compiles, and a definition there
# replaces a builtin: a ~/.jq holding `def test($re): true;` makes every test()
# a gate runs answer true. `-L` does not stop it, and unsetting HOME does not
# either (jq may fall back to the password database). HOME=/dev/null does, on
# every jq a supported machine has: /dev/null/.jq cannot exist on a POSIX system.
#
# So every jq-using shell file under scripts/, home/hooks/ and home/skills/
# sources this file before its first jq call, and each bare `jq` it runs is the
# function below. jq keeps the caller's stdin, stdout, stderr, working directory
# and exit status; only jq's own HOME changes, never the caller's.
#
# Bash runs this function only for a plain `jq` command word. What reaches the
# binary around it is refused by scripts/validate-config.sh § "jq runs
# HOME-neutral (AB#1054)": `command jq`, `exec jq`, a path to jq, a launcher in
# front of jq (env, xargs, find -exec, timeout, nice, nohup, stdbuf, ...), and a
# child shell (bash -c, sh -c), which does not inherit the function. A presence
# check must be `type -P jq` AND `jq -n true`: `command -v jq` finds this
# function, and so answers "installed" when no jq binary is, and a jq found on
# PATH that cannot run with HOME=/dev/null (a version-manager shim that finds
# its jq through $HOME) fails every call, which a gate would read as "no match".
# When this file is missing, home/hooks/lib.sh and scripts/forge/lib.sh define
# the line below inline; validate-config.sh holds those lines equal to it and
# this file to exactly that one line besides comments.
#
# A projected unit that cannot reach home/hooks/ by its own resolved path
# (scripts/forge/, projected file by file) carries a byte-identical copy; the
# same validate-config section holds every copy equal to home/hooks/jq-neutral.sh.
#
# Running this file is a harmless no-op (it only defines a function), which keeps
# the "every hook is executable" invariant in scripts/validate-config.sh simple.
jq() { HOME=/dev/null command jq "$@"; }
