#!/usr/bin/env bash
# The commands under test are data: their $HOME, $A and ~ must reach the hook unexpanded.
# shellcheck disable=SC2016
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # assert.sh is linted as its own file
source "$HERE/assert.sh"
ENGINE="$HOME/.claude/scripts/cd-guard.sh"

# An inherited GIT_DIR or GIT_WORK_TREE would point the fixture's git calls at
# another repository, so clear git's repository-local variables first.
while IFS= read -r v; do unset "$v"; done < <(git rev-parse --local-env-vars)

# A main checkout with two linked worktrees inside it, as a project keeps them
# under .worktrees, a nested repository inside worktree A, and a directory that
# belongs to no repository.
main="$(mk_repo)"; mkdir -p "$main/app"
git -C "$main" worktree add -q --detach "$main/.worktrees/a"
git -C "$main" worktree add -q --detach "$main/.worktrees/b"
A="$main/.worktrees/a"; B="$main/.worktrees/b"
mkdir -p "$A/app/Libraries" "$B/sub"
git init -q "$A/vendor/pkg"
plain="$(mktemp -d -p "$TMPROOT")"; mkdir "$plain/sub"
topB="$(git -C "$B" rev-parse --show-toplevel)"; topmain="$(git -C "$main" rev-parse --show-toplevel)"

run_hook() { # tool command cwd; sets RC ERR
    ERR="$(jq -n --arg t "$1" --arg c "$2" --arg d "$3" '{tool_name:$t,tool_input:{command:$c},cwd:$d}' \
        | bash "$ENGINE" hook 2>&1 >/dev/null)"; RC=$?
}

# As run_hook, with HOME set to worktree B, so that ~ and $HOME in a command
# under test never reach the real home directory.
run_home() { # tool command cwd; sets RC ERR
    ERR="$(jq -n --arg t "$1" --arg c "$2" --arg d "$3" '{tool_name:$t,tool_input:{command:$c},cwd:$d}' \
        | HOME="$B" bash "$ENGINE" hook 2>&1 >/dev/null)"; RC=$?
}

hook_json() { # command cwd -> hook input on stdout
    jq -n --arg c "$1" --arg d "$2" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}'
}

lines() { printf '%s\n' "$1" | wc -l; }

refusal() { # verb toplevel -> the exact refusal line
    printf 'cd-guard: refused: %s moves this session into another checkout (%s); use git -C <path>, or ( cd <path> && ... ) for a command that must run there' "$1" "$2"
}

assert_ok "the fixture worktrees are distinct top levels" test "$topB" != "$(git -C "$A" rev-parse --show-toplevel)"

# The brief's worked examples, with the cwd in worktree A.
run_hook Bash "cd $B && openspec validate" "$A";            assert_eq "$RC" 2 "a cd into another worktree is refused"
assert_eq "$ERR" "$(refusal cd "$topB")" "the refusal names the target's top level"
run_hook Bash "A=$B; cd \"\$A\" 2>/dev/null || true; git -C \"\$A\" grep x" "$A"; assert_eq "$RC" 2 "the 2026-11-27 incident: a cd through a variable assigned just before is refused"
assert_eq "$ERR" "$(refusal cd "$topB")" "and names worktree B"
run_hook Bash "(cd $main && worktree create x)" "$A";       assert_eq "$RC" 0 "a cd inside a subshell group passes"
run_hook Bash 'cd app/Libraries && ls' "$A";                assert_eq "$RC" 0 "a cd within the same work tree passes"
run_hook Bash "git -C $B status" "$A";                      assert_eq "$RC" 0 "git -C another worktree passes"
run_hook Bash "cd $plain" "$A";                             assert_eq "$RC" 0 "a cd to a directory in no work tree passes"
assert_eq "$ERR" "" "and prints nothing"

# The refusal contract: one line on stderr, nothing on stdout, exit 2 through the shebang.
run_hook Bash "cd $B" "$A"
assert_eq "$(lines "$ERR")" 1 "the refusal is one line"
out="$(hook_json "cd $B" "$A" | bash "$ENGINE" hook 2>/dev/null)"
assert_eq "$out" "" "a refusal prints nothing on stdout"
out="$(hook_json 'cd app' "$A" | bash "$ENGINE" hook 2>&1)"
assert_eq "$out" "" "a pass prints nothing at all"
assert_ok "the hook is executable" test -x "$ENGINE"
hook_json "cd $B" "$A" | "$ENGINE" hook 2>/dev/null
assert_eq "$?" 2 "the hook runs directly through its shebang"
out="$(bash "$ENGINE" bogus 2>&1)"; assert_contains "$out" "usage: cd-guard.sh hook" "an unknown subcommand prints the usage line"
assert_fail "an unknown subcommand exits nonzero" bash "$ENGINE" bogus
assert_fail "no subcommand exits nonzero" bash "$ENGINE"

# Tools: Bash and Monitor run tool_input.command in a shell; every other tool passes.
run_hook Monitor "cd $B && tail -f log" "$A";               assert_eq "$RC" 2 "a Monitor command is checked like a Bash command"
run_hook Read "cd $B" "$A";                                 assert_eq "$RC" 0 "a tool other than Bash or Monitor passes"
run_hook Grep "cd $B" "$A";                                 assert_eq "$RC" 0 "another tool with the same command passes"

# Which other work trees count.
run_hook Bash "pushd $B" "$A";                              assert_eq "$RC" 2 "pushd counts as cd"
assert_eq "$ERR" "$(refusal pushd "$topB")" "and the refusal names pushd"
run_hook Bash "cd $main" "$A";                              assert_eq "$RC" 2 "the main checkout seen from a linked worktree is another checkout"
assert_eq "$ERR" "$(refusal cd "$topmain")" "and is named by its top level"
run_hook Bash 'cd ../..' "$A";                              assert_eq "$RC" 2 "a relative cd up into the main checkout is refused"
run_hook Bash 'cd ../b/sub' "$A";                           assert_eq "$RC" 2 "a relative target resolves against cwd"
run_hook Bash 'cd vendor/pkg' "$A";                         assert_eq "$RC" 2 "a nested repository is another checkout"
run_hook Bash "cd $A/app" "$A/app/Libraries";               assert_eq "$RC" 0 "an absolute target in the same work tree passes"
run_hook Bash "cd $B" "$B/sub";                             assert_eq "$RC" 0 "a cd to the top of the cwd's own work tree passes"
run_hook Bash "cd $B" "$plain";                             assert_eq "$RC" 0 "a cwd in no work tree passes"
run_hook Bash "cd $B" "$plain/sub";                         assert_eq "$RC" 0 "a cwd below a directory in no work tree passes"

# Top level: the start of the command, after && || ; & or a newline, and after
# a keyword or builtin that runs the cd in the same shell.
for c in "true && cd $B" "false || cd $B" "true; cd $B" $'true\ncd '"$B" "sleep 1 & cd $B" \
         "if cd $B; then ls; fi" "{ cd $B; }" "builtin cd $B" "command cd $B" "eval cd $B" "! cd $B" \
         "time cd $B" "while true; do cd $B; done" "cd app && cd $B" "2>/dev/null cd $B" \
         "X=1 cd $B" "case x in x) cd $B;; esac" "(cd app) && cd $B"; do
    run_hook Bash "$c" "$A"; assert_eq "$RC" 2 "top level: $c"
done
# Not top level: a subshell, a substitution, a pipeline element, a list sent to
# the background, a quoted string, a heredoc body, a comment, a function body.
for c in "(cd $B; ls)" "( cd $B && make )" "x=\$(cd $B && pwd)" "echo \"\$(cd $B && pwd)\"" \
         "echo \`cd $B\`" "diff <(cd $B; ls) <(ls)" "cd $B | cat" "true | cd $B" "cd $B &" \
         "cd $B && make &" "bash -c 'cd $B && make'" "echo cd $B" "echo \"cd $B\"" \
         $'cat <<EOF\ncd '"$B"$'\nEOF' "true # cd $B" "f() { cd $B; }" "sudo cd $B" "nohup cd $B" \
         "(true; (cd $B))" "echo \$( (cd $B) )"; do
    run_hook Bash "$c" "$A"; assert_eq "$RC" 0 "not top level: $c"
done
run_hook Bash $'cat <<\'EOF\'\nit\'s a note\nEOF\ncd '"$B" "$A"; assert_eq "$RC" 2 "a heredoc body with an apostrophe does not hide a later cd"
run_hook Bash "x=\"\$(echo \"it's\")\"; cd $B" "$A";        assert_eq "$RC" 2 "a quoted apostrophe inside a quoted substitution does not hide a later cd"
run_hook Bash "git commit -m \"\$(cat <<'EOF'"$'\n'"Use \"it's\" here"$'\n'"EOF"$'\n'")\" && cd $B" "$A"
assert_eq "$RC" 2 "a commit message heredoc inside a quoted substitution does not hide a later cd"
run_hook Bash "echo \$(date) cd $B" "$A";                   assert_eq "$RC" 0 "a word after a substitution is still an argument"

# Options and targets that do not resolve.
run_hook Bash "cd -P -- $B" "$A";                           assert_eq "$RC" 2 "options and -- before the target are skipped"
run_hook Bash "cd -L $B" "$A";                              assert_eq "$RC" 2 "-L before the target is skipped"
for c in 'cd' 'cd -' 'cd 2>/dev/null' "pushd -n $B" 'pushd +1' 'pushd -1' 'pushd' 'popd' 'cd ""' \
         'cd "$OTHER"' "cd \$(echo $B)" "cd \"\$(git -C $B rev-parse --show-toplevel)\"" "cd \`echo $B\`" \
         "cd ${B%/b}/*" "cd ${B%/b}/b?" 'cd ~nobody' 'cd $1' "cd '$B'\$X"; do
    run_hook Bash "$c" "$A"; assert_eq "$RC" 0 "unresolvable or no change: $c"
done
run_hook Bash "cd $TMPROOT/gone" "$A";                      assert_eq "$RC" 0 "a cd to a missing directory passes"; assert_eq "$ERR" "" "and prints nothing"

# Quotes are removed, and only ~, $HOME, ${HOME} and top-level literal
# assignments expand.
run_hook Bash "cd \"$B\"" "$A";                             assert_eq "$RC" 2 "a double-quoted target is read"
run_hook Bash "cd '$B'" "$A";                               assert_eq "$RC" 2 "a single-quoted target is read"
run_hook Bash "cd $main/.worktrees/\\b" "$A";               assert_eq "$RC" 2 "a backslash-escaped target is read"
run_hook Bash "cd $main/.worktrees/\"b\"" "$A";             assert_eq "$RC" 2 "a target quoted in part is read"
run_home Bash 'cd ~' "$A";                                  assert_eq "$RC" 2 "~ expands"
run_home Bash 'cd ~/sub' "$A";                              assert_eq "$RC" 2 "a leading tilde and slash expands"
run_home Bash 'cd "$HOME"' "$A";                            assert_eq "$RC" 2 "\$HOME expands"
run_home Bash 'cd ${HOME}/sub' "$A";                        assert_eq "$RC" 2 "\${HOME} expands"
run_home Bash 'cd "~"' "$A";                                assert_eq "$RC" 0 "a quoted ~ does not expand"
run_home Bash "cd '\$HOME'" "$A";                           assert_eq "$RC" 0 "a single-quoted \$HOME does not expand"
run_home Bash 'cd "$HOMEDIR"' "$A";                         assert_eq "$RC" 0 "a longer name that starts with HOME does not expand"
run_hook Bash "A=\"$B\"; cd \$A" "$A";                      assert_eq "$RC" 2 "a double-quoted assignment is read"
run_hook Bash "A=$B && cd \"\${A}\"" "$A";                  assert_eq "$RC" 2 "\${NAME} expands"
run_hook Bash "export A=$B; cd \"\$A\"" "$A";               assert_eq "$RC" 2 "an assignment after export is read"
run_hook Bash "A=$main; cd \"\$A/.worktrees/b\"" "$A";      assert_eq "$RC" 2 "a variable followed by more path is read"
run_hook Bash "R=$main; A=\$R/.worktrees/b; cd \"\$A\"" "$A"; assert_eq "$RC" 2 "an assignment built from a known variable is read"
run_home Bash 'A=~/sub; cd "$A"' "$A";                      assert_eq "$RC" 2 "a tilde at the start of an assignment expands"
run_hook Bash "A=../b; cd \"\$A\"" "$A";                    assert_eq "$RC" 2 "a relative assignment resolves against cwd"
run_hook Bash 'A=app/Libraries; cd "$A"' "$A";              assert_eq "$RC" 0 "an assignment within the same work tree passes"
for c in "(A=$B); cd \"\$A\"" "A=$B cd \"\$A\"" "A=$B; A=\$(pwd); cd \"\$A\"" "A=$B; A+=/x; cd \"\$A\"" \
         "A=$B | true; cd \"\$A\"" "A=$B; A=(x); cd \"\$A\"" "A='\$X'; cd \"\$A\"" "B=$B; cd \"\$A\""; do
    run_hook Bash "$c" "$A"; assert_eq "$RC" 0 "not a known literal value: $c"
done

# The command is read, never run.
marker="$TMPROOT/evaluated"
run_hook Bash "cd \"\$(touch $marker)\" && cd \`touch $marker\` && cd $plain" "$A"
assert_eq "$RC" 0 "a target spelled as a command substitution does not resolve"
assert_nofile "$marker" "and no part of the command runs"

# A command the parser cannot read passes.
run_hook Bash "cd $B 'unclosed" "$A";                       assert_eq "$RC" 0 "an unterminated quote passes"
run_hook Bash "(cd app; cd $B" "$A";                        assert_eq "$RC" 0 "an unclosed group passes"

# Internal failures pass silently.
ERR="$(printf 'not json' | bash "$ENGINE" hook 2>&1)";      assert_eq "$?" 0 "unparsable input passes"; assert_eq "$ERR" "" "and prints nothing"
ERR="$(printf 'not json cd /x' | bash "$ENGINE" hook 2>&1)"; assert_eq "$?" 0 "unparsable input holding cd passes"; assert_eq "$ERR" "" "and prints nothing"
ERR="$(printf '["cd %s"]' "$B" | bash "$ENGINE" hook 2>&1)"; assert_eq "$?" 0 "JSON that is not an object passes"; assert_eq "$ERR" "" "and prints nothing"
ERR="$(jq -n --arg c "cd $B" --arg d "$A" '{tool_name:"Bash",tool_input:$c,cwd:$d}' | bash "$ENGINE" hook 2>&1)"
assert_eq "$?" 0 "a tool_input that is not an object passes"; assert_eq "$ERR" "" "and prints nothing"
ERR="$(jq -n --arg c "cd $B" '{tool_name:"Bash",tool_input:{command:$c}}' | bash "$ENGINE" hook 2>&1)"
assert_eq "$?" 0 "input without a cwd passes"; assert_eq "$ERR" "" "and prints nothing"
ERR="$(printf '' | bash "$ENGINE" hook 2>&1)";              assert_eq "$?" 0 "empty input passes"; assert_eq "$ERR" "" "and prints nothing"
nojq="$TMPROOT/nojq"; mkdir "$nojq"
for t in git awk; do ln -s "$(command -v "$t")" "$nojq/$t"; done
ERR="$(hook_json "cd $B" "$A" | PATH="$nojq" "$BASH" "$ENGINE" hook 2>&1)"; assert_eq "$?" 0 "a missing jq passes"; assert_eq "$ERR" "" "and prints nothing"
badgit="$TMPROOT/badgit"; mkdir "$badgit"
for t in jq awk; do ln -s "$(command -v "$t")" "$badgit/$t"; done
printf '#!/bin/sh\necho "fatal: broken" >&2\nexit 128\n' > "$badgit/git"; chmod +x "$badgit/git"
ERR="$(hook_json "cd $B" "$A" | PATH="$badgit" "$BASH" "$ENGINE" hook 2>&1)"; assert_eq "$?" 0 "a failing git call passes"; assert_eq "$ERR" "" "and prints nothing"
run_hook Bash "cd $B" "$TMPROOT/gone";                      assert_eq "$RC" 0 "a cwd that does not exist passes"; assert_eq "$ERR" "" "and prints nothing"

# Known false positive, documented in the script header: the rule reads each
# cd alone, so leaving and coming back in one command is still refused.
run_hook Bash "cd $B && ls; cd $A" "$A";                    assert_eq "$RC" 2 "known false positive: a cd that comes back in the same command"
# Known gaps, documented in the script header.
run_hook Bash "eval \"cd $B\"" "$A";                        assert_eq "$RC" 0 "known gap: eval with a quoted string is not followed"
run_hook Bash "f() { cd $B; }; f" "$A";                     assert_eq "$RC" 0 "known gap: a function defined and called is not followed"

finish
