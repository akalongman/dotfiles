#!/usr/bin/env bash
# Tests for ~/bin/yadm-stage-settings: it stages a filtered settings.json
# straight into the index, never writes the live file, saves the MCP
# approval list through mcp-approvals export when the private dotfiles exist,
# and leaves out every permission rule that names a term of the private name
# list, saving those rules in the private dotfiles.
# Each case runs with HOME at a throwaway git repository holding a fixture
# settings.json, a fake ~/.dotfiles-private/home/bin/mcp-approvals and a name
# list of its own (~/.secrets/dotfiles-denylist, the one term acmecorp).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # assert.sh is linted as its own file
source "$HERE/assert.sh"
SCRIPT="$HOME/bin/yadm-stage-settings"

# An inherited GIT_DIR or GIT_WORK_TREE would point the fixture's git calls at
# another repository, so clear git's repository-local variables first.
while IFS= read -r v; do unset "$v"; done < <(git rev-parse --local-env-vars)
unset MCP_SETTINGS_FILE MCP_APPROVALS_FILE DOTFILES_GUARD_DENYLIST

assert_not_contains() { # haystack needle msg
    case "$1" in
        *"$2"*) _fail "$3 (unexpectedly found '$2')" ;;
        *) _pass ;;
    esac
}

H="$(mktemp -d -p "$TMPROOT")"
git init -q "$H"
mkdir -p "$H/.claude" "$H/bin" "$H/.secrets"
# The fake records the settings file it was handed and its arguments, and
# exits with the status in $HOME/fake_rc (0 when absent).
fake_private() { # (re)creates the fake private dotfiles with their mcp-approvals
    mkdir -p "$H/.dotfiles-private/home/bin"
    cat >"$H/.dotfiles-private/home/bin/mcp-approvals" <<'FAKE'
#!/bin/sh
printf '%s %s\n' "${MCP_SETTINGS_FILE:-unset}" "$*" >>"$HOME/calls"
exit "$(cat "$HOME/fake_rc" 2>/dev/null || echo 0)"
FAKE
    chmod 755 "$H/.dotfiles-private/home/bin/mcp-approvals"
}
fake_private
ln -s ../.dotfiles-private/home/bin/mcp-approvals "$H/bin/mcp-approvals"
printf 'acmecorp\n' >"$H/.secrets/dotfiles-denylist"
jq . >"$H/.claude/settings.json" <<'JSON'
{"permissions":{"allow":["Bash(ls)"]},"autoMode":{"x":1},"enabledMcpjsonServers":["alpha"],"disabledMcpjsonServers":["beta"]}
JSON

OUT="" ERR="" RC=0
run_stage() { # [args...]; sets OUT ERR RC; LISTVAR names another name list
    HOME="$H" DOTFILES_GUARD_DENYLIST="${LISTVAR:-}" bash "$SCRIPT" "$@" >"$H/out" 2>"$H/err"
    RC=$?
    OUT="$(cat "$H/out")"
    ERR="$(cat "$H/err")"
}
staged() { git -C "$H" ls-files -s -- .claude/settings.json; }
# Clears the index entry so the next case starts from nothing staged; the
# staged blob differs from the work tree by design, so `git rm --cached`
# would refuse.
unstage() {
    git -C "$H" update-index --force-remove -- .claude/settings.json
    assert_eq "$(staged)" "" "the fixture index is empty before the next case"
}

ino="$(stat -c %i "$H/.claude/settings.json")"
sha="$(sha256sum <"$H/.claude/settings.json")"
run_stage; assert_eq "$RC" 0 "stages"
assert_eq "$(git -C "$H" show :.claude/settings.json | jq -c 'keys')" '["permissions"]' "the three keys are gone from the blob"
assert_eq "$(git -C "$H" show :.claude/settings.json | jq -c .permissions)" '{"allow":["Bash(ls)"]}' "other keys staged as they are"
assert_eq "$(staged | cut -d' ' -f1)" 100644 "staged as a regular file"
assert_eq "$(jq -c keys "$H/.claude/settings.json")" '["autoMode","disabledMcpjsonServers","enabledMcpjsonServers","permissions"]' "live file untouched"
assert_eq "$(sha256sum <"$H/.claude/settings.json")" "$sha" "live file byte-identical"
assert_eq "$(stat -c %i "$H/.claude/settings.json")" "$ino" "live inode untouched"
assert_contains "$(cat "$H/calls")" "export" "export ran"; assert_not_contains "$(cat "$H/calls")" "$H/.claude/settings.json" "export read the snapshot, not the live file"
assert_not_contains "$(cat "$H/calls")" "unset" "export was handed a settings file"
assert_contains "$OUT" "staged .claude/settings.json without autoMode and the MCP server lists (live file untouched)" "final line"

echo 1 >"$H/fake_rc"; unstage
run_stage; assert_eq "$RC" 0 "a failing export still stages"; assert_contains "$ERR" "warning: mcp-approvals export failed (exit 1)" "warned"
assert_eq "$(git -C "$H" show :.claude/settings.json | jq -c 'keys')" '["permissions"]' "the blob is staged after a failing export"
rm -f "$H/fake_rc"

unstage
rm "$H/bin/mcp-approvals"; run_stage; assert_eq "$RC" 1 "private repo present but no resolving script aborts"
assert_contains "$ERR" "run link.sh first" "the fix is named"
assert_eq "$(staged)" "" "nothing staged after the abort"
cp "$H/.dotfiles-private/home/bin/mcp-approvals" "$H/bin/mcp-approvals"; run_stage; assert_eq "$RC" 1 "a plain-file script aborts"
assert_eq "$(staged)" "" "nothing staged after the plain-file abort"
rm "$H/bin/mcp-approvals"; ln -s ../.dotfiles-private/home/bin/mcp-approvals "$H/bin/mcp-approvals"

: >"$H/calls"
rm -r "$H/.dotfiles-private"; run_stage; assert_eq "$RC" 0 "no private repo: silent"; assert_not_contains "$ERR" "warning" "no warning"
assert_eq "$(cat "$H/calls")" "" "no export without the private repo"

unstage
printf '{}' >"$H/.claude/settings.json"; run_stage; assert_eq "$RC" 1 "an empty object is refused before staging"
assert_eq "$(staged)" "" "nothing staged for an empty object"
printf '{"autoMode":{}}' >"$H/.claude/settings.json"; run_stage; assert_eq "$RC" 1 "an object of local keys only is refused"
printf 'not json' >"$H/.claude/settings.json"; run_stage; assert_eq "$RC" 1 "invalid JSON is refused"
assert_eq "$(staged)" "" "nothing staged for invalid JSON"

# --- rules that name a term of the private name list stay local -------------
# The push guard refuses a listed term anywhere in what a push publishes, so
# a rule that names one must not reach the staged copy: found at push time,
# the cure is a history rewrite. A term matches as in the guard: a fixed
# string, any case, not touched by an ASCII letter or digit.
unstage
fake_private
SAVED="$H/.dotfiles-private/home/.claude/settings-local-rules.json"
jq . >"$H/.claude/settings.json" <<'JSON'
{"permissions":{"allow":["Bash(ls)","Bash(cfx acmecorp zones list *)","Bash(cfx acmecorporation zones list *)","Bash(x ACMECORP_API_URL)"],"ask":["Bash(acmecorp-tool push:*)","Bash(git push:*)"],"deny":["Read(~/.config/acmecorp/**)"],"defaultMode":"auto"},"autoMode":{"x":1}}
JSON
sha="$(sha256sum <"$H/.claude/settings.json")"
run_stage; assert_eq "$RC" 0 "stages with rules that name a listed term"
blob() { git -C "$H" show :.claude/settings.json; }
assert_eq "$(blob | jq -c .permissions.allow)" '["Bash(ls)","Bash(cfx acmecorporation zones list *)"]' "allow rules with a listed term are left out, a longer word that contains it is not"
assert_eq "$(blob | jq -c .permissions.ask)" '["Bash(git push:*)"]' "an ask rule with a listed term is left out"
assert_eq "$(blob | jq -c .permissions.deny)" '[]' "a deny rule with a listed term is left out"
assert_eq "$(blob | jq -c .permissions.defaultMode)" '"auto"' "the other permission keys are staged as they are"
assert_eq "$(blob | jq -c 'has("autoMode")')" 'false' "the local keys still leave"
assert_eq "$(sha256sum <"$H/.claude/settings.json")" "$sha" "the live file keeps its rules, byte-identical"
assert_contains "$OUT" "kept 4 rules local" "says how many rules stayed local"
assert_not_contains "$OUT$ERR" "acmecorp" "never prints a term or a rule that holds one"
assert_eq "$(jq -c . "$SAVED")" '{"allow":["Bash(cfx acmecorp zones list *)","Bash(x ACMECORP_API_URL)"],"ask":["Bash(acmecorp-tool push:*)"],"deny":["Read(~/.config/acmecorp/**)"]}' "the local rules are saved in the private dotfiles, list by list"
assert_contains "$OUT" "$SAVED" "names the saved file, so it gets committed"

# A second run with nothing changed leaves the saved file alone.
ino="$(stat -c %i "$SAVED")"; unstage
run_stage; assert_eq "$(stat -c %i "$SAVED")" "$ino" "an unchanged set of local rules is not written again"
assert_not_contains "$OUT" "$SAVED" "and is not announced again"

# The list can be named by the variable the guard reads.
unstage; printf '# other list\n\n  widgetco  \r\n' >"$H/other-list"
jq . >"$H/.claude/settings.json" <<'JSON'
{"permissions":{"allow":["Bash(ls)","Bash(cfx widgetco zones list *)"]}}
JSON
LISTVAR="$H/other-list" run_stage; assert_eq "$RC" 0 "stages with the list named by DOTFILES_GUARD_DENYLIST"
assert_eq "$(blob | jq -c .permissions.allow)" '["Bash(ls)"]' "the variable's list decides, comments and blanks skipped, spaces and CR dropped"
assert_eq "$(jq -c . "$SAVED")" '{"allow":["Bash(cfx widgetco zones list *)"],"ask":[],"deny":[]}' "the saved file follows the live rules"

# A rule that left the live file leaves the saved file too.
unstage
jq . >"$H/.claude/settings.json" <<'JSON'
{"permissions":{"allow":["Bash(ls)"]}}
JSON
run_stage; assert_eq "$RC" 0 "stages when no rule names a term"
assert_eq "$(jq -c . "$SAVED")" '{"allow":[],"ask":[],"deny":[]}' "the saved file is emptied when the last local rule is gone"
assert_not_contains "$OUT" "kept" "no count line when nothing stayed local"

# A term outside the three lists cannot be filtered away: refuse.
unstage
jq . >"$H/.claude/settings.json" <<'JSON'
{"permissions":{"allow":["Bash(ls)"]},"env":{"REGION":"acmecorp"}}
JSON
run_stage; assert_eq "$RC" 1 "a listed term outside the permission rules is refused"
assert_contains "$ERR" "outside the permission rules" "the refusal says where the term is"
assert_eq "$(staged)" "" "nothing staged after the refusal"
assert_not_contains "$OUT$ERR" "acmecorp" "the refusal does not print the term"

# With the private dotfiles present the list is required; a broken list is
# an error, as in the guard.
jq . >"$H/.claude/settings.json" <<'JSON'
{"permissions":{"allow":["Bash(ls)","Bash(cfx acmecorp zones list *)"]}}
JSON
mv "$H/.secrets/dotfiles-denylist" "$H/list.aside"
run_stage; assert_eq "$RC" 1 "a missing list beside the private dotfiles is refused"
assert_contains "$ERR" "name list" "the refusal names the list"
assert_eq "$(staged)" "" "nothing staged without the list"
printf '# nothing here\n\n' >"$H/.secrets/dotfiles-denylist"
run_stage; assert_eq "$RC" 1 "a list without terms is refused"
printf 'ab\n' >"$H/.secrets/dotfiles-denylist"
run_stage; assert_eq "$RC" 1 "a term shorter than 3 characters is refused"
assert_eq "$(staged)" "" "nothing staged with a broken list"

# A public clone on its own has no private dotfiles and no list.
rm "$H/.secrets/dotfiles-denylist"; rm -r "$H/.dotfiles-private"
run_stage; assert_eq "$RC" 0 "no private dotfiles and no list: stages as before"
assert_eq "$(blob | jq -c .permissions.allow)" '["Bash(ls)","Bash(cfx acmecorp zones list *)"]' "without a list nothing is left out"

# --- --restore-local-rules puts the saved rules back into the live file -----
# The staged copy is what another machine receives, so the rules that stayed
# local come back from the private dotfiles.
unstage; fake_private; mv "$H/list.aside" "$H/.secrets/dotfiles-denylist"
jq . >"$H/.claude/settings.json" <<'JSON'
{"permissions":{"allow":["Bash(ls)"],"deny":["Read(~/.config/acmecorp/**)"]},"autoMode":{"x":1}}
JSON
mkdir -p "$(dirname "$SAVED")"
printf '%s\n' '{"allow":["Bash(cfx acmecorp zones list *)"],"ask":["Bash(acmecorp-tool push:*)"],"deny":["Read(~/.config/acmecorp/**)"]}' >"$SAVED"
run_stage --restore-local-rules; assert_eq "$RC" 0 "restore exits zero"
assert_eq "$(jq -c .permissions "$H/.claude/settings.json")" '{"allow":["Bash(ls)","Bash(cfx acmecorp zones list *)"],"deny":["Read(~/.config/acmecorp/**)"],"ask":["Bash(acmecorp-tool push:*)"]}' "restore adds each missing rule to its list, once"
assert_eq "$(jq -c .autoMode "$H/.claude/settings.json")" '{"x":1}' "restore leaves the other keys alone"
assert_contains "$OUT" "restored 2 rules" "restore says how many rules it added"
assert_eq "$(staged)" "" "restore stages nothing"
sha="$(sha256sum <"$H/.claude/settings.json")"
run_stage --restore-local-rules; assert_eq "$RC" 0 "a second restore exits zero"
assert_eq "$(sha256sum <"$H/.claude/settings.json")" "$sha" "a second restore writes nothing"
assert_contains "$OUT" "nothing to restore" "and says so"
rm "$SAVED"; run_stage --restore-local-rules; assert_eq "$RC" 1 "restore without a saved file is refused"
run_stage --no-such-option; assert_eq "$RC" 2 "an unknown option is refused"
assert_eq "$(staged)" "" "an unknown option stages nothing"

finish
