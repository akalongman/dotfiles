#!/usr/bin/env bash
# The kill condition of tmux-tidy, clause by clause: one window per case,
# built to be closed, then one change between the look and the kill.
# TMUX_TIDY_UNDER_TEST names another copy of the script (a mutated one).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$HOME/.claude/scripts/tests/assert.sh"
TIDY="${TMUX_TIDY_UNDER_TEST:-$HERE/../tmux-tidy}"

# Every tmux call, the script's own included, goes to a private server: a
# shim first on PATH pins the socket and skips ~/.tmux.conf. It also notes
# the process of the last call, and every call that was handed descriptor
# 9, the one the key's lock is held on.
# Guard mktemp: with an empty $T the shim never exists, PATH gains /bin and
# every tmux call (the kill-server included) would reach the live server.
if ! T="$(mktemp -d)" || [ -z "$T" ] || [ ! -d "$T" ]; then
    echo "tmux-tidy-guard.test.sh: mktemp -d failed; refusing to run against the live tmux server" >&2
    exit 1
fi
TMPDIRS+=("$T")
mkdir "$T/bin"
cat > "$T/bin/tmux" <<EOF
#!/bin/sh
echo \$\$ > "$T/last-call"
[ ! -e /proc/\$\$/fd/9 ] || echo "\$*" >> "$T/inherited"
exec /usr/bin/tmux -f /dev/null -S "$T/sock" "\$@"
EOF
chmod +x "$T/bin/tmux"
# A second barrier beside the shim: a tmux that was started without it would
# look for its default socket under $T, not for the live server's. It holds
# only while $T is there: tmux falls back to /tmp for a missing directory.
export PATH="$T/bin:$PATH" SHELL=/bin/sh XDG_RUNTIME_DIR="$T" LC_ALL=C.UTF-8 TMUX_TMPDIR="$T"
unset TMUX TMUX_PANE TMUX_TIDY_MARK
if [ ! -x "$T/bin/tmux" ] || [ "$(command -v tmux)" != "$T/bin/tmux" ]; then
    echo "tmux-tidy-guard.test.sh: the tmux shim is not in place; refusing to run against the live tmux server" >&2
    exit 1
fi
# script(1) types the EOF character when its stdin ends; a FIFO opened
# read-write never ends.
mkfifo "$T/keep"
SERVER_PID="" SERVER_ID=""
# A process is named by its id and its start time, so that a later process
# with the same id is not taken for it; one without a start time names none.
# Nothing here is sent a signal by its id alone, but for the test's own child
# that it has not waited for yet: that id cannot be another's meanwhile.
stat_field() { # pid field: a field of /proc/<pid>/stat, by its number in proc(5), from 3 on
    local text fields
    text=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
    read -r -a fields <<< "${text##*) }"
    echo "${fields[$2 - 3]}"
}
identity() { echo "$1:$(stat_field "$1" 22)"; }
same() { [ -n "${1#*:}" ] && [ "$(stat_field "${1%:*}" 22)" = "${1#*:}" ]; }
# The shim by path: once finish has removed $T, the trap's call fails
# instead of reaching the real tmux. One case stops the server, and a
# stopped server would not answer the kill.
teardown() {
    [ -n "$T" ] || return 0
    ! same "$SERVER_ID" || kill -CONT "$SERVER_PID" 2>/dev/null
    "$T/bin/tmux" kill-server 2>/dev/null
    SERVER_PID="" SERVER_ID=""
}
trap teardown EXIT

# shellcheck source=/dev/null
source "$TIDY"

# A shell waiting at a prompt that is the mark and a space.
IDLE=(-e 'PS1=❯ ' -e PROMPT_COMMAND= -e HISTFILE=/dev/null bash --norc --noprofile -i)
new_idle() { tmux new-window -d -t '=acme:' -P -F '#{window_id}' "${IDLE[@]}"; }

# Two projects: acme with a view, and bravo. One window of acme per case.
CASES=(control key_typed client_arrived view_marked split copy_mode piped dead renamed
    program_in_front respawned state_empty state_zero linked_elsewhere moved_away
    member_renamed member_added member_imitated closed_by_other other_server lookalike bad_argument no_answer)
tmux new-session -d -s acme -x 80 -y 24 "${IDLE[@]}"
tmux new-session -d -t =acme -s acme_1
tmux new-session -d -s bravo -x 80 -y 24 "${IDLE[@]}"
SID=$(tmux display -p -t '=acme:' '#{session_id}')
VIEW_SID=$(tmux display -p -t '=acme_1:' '#{session_id}')
GROUP=$(tmux display -p -t '=acme:' '#{session_group}')
FIRST=$(tmux display -p -t '=acme:' '#{window_id}')
GEN=$(tmux display -p '#{start_time}-#{pid}')
SERVER_PID=${GEN#*-}
SERVER_ID=$(identity "$SERVER_PID")
declare -A W
for c in "${CASES[@]}"; do W[$c]=$(new_idle); done
sleep 3

# The functions below read w, pane, pid and stamp of the calling case.
fact() { tmux display -p -t "$SID:$w" "$1" 2>/dev/null; }
listed_in() { tmux list-windows -t "=$1" -F '#{window_id}' 2>/dev/null | grep -c -x -- "$w"; }
within() { # command: true once it is, or false after five seconds
    local i
    for ((i = 0; i < 50; i++)); do "$@" && return 0; sleep 0.1; done
    return 1
}

# What the look must find, read without the script: a prompt with nothing
# typed, in a window whose stamp a change can still move.
ready() {
    local state old
    IFS='|' read -r state old < <(fact '#{window_panes} #{pane_current_command} #{cursor_x} #{automatic-rename} #{window_linked_sessions} #{window_active_clients}|#{window_activity}')
    [ "$state" = "1 bash 2 1 1 0" ] && [ $((EPOCHSECONDS - old)) -ge 2 ]
}

before() { # case: what is there already when the look comes
    case "$1" in
        client_arrived) script -q -f -c 'tmux attach -t =acme_1' /dev/null <> "$T/keep" >/dev/null 2>&1 & within on_client "$FIRST" ;;
        view_marked) tmux select-window -t "=acme_1:$w" ;;
        dead) tmux set-option -w -t "$w" remain-on-exit on ;;
    esac
}
on_client() { [ "$(tmux list-clients -F '#{session_name} #{window_id}')" = "acme_1 $1" ]; }

change() { # case: the one thing that happens between the look and the kill
    case "$1" in
        key_typed) tmux send-keys -t "$w" x ;;
        client_arrived) tmux select-window -t "=acme_1:$w" ;;
        view_marked) tmux set-option -t '=acme_1:' @view 1 ;;
        split) tmux split-window -t "$w" "${IDLE[@]}" ;;
        copy_mode) tmux copy-mode -t "$w" ;;
        piped) tmux pipe-pane -t "$w" 'cat > /dev/null' ;;
        dead) same "$born" && kill -KILL "$pid" ;;
        renamed) tmux rename-window -t "$w" logs ;;
        program_in_front) tmux send-keys -t "$w" 'sleep 300' Enter ;;
        respawned) tmux respawn-pane -k -t "$w" "${IDLE[@]}" ;;
        state_empty) tmux set-option -p -t "$w" @claude_state '' ;;
        state_zero) tmux set-option -p -t "$w" @claude_state 0 ;;
        linked_elsewhere) tmux link-window -d -s "$SID:$w" -t '=bravo:' ;;
        moved_away) tmux move-window -d -s "$SID:$w" -t '=bravo:' ;;
        member_renamed) tmux rename-session -t '=acme_1' acme_2 ;;
        member_added) tmux new-session -d -t =acme -s acme-copy ;;
        # The view goes, and the holder takes a name that reads as both.
        member_imitated) tmux kill-session -t '=acme_1' && tmux rename-session -t "$SID" "acme $VIEW_SID=acme_1" ;;
        closed_by_other) tmux kill-window -t "$SID:$w" ;;
        other_server) gen=1-1 ;;
    esac
}

changed() { # case: the change is there, by a reading of its own
    case "$1" in
        control) [ "$(fact '#{window_activity} #{pane_pid} #{cursor_x}')" = "$stamp $pid 2" ] ;;
        key_typed) [ "$(fact '#{cursor_x}')" = 3 ] && [ "$(fact '#{window_activity}')" != "$stamp" ] ;;
        client_arrived) on_client "$w" ;;
        view_marked) [ "$(fact '#{window_active_sessions} #{window_active_clients}')$(tmux show-option -qv -t '=acme_1:' @view)" = "1 01" ] ;;
        split) [ "$(fact '#{window_panes} #{pane_current_command} #{cursor_x}')" = "2 bash 2" ] && [ "$(fact '#{pane_id}')" != "$pane" ] ;;
        copy_mode) [ "$(fact '#{pane_mode}')" = copy-mode ] ;;
        piped) [ "$(fact '#{pane_pipe}')" = 1 ] ;;
        dead) [ "$(fact '#{pane_dead}')" = 1 ] ;;
        renamed) [ "$(fact '#{window_name} #{automatic-rename}')" = "logs 0" ] ;;
        program_in_front) [ "$(fact '#{pane_current_command}')" = sleep ] ;;
        respawned) [ "$(fact '#{pane_current_command} #{cursor_x}')" = "bash 2" ] && [ "$(fact '#{pane_pid}')" != "$pid" ] ;;
        state_empty) [ "$(tmux show-options -p -t "$w" | grep -c '^@claude_state')$(fact '#{@claude_state}')" = 1 ] ;;
        state_zero) [ "$(fact '#{@claude_state}')" = 0 ] ;;
        linked_elsewhere) [ "$(listed_in acme) $(listed_in bravo)" = "1 1" ] ;;
        moved_away) [ "$(listed_in acme) $(listed_in bravo)" = "0 1" ] ;;
        member_renamed) tmux has-session -t '=acme_2' 2>/dev/null ;;
        member_added) [ "$(tmux display -p -t '=acme-copy:' '#{session_group}')" = "$GROUP" ] ;;
        member_imitated) [ "$(tidy_members "$GROUP")|$(tmux display -p -t "$SID:" '#{session_group_size}')" = "$members|1" ] ;;
        closed_by_other) [ "$(listed_in acme)" = 0 ] ;;
        other_server) [ "$gen" != "$(tmux display -p '#{start_time}-#{pid}')" ] ;;
    esac
}

after() { # case: put back what the next case shares
    case "$1" in
        client_arrived) tmux detach-client -s '=acme_1'; tmux select-window -t "=acme_1:$FIRST" ;;
        view_marked) tmux set-option -u -t '=acme_1:' @view; tmux select-window -t "=acme_1:$FIRST" ;;
        member_renamed) tmux rename-session -t '=acme_2' acme_1 ;;
        member_added) tmux kill-session -t '=acme-copy' ;;
        member_imitated) tmux rename-session -t "$SID" acme; tmux new-session -d -t =acme -s acme_1 ;;
    esac
}

look() { # the facts of w as the script would take them; false when one is missing
    IFS='|' read -r pane pid stamp < <(fact '#{pane_id}|#{pane_pid}|#{window_activity}')
    members=$(tidy_members "$GROUP")
    born=$(identity "$pid")
    [[ $pane =~ ^%[0-9]+$ && $pid =~ ^[0-9]+$ && $stamp =~ ^[0-9]+$ ]]
}

# answer_for case: what tidy_kill answered, and 1 or 0 for the window still
# listed in its project. A state that was not built is an answer of its
# own, so a case cannot pass because its fixture failed.
answer_for() {
    local w=${W[$1]} gen=$GEN pane pid stamp members born
    before "$1"
    if ! within ready || ! look; then echo "not ready"
    elif change "$1"; ! within changed "$1"; then echo "not changed"
    else ask
    fi
    after "$1"
}
ask() {
    local condition answer
    condition=$(tidy_condition "$gen" "$SID" "$w" "$pane" "$pid" "$stamp" "$GROUP" "$members")
    if [ -z "$condition" ]; then echo "no condition"; return; fi
    answer=$(tidy_kill "$SID" "$w" "$condition")
    printf '%s %s\n' "$answer" "$(listed_in acme)"
}

assert_eq "$(answer_for control)"            "CLOSED 0"  "control: the whole condition holds and the window is closed"
assert_eq "$(answer_for key_typed)"          "SKIPPED 1" "stamp: one key typed after the look"
assert_eq "$(answer_for client_arrived)"     "SKIPPED 1" "rule 2: a client switched to the window"
assert_eq "$(answer_for view_marked)"        "SKIPPED 1" "rule 2: a session already on the window is marked @view"
assert_eq "$(answer_for split)"              "SKIPPED 1" "rule 3: a second pane"
assert_eq "$(answer_for copy_mode)"          "SKIPPED 1" "rule 3: copy mode"
assert_eq "$(answer_for piped)"              "SKIPPED 1" "rule 3: a pipe opened on the pane"
assert_eq "$(answer_for dead)"               "SKIPPED 1" "rule 3: the shell ended, the pane kept as dead"
assert_eq "$(answer_for renamed)"            "SKIPPED 1" "rule 4: a name set by hand"
assert_eq "$(answer_for program_in_front)"   "SKIPPED 1" "rule 5: a program in front"
assert_eq "$(answer_for respawned)"          "SKIPPED 1" "rule 5: the pane respawned, another process"
assert_eq "$(answer_for state_empty)"        "SKIPPED 1" "rule 6: @claude_state set to the empty value"
assert_eq "$(answer_for state_zero)"         "SKIPPED 1" "rule 6: @claude_state set to 0"
assert_eq "$(answer_for linked_elsewhere)"   "SKIPPED 1" "rule 1: linked into a second project"
assert_eq "$(answer_for moved_away)"         "SKIPPED 0" "rule 1: moved to another project: the target is gone, the window lives there"
assert_eq "$(answer_for member_renamed)"     "SKIPPED 1" "rule 1: a member of the group renamed"
assert_eq "$(answer_for member_added)"       "SKIPPED 1" "rule 1: a session that is not a view joined the group"
# The holder has another name while it is asked, so its listing by name is
# empty; the window is looked for once the names are back.
assert_eq "$(answer_for member_imitated)"    "SKIPPED 0" "rule 1: one member left, under a name that reads as the two there were"
assert_eq "$(w=${W[member_imitated]}; listed_in acme)" "1" "rule 1: the window of that case is still there"
VIEW_SID=$(tmux display -p -t '=acme_1:' '#{session_id}')
assert_eq "$(answer_for closed_by_other)"    "SKIPPED 0" "gone: someone else closed it"
assert_eq "$(answer_for other_server)"       "SKIPPED 1" "another server's identity in the condition"

# The holder's listing says only that the moved window left; this is where
# it went, and it must have lived through its case.
assert_eq "$(w=${W[moved_away]}; listed_in bravo)" "1" "rule 1: the window moved away still lives in the other project"

# Rule 5, the two ends of its pattern: a program in front whose name begins
# with one shell's name and ends with another's. It is there before the look,
# has drawn the mark and is quiet, so every other clause of the condition
# holds and only the pattern, matched whole, keeps the window. The same
# pattern is in the listing of the look, which must say 5.front of it.
cat > "$T/lookalike" <<'EOF'
#!/usr/bin/env bash
[ -n "${named:-}" ] || named=1 exec -a bash-ssh bash "$0"
printf '❯ '
while :; do sleep 600; done
EOF
chmod +x "$T/lookalike"
w=${W[lookalike]}
tmux send-keys -t "$w" "$T/lookalike" Enter
lookalike() {
    local state old
    IFS='|' read -r state old < <(fact '#{window_panes} #{pane_current_command} #{cursor_x} #{automatic-rename}|#{window_activity}')
    [ "$state" = "1 bash-ssh 2 1" ] && [ $((EPOCHSECONDS - old)) -ge 2 ]
}
if within lookalike && look; then
    line=${ tidy_candidates "$SID" - "$w"; }
    [[ " $line " == *' 5.front '* ]] && said=5.front || said="[$line]"
    answer="$said $(gen=$GEN; ask)"
else
    answer="not ready"
fi
assert_eq "$answer" "5.front SKIPPED 1" "rule 5: a program in front whose name begins and ends like a shell's"

# --- the parts of the three functions that no change of a window reaches
assert_eq "$(tidy_members "$GROUP")" "$SID=acme $VIEW_SID=acme_1 " "members: the holder and its view, as the server lists them"

w=${W[bad_argument]}
within ready && look
good=("$GEN" "$SID" "$w" "$pane" "$pid" "$stamp" "$GROUP" "$members")
bad_conditions() { # each argument in turn replaced by a bad one: prints what still gave a condition
    local i bad args
    while IFS='|' read -r i bad; do
        # An entry of the member list ends in a space.
        [ "$i" != 7 ] || bad="$bad "
        args=("${good[@]}")
        args[i]=$bad
        [ -z "$(tidy_condition "${args[@]}")" ] || printf '[%s] ' "$bad"
    done <<EOF
0|
0|1
0|1-2,1
1|acme
1|$SID,1
2|${w#@}
2|$w}
3|${pane#%}
4|x
4|-1
5|
5|1.5
6|
6|two words
6|a,b
6|a{b
6|a}b
6|a#b
7|
7|$SID=two words
7|$SID=a,b
7|$SID=a}b
7|$SID=a#b
7|acme acme_1
EOF
}
assert_eq "$(tidy_condition "${good[@]}" | cut -c1-5)" "#{&&:" "arguments: the good ones give a condition"
assert_eq "$(bad_conditions)" "" "arguments: a bad one gives no condition"

# A condition that is not one of tidy_condition's could be true of any
# window ("1" is), so it is refused like a bad id.
condition=$(tidy_condition "${good[@]}")
bad_kills() { # prints what was answered, failed or closed a window
    local sid id cond out
    while IFS='|' read -r sid id cond; do
        out=$(tidy_kill "$sid" "$id" "${cond:-$condition}") || out="$out status $?"
        [ -z "$out" ] || printf '[%s %s: %s] ' "$sid" "$id" "$out"
    done <<EOF
|$w|
acme|$w|
=acme|$w|
$SID|${w#@}|
$SID||
$SID|$w' ; kill-window -t '$FIRST|
$SID|$w|1
EOF
    out=$(tidy_kill "$SID" "$w" "") || out="$out status $?"
    [ -z "$out" ] || printf '[no condition: %s] ' "$out"
    [ "$(listed_in acme)" = 1 ] || printf '[the window is gone] '
}
assert_eq "$(bad_kills)" "" "arguments: a bad one is answered with nothing, kills nothing and fails nothing"

# The lock's descriptor: open here, as the script will have it.
exec 9>"$T/lock"
tidy_members "$GROUP" >/dev/null
answer=$(tidy_kill "$SID" "$w" "${condition/"$GEN"/1-1}")
exec 9>&-
assert_eq "$answer" "SKIPPED" "descriptor 9: the kill was asked for with the lock's descriptor open"
assert_nofile "$T/inherited" "descriptor 9: no tmux call inherits it"

sourced() { bash -c 'source "$1"; shift; tidy_condition "$@"' - "$TIDY" "${good[@]}"; }
assert_contains "$(TMUX_TIDY_MARK='>>>' sourced)" '#{==:#{cursor_x},4}' "column: it follows the length of the mark"
assert_contains "$(LC_ALL=C sourced)" '#{==:#{cursor_x},2}' "column: the mark is one character when the caller's locale has no UTF-8"

# A server that does not answer: stopped by its process id, and continued.
# The client hands its output descriptor to the server, so a caller that
# reads the answer through a pipe can end up waiting for the server and not
# for the limit; the second process here ends such a wait.
w=${W[no_answer]}
within ready && look
condition=$(tidy_condition "$GEN" "$SID" "$w" "$pane" "$pid" "$stamp" "$GROUP" "$members")
same "$SERVER_ID" && kill -STOP "$SERVER_PID"
(sleep 4; same "$SERVER_ID" && kill -CONT "$SERVER_PID") >/dev/null 2>&1 &
rescue=$!
started=$EPOCHREALTIME
answer=$(tidy_kill "$SID" "$w" "$condition"); status=$?
now=$EPOCHREALTIME
sleep 0.5
kill -0 "$(cat "$T/last-call")" 2>/dev/null; client=$?
kill "$rescue" 2>/dev/null; wait "$rescue" 2>/dev/null
same "$SERVER_ID" && kill -CONT "$SERVER_PID"
ms=$(( (${now/[.,]/} - ${started/[.,]/}) / 1000 ))
assert_eq "[$answer] $status" "[] 0" "no answer: nothing is printed and the caller does not fail"
assert_ok "no answer: given up after one second (took $ms ms)" test "$ms" -ge 900 -a "$ms" -lt 2000
assert_eq "$client" "1" "no answer: the tmux call itself has ended too"

# Last, since without the check there is no server left: tmux 3.6 exits on
# a closing brace in the name this format compares with.
answer=$(tidy_members 'acme}x'; tidy_members 'acme x')
assert_eq "[$answer] $(tmux display -p '#{pid}' 2>/dev/null)" "[] $SERVER_PID" "members: a name a format cannot carry is not sent, and the server lives"

teardown; wait
finish
