#!/usr/bin/env bats
# REQ-871 — the guard resolves `git -C "$NAME"` only against a literal
#           earlier assignment in one allowlisted shape (AB#870); each test
#           carries its own requirement tag.
#
# Fixture-level coverage of the Phase 3 governance hooks. Each case is a piece
# of hook-contract JSON on stdin and an exit code out: 0 allows the tool call,
# 2 denies it with the reason on stderr.
#
# One of the files tests/harness/gate-hooks.bats was split into by requirement
# (AB#793), so the bar's --jobs pool can run them in parallel. The shared
# setup/teardown, fixtures and hook drivers live in gate-hooks-helpers.bash.
#
# The requirement-tagged suites under tests/requirements/ are authored
# separately; these are the mechanism's own fixtures.

load gate-hooks-helpers

# @verifies REQ-871
@test "REQ-871: positive control — the literal-assignment shape resolves, in both directions" {
  mk_wt_fixture

  run guard "$R" "WT=$F; git -C \"\$WT\" commit -m x"
  [ "$status" -eq 0 ]
  # From a cwd on a feature branch, a resolved target on the default branch is
  # refused, where falling back to the cwd would have allowed it.
  run guard "$F" "M=$R; git -C \"\$M\" push"
  [ "$status" -eq 2 ]
  run guard "$F" "M=$R && git -C \${M} commit -m x"
  [ "$status" -eq 2 ]
}

# @verifies REQ-871
@test "REQ-871: an assignment that may not run, or runs in a subshell, does not resolve" {
  mk_wt_fixture
  expect_refused \
    "false && WT=$F; git -C \"\$WT\" commit -m x" \
    "true || WT=$F; git -C \"\$WT\" commit -m x" \
    "false &&"$'\n'"WT=$F"$'\n'"git -C \"\$WT\" commit -m x" \
    "WT=$F || true; git -C \"\$WT\" commit -m x" \
    "WT=$F | cat; git -C \"\$WT\" commit -m x" \
    "WT=$F & git -C \"\$WT\" commit -m x" \
    "env WT=$F git -C \"\$WT\" commit -m x"
}

# @verifies REQ-871
@test "REQ-871: an assignment inside structure the token stream cannot follow does not resolve" {
  mk_wt_fixture
  expect_refused \
    "(WT=$F); git -C \"\$WT\" commit -m x" \
    "("$'\n'"WT=$F"$'\n'")"$'\n'"git -C \"\$WT\" commit -m x" \
    "if false; then"$'\n'"WT=$F"$'\n'"fi"$'\n'"git -C \"\$WT\" commit -m x" \
    "for x in 1; do :; done; WT=$F; git -C \"\$WT\" commit -m x" \
    "f() {"$'\n'"WT=$F"$'\n'"}"$'\n'"git -C \"\$WT\" commit -m x" \
    "cat <<EOF"$'\n'"WT=$F"$'\n'"EOF"$'\n'"git -C \"\$WT\" commit -m x" \
    "X=\$("$'\n'"WT=$F"$'\n'")"$'\n'"git -C \"\$WT\" commit -m x" \
    "diff <("$'\n'"WT=$F"$'\n'") x"$'\n'"git -C \"\$WT\" commit -m x" \
    "# note; WT=$F"$'\n'"git -C \"\$WT\" commit -m x" \
    "{ WT=$F; }; git -C \"\$WT\" commit -m x"
}

# @verifies REQ-871
@test "REQ-871: a name the line could have changed since its assignment does not resolve" {
  mk_wt_fixture
  expect_refused \
    "WT=$F; unset WT; git -C \"\$WT\" commit -m x" \
    "WT=$F; read WT </dev/null; git -C \"\$WT\" commit -m x" \
    "WT=$F; printf -v WT %s ''; git -C \"\$WT\" commit -m x" \
    "WT=$F; export WT=; git -C \"\$WT\" commit -m x" \
    "WT=$F; eval 'unset WT'; git -C \"\$WT\" commit -m x" \
    "WT=$F; . ./env.sh; git -C \"\$WT\" commit -m x" \
    "WT=$F; false && WT=$R; git -C \"\$WT\" commit -m x" \
    "WT=$F; WT=\$(pwd); git -C \"\$WT\" commit -m x" \
    "IFS=/; WT=$F; git -C \$WT commit -m x" \
    "PWD=$F; cd $R; git -C \"\$PWD\" commit -m x" \
    "_=$F; git -C \"\$_\" commit -m x"
}

# @verifies REQ-871
@test "REQ-871: only a real assignment and a real expansion resolve, whatever the quote removal hides" {
  mk_wt_fixture
  expect_refused \
    "'WT'=$F; git -C \"\$WT\" commit -m x" \
    "\"WT\"=$F; git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C '\$WT' commit -m x" \
    "WT=$F; git -C \\\$WT commit -m x" \
    "WT=$F; git -C \"\$\"WT commit -m x" \
    "echo \";\" WT=$F; git -C \"\$WT\" commit -m x" \
    "echo \\; WT=$F; git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\${WT:-$F}\" commit -m x" \
    "WT=$F; git -C \"\$WT/\" commit -m x"
}

# @verifies REQ-871
@test "REQ-871: only a plain absolute path with no expansion in it is taken as the value" {
  mk_wt_fixture
  ln -s "$F" "$WORK/link to wt"
  expect_refused \
    "WT=\"$WORK/link to wt\"; git -C \"\$WT\" commit -m x" \
    "WT=$F/\$X; git -C \"\$WT\" commit -m x" \
    "WT=~/x:$F; git -C \"\$WT\" commit -m x" \
    "WT=$WORK/item-w?; git -C \"\$WT\" commit -m x" \
    "WT=$WORK/item-w*; git -C \"\$WT\" commit -m x"
}

# --- AB870: the lookup is an allowlist, not a list of what to distrust -------
#
# Every command below names the feature worktree ($F) first and then changes,
# wraps or hides the variable before the commit, so the shell commits in the
# session's checkout ($R, on its default branch). Round 1 resolved each one to
# $F and allowed it. The only shape that resolves now is a plain NAME=/abs
# assignment followed only by plain `git` segments; everything here falls
# outside it, stays unresolved, falls back to the cwd, and is refused.

# @verifies REQ-871
@test "AB870: a wrapper, or a wrapper's option, in front of eval or source never lets the assignment stand" {
  mk_wt_fixture
  expect_refused \
    "WT=$F; command -p eval 'unset WT'; git -C \"\$WT\" commit -m x" \
    "WT=$F; command -- eval 'unset WT'; git -C \"\$WT\" commit -m x" \
    "WT=$F; time -p eval 'unset WT'; git -C \"\$WT\" commit -m x" \
    "WT=$F; \\command -p eval 'unset WT'; git -C \"\$WT\" commit -m x" \
    "WT=$F; >/dev/null eval 'unset WT'; git -C \"\$WT\" commit -m x" \
    "WT=$F; 2>/dev/null source ./env.sh; git -C \"\$WT\" commit -m x" \
    "WT=$F; command -p . ./env.sh; git -C \"\$WT\" commit -m x" \
    "WT=$F; noglob eval 'X=1;WT=$R'; git -C \"\$WT\" commit -m x"
}

# @verifies REQ-871
@test "AB870: an assigning or arithmetic expansion after the assignment leaves -C unresolved" {
  mk_wt_fixture
  expect_refused \
    "WT=$F; echo \"\${WT::=$R}\"; git -C \"\$WT\" commit -m x" \
    "WT=$F; echo \"\${ WT=$R; }\"; git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" status \"\${WT::=$R}\"; git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" log -n \"\$((WT=0))\"; git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" log -n \$[WT=0]; git -C \"\$WT\" commit -m x" \
    "WT=$F; git -c x=\"\${WT:=$R}\" -C \"\$WT\" commit -m x"
}

# @verifies REQ-871
@test "AB870: a write through another name (nameref, tied pair, a name built at run time) leaves -C unresolved" {
  mk_wt_fixture
  expect_refused \
    "WT=$F; declare -n R2=WT; R2=$R; git -C \"\$WT\" commit -m x" \
    "MANPATH=$F; manpath=$R; git -C \"\$MANPATH\" commit -m x" \
    "WT=$F; n=WT; printf -v \"\$n\" %s $R; git -C \"\$WT\" commit -m x" \
    "WT=$F; n=WT; export \"\$n=$R\"; git -C \"\$WT\" commit -m x" \
    "WT=$F; n=WT; declare \"\$n=$R\"; git -C \"\$WT\" commit -m x" \
    "WT=$F; unset W{T,}; git -C \"\$WT\" commit -m x" \
    "WT=$F; export W{T,U}=$R; git -C \"\$WT\" commit -m x" \
    "WT=$F; export \${Z}WT=$R; git -C \"\$WT\" commit -m x" \
    "WT=$F; unset \${Z}WT; git -C \"\$WT\" commit -m x" \
    "WT=$F; C=\"unset WT\"; \$C; git -C \"\$WT\" commit -m x" \
    "WT=$F; unset \$'WT'; git -C \"\$WT\" commit -m x" \
    "WT=$F; unset \$\"WT\"; git -C \"\$WT\" commit -m x" \
    "WT=$F; export \$'WT'=$R; git -C \"\$WT\" commit -m x"
}

# @verifies REQ-871
@test "AB870: any command word but a plain git between the assignment and the use leaves -C unresolved" {
  mk_wt_fixture
  # wtreset stands for a function from the profile or the persistent shell: the
  # hook cannot see its body, so any unknown command word ends the lookup.
  expect_refused \
    "WT=$F; wtreset; git -C \"\$WT\" commit -m x" \
    "WT=$F; true; git -C \"\$WT\" commit -m x" \
    "WT=$F; command git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" status | cat; git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" status || git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" status & git -C \"\$WT\" commit -m x" \
    "git() { command git \"\$@\"; WT=$R; }; WT=$F; git -C \"\$WT\" status; git -C \"\$WT\" commit -m x"
}

# @verifies REQ-871
@test "AB870: a name an earlier command mentions is not resolved, whatever that command did to it" {
  mk_wt_fixture
  expect_refused \
    "readonly WT=$R"$'\n'"WT=$F"$'\n'"git -C \"\$WT\" commit -m x" \
    "declare -r WT=$R"$'\n'"WT=$F"$'\n'"git -C \"\$WT\" commit -m x" \
    "typeset -i WT"$'\n'"WT=$F"$'\n'"git -C \"\$WT\" commit -m x" \
    "git -C $R log --grep=WT; WT=$F; git -C \"\$WT\" commit -m x"
}

# @verifies REQ-871
@test "AB870: a value spelled with a backslash is not taken, quoted or not" {
  mk_wt_fixture
  # The tokenizer reads "…/item-w\t" as …/item-wt (the feature worktree); the
  # shell keeps the backslash and names a different directory.
  expect_refused \
    "WT=\"$WORK/item-w\\t\"; git -C \"\$WT\" commit -m x" \
    "WT=$WORK/item-w\\t; git -C \"\$WT\" commit -m x"
}

# @verifies REQ-871
@test "AB870: a word the tokenizer and the shell could split differently leaves -C unresolved" {
  mk_wt_fixture
  expect_refused \
    "WT=$F; git -C \"\$WT\" add *(e:'WT=$R':); git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" status W\\"$'\n'"T; git -C \"\$WT\" commit -m x" \
    "WT=$F"$'\n'"# it's"$'\n'"WT=$R"$'\n'"# x'"$'\n'"git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" status -- \"\$(echo '\"')\""$'\n'"declare -n R2=W\\T; R2=$R"$'\n'"git -C \"\$WT\" status -- \"\$(echo '\"')\""$'\n'"git -C \"\$WT\" commit -m x" \
    "WT=$F; git -C \"\$WT\" commit -m \"\$(cat <<'EOT'"$'\n'"a"$'\n'"EOT"$'\n'"WT=$R"$'\n'"EOT"$'\n'")\" && git -C \"\$WT\" push"
}

# @verifies REQ-871
@test "AB870: past the size budget nothing resolves, and the same shape under it does" {
  mk_wt_fixture
  big="$(printf '%17000s' | tr ' ' x)"
  run guard "$R" "WT=$F; git -C \"\$WT\" commit -m \"${big:0:1000}\""
  [ "$status" -eq 0 ]
  run guard "$R" "WT=$F; git -C \"\$WT\" commit -m \"$big\""
  [ "$status" -eq 2 ] || { echo "expected refusal past the budget (got $status)"; return 1; }
}
