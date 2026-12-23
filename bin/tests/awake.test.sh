#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$HOME/.claude/scripts/tests/assert.sh"
A="$HERE/../awake"

# Everything awake reaches outside itself is faked: the lid lock, the
# compositor, the profile daemon, the sound player and the notifier are
# stand-ins first on PATH, and hardware state is read from a tree under $T.
# Guard mktemp: with an empty $T the fakes never exist, and the test would
# take real lid locks, blank the real panel and play real alarms.
if ! T="$(mktemp -d)" || [ -z "$T" ] || [ ! -d "$T" ]; then
    echo "awake.test.sh: mktemp -d failed; refusing to run against the real lock, screen and sound" >&2
    exit 1
fi
TMPDIRS+=("$T")
mkdir "$T/bin" "$T/run" "$T/state" "$T/root"

fake() { # name log body: a stand-in that appends its arguments to $T/<log>.log, then runs body
    printf '#!/bin/sh\necho "$*" >> "%s/%s.log"\n%s\n' "$T" "$2" "$3" > "$T/bin/$1"
    chmod +x "$T/bin/$1"
    : > "$T/$2.log"
}
# The two launchers run what follows their options, as the real ones do.
# shellcheck disable=SC2016  # the bodies are the fakes' own code, expanded when they run
{
fake systemd-inhibit inhibit 'while [ $# -gt 0 ]; do case $1 in --*) shift ;; *) break ;; esac; done; exec "$@"'
fake powerprofilesctl powerprofilesctl 'shift; while [ $# -gt 0 ]; do case $1 in --profile|--reason) shift 2 ;; *) break ;; esac; done; exec "$@"'
fake busctl busctl 'case "$*" in *get-property*) echo "i 0" ;; esac'
fake paplay paplay ''
fake notify-send notify-send ''
}
ln -s "$A" "$T/bin/awake"
ln -s "$A" "$T/bin/claude-awake"
cp /bin/bash "$T/claude"

export PATH="$T/bin:$PATH" XDG_RUNTIME_DIR="$T/run" XDG_STATE_HOME="$T/state" AWAKE_ROOT="$T/root"
export AWAKE_TICK=0.1 AWAKE_SAMPLE_EVERY=1 AWAKE_WATCH=0
# By path: once finish has removed $T, the trap's call fails instead of reaching a real hold.
trap '[ -n "$T" ] && "$T/bin/awake" --release all >/dev/null 2>&1; kill $(jobs -p) 2>/dev/null' EXIT

wait_for() { # seconds cmd...: polls every 0.05 s until cmd succeeds
    local n=$(($1 * 20)); shift
    while [ "$n" -gt 0 ]; do
        "$@" && return 0
        sleep 0.05
        n=$((n - 1))
    done
    return 1
}
holds() { "$A" --list | awk '$1 == "hold" { print $2 }'; }
no_holds() { [ -z "$(holds)" ]; }
count() { grep -c -- "$1" "$2"; }

# --- the three forms, the lock, list and release ---------------------------

"$A" --for 2s >/dev/null
assert_eq "$?" "0" "time form returns at once"
assert_contains "$(cat "$T/inhibit.log")" "--what=handle-lid-switch --mode=block" "the lid lock is taken"
assert_eq "$(holds | wc -l)" "1" "one hold is listed"
assert_ok "the time hold ends by itself" wait_for 4 no_holds
assert_fail "--for 0 is refused in the time form" "$A" --for 0
assert_contains "$("$A" --for 0 2>&1)" "nothing else would end" "the refusal says why"
assert_fail "an unknown option is refused" "$A" --bogus
assert_fail "a duration that is none is refused" "$A" --for soon

sleep 30 & p=$!
"$A" --pid "$p" --for 0 >/dev/null
assert_contains "$("$A" --list)" "target $p" "the pid hold names its target"
kill "$p"
assert_ok "the pid hold ends with its target" wait_for 3 no_holds
assert_fail "a pid that is gone is refused" "$A" --pid "$p"

n=$(count handle-lid-switch "$T/inhibit.log")
"$A" -- sh -c 'exit 7' 2>/dev/null
assert_eq "$?" "7" "the command form returns the command's status"
assert_eq "$(count handle-lid-switch "$T/inhibit.log")" "$((n + 1))" "the command form takes the lock"
assert_ok "the command hold ends with the command" wait_for 3 no_holds
assert_fail "--for is refused with a command" "$A" --for 1h -- true

"$A" --for 30s >/dev/null; "$A" --for 30s >/dev/null
first=$(holds | head -n 1)
"$A" --release "$first" >/dev/null
assert_eq "$(holds | wc -l)" "1" "release by id ends one hold"
"$A" --release all >/dev/null
assert_eq "$(holds | wc -l)" "0" "release all ends the rest"
assert_fail "release with nothing held fails" "$A" --release all

"$A" --for 30s >/dev/null; id=$(holds)
assert_ok "precondition: the lock's waiter runs" pgrep -f "^tail --pid=$id "
kill -9 "$id"
# shellcheck disable=SC2016  # $0 is the inner shell's argument
assert_ok "a killed supervisor does not leak the lock" wait_for 3 sh -c '! pgrep -f "^tail --pid=$0 " >/dev/null' "$id"
assert_eq "$(holds | wc -l)" "0" "a killed supervisor's record is dropped from the list"

# claude-awake: with no argument the nearest ancestor named claude is the
# target; a copy of bash under that name stands in for a session.
out=$("$T/claude" -c 'echo $$; claude-awake >/dev/null; awake --list; :')
assert_contains "$out" "target $(printf '%s\n' "$out" | head -n 1)" "claude-awake with no argument holds for the claude ancestor"
assert_ok "that hold ends with the session" wait_for 3 no_holds
sleep 30 & p=$!
claude-awake "$p" >/dev/null 2>&1
assert_contains "$("$A" --list)" "target $p" "claude-awake takes a session pid"
claude-awake --release "$p" >/dev/null
assert_eq "$(holds | wc -l)" "0" "claude-awake releases by session pid"
kill "$p"

finish
