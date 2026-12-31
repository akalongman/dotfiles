#!/usr/bin/env bash
# tmux-tidy-look on real panes: one window per state, each state checked by
# a reading of its own, then one call of the script for all of them.
# TMUX_TIDY_LOOK_UNDER_TEST names another copy of the script (a mutated one).
# One copy at a time, and no other test of tmux-tidy beside it: for about a
# second a program here holds /dev/tty without a controlling terminal, and
# that keeps every window of every tmux server on the machine.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$HOME/.claude/scripts/tests/assert.sh"
LOOK="${TMUX_TIDY_LOOK_UNDER_TEST:-$HERE/../tmux-tidy-look}"

# Every tmux call goes to a private server: a shim first on PATH pins the
# socket and skips ~/.tmux.conf. A second shim, tmux-shared, does the same
# for the server whose pane shares its starter's control group.
# Guard mktemp: with an empty $T the shims never exist, PATH gains /bin and
# every tmux call (the kill-server included) would reach the live server.
if ! T="$(mktemp -d)" || [ -z "$T" ] || [ ! -d "$T" ]; then
    echo "tmux-tidy-look.test.sh: mktemp -d failed; refusing to run against the live tmux server" >&2
    exit 1
fi
TMPDIRS+=("$T")
mkdir "$T/bin"
for shim in tmux tmux-shared; do
    printf '#!/bin/sh\nexec /usr/bin/tmux -f /dev/null -S "%s/%s.sock" "$@"\n' "$T" "$shim" > "$T/bin/$shim"
    chmod +x "$T/bin/$shim"
done
# A second barrier beside the shim: a tmux that was started without it would
# look for its default socket under $T, not for the live server's. It holds
# only while $T is there: tmux falls back to /tmp for a missing directory.
export PATH="$T/bin:$PATH" SHELL=/bin/sh XDG_RUNTIME_DIR="$T" LC_ALL=C.UTF-8 TMUX_TMPDIR="$T" HISTFILE=/dev/null PROMPT_COMMAND=
unset TMUX TMUX_PANE TMUX_TIDY_TEST_HOOK
for shim in tmux tmux-shared; do
    if [ ! -x "$T/bin/$shim" ] || [ "$(command -v "$shim")" != "$T/bin/$shim" ]; then
        echo "tmux-tidy-look.test.sh: the $shim shim is not in place; refusing to run against the live tmux server" >&2
        exit 1
    fi
done

# --- readings of the test's own, none of them through the script
stat_field() { # pid field: a field of /proc/<pid>/stat, by its number in proc(5), from 3 on
    local text fields
    text=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
    read -r -a fields <<< "${text##*) }"
    echo "${fields[$2 - 3]}"
}
group_of() { sed -n 's|^0::|/sys/fs/cgroup|p' "/proc/$1/cgroup"; }
members() { tr '\n' ' ' < "$1/cgroup.procs"; }
kid() { pgrep -P "${PID[$1]}"; }
waits_for_lines() { [ "$(stty -a -F "${TTY[$1]}" | tr ' ' '\n' | grep -c -x -e icanon)" = 1 ]; }
unread_bytes() {
    python3 -I -c 'import fcntl, os, sys, termios
fd = os.open(sys.argv[1], os.O_RDONLY | os.O_NOCTTY)
print(int.from_bytes(fcntl.ioctl(fd, termios.FIONREAD, bytes(4)), sys.byteorder))' "${TTY[$1]}"
}
# The links that read /dev/tty in processes without a controlling terminal.
orphans() {
    local link pid
    find /proc/[0-9]*/fd -maxdepth 1 -lname /dev/tty 2>/dev/null | while IFS= read -r link; do
        pid=${link#/proc/}; pid=${pid%%/*}
        [ "$(stat_field "$pid" 7)" != 0 ] || echo "$pid"
    done
}
within() { # command: true once it is, or false after five seconds
    local i
    for ((i = 0; i < 50; i++)); do "$@" && return 0; sleep 0.1; done
    return 1
}

# --- what the fixtures start, and its end
declare -A W PID TTY GROUP
SHARED_PID="" OUTSIDE_PID=""
# A process is named by its id and its start time, so that a later process
# with the same id is not taken for it. One that was gone before its start
# time was read has none and is not stopped.
identity() { echo "$1:$(stat_field "$1" 22)"; }
stop() { [ -n "${1#*:}" ] && [ "$(stat_field "${1%:*}" 22)" = "${1#*:}" ] && kill -KILL "${1%:*}"; }
# The servers' end ends their panes, and a shell that ends takes along what
# it started. Two programs here left their pane's session and outlive it: they
# are stopped by the id and the start time noted when they were started, as is
# the pane of the second server. Nothing is stopped because it is in a control
# group or below a process: a group is only read. Only groups that held the
# pane's shell alone are in GROUP. A process that holds /dev/tty must not
# outlive the test: once its terminal is gone it would keep every window of
# every project. The last check of this file lists what is left.
SHARED_ID="" OUTSIDE_ID="" ORPHAN_ID=""
teardown() {
    local one
    [ -n "$T" ] || return 0
    {
        # The one directory the test made itself.
        [ -z "${GROUP[below]:-}" ] || [ ! -d "${GROUP[below]}/below" ] || rmdir "${GROUP[below]}/below"
        "$T/bin/tmux" kill-server
        "$T/bin/tmux-shared" kill-server
        for one in $ORPHAN_ID $OUTSIDE_ID $SHARED_ID; do stop "$one"; done
        wait
    } 2>/dev/null
    GROUP=() SHARED_PID="" OUTSIDE_PID="" SHARED_ID="" OUTSIDE_ID="" ORPHAN_ID=""
}
trap teardown EXIT

IDLE=(-e 'PS1=$ ' bash --norc -i)
noted() { # case: what the rest of the test needs of its pane; true once the pane has a group to itself
    local group
    IFS=' ' read -r "PID[$1]" "TTY[$1]" < <(tmux display-message -p -t "${W[$1]}" '#{pane_pid} #{pane_tty}')
    group=$(group_of "${PID[$1]}")
    [ "$(members "$group")" = "${PID[$1]} " ] && GROUP[$1]=$group
}
open_window() { # case command...
    local name=$1
    shift
    W[$name]=$(tmux new-window -d -t '=acme:' -P -F '#{window_id}' "$@")
    within noted "$name" || echo "tmux-tidy-look.test.sh: the pane of $name has no control group of its own" >&2
}

tmux new-session -d -s acme -x 80 -y 24 "${IDLE[@]}"
for c in idle front background stopped through_tty outside orphan reading below at_work in_front ended; do open_window "$c" "${IDLE[@]}"; done
open_window replaced 'exec sleep 300'
# dash has no line editor: without the stty its terminal would fail rule 9
# too, and the case is about the file.
cp /usr/bin/dash "$T/bash"
open_window copied sh -c "stty -icanon; exec '$T/bash' -i"
open_window unread sh -c 'stty -icanon -echo; exec sleep 300'
env -u DBUS_SESSION_BUS_ADDRESS "$T/bin/tmux-shared" new-session -d -s bravo -x 80 -y 24 "${IDLE[@]}"
IFS=' ' read -r SHARED_PID 'TTY[shared]' < <(tmux-shared display-message -p -t '=bravo:' '#{pane_pid} #{pane_tty}')
W[shared]=@900 PID[shared]=$SHARED_PID
SHARED_ID=$(identity "$SHARED_PID")

assert_eq "$(members "$(group_of "${PID[idle]}")")" "${PID[idle]} " "precondition: a pane is in a control group of its own"
assert_eq "$(orphans)" "" "precondition: nothing on this machine holds /dev/tty without a controlling terminal"

at_prompt() { # case: a shell that waits for a line, with nothing beside it
    [ -z "$(kid "$1")" ] && ! waits_for_lines "$1" && [ "$(stat_field "${PID[$1]}" 8)" = "${PID[$1]}" ] \
        && [ "$(unread_bytes "$1")" = 0 ]
}
type_into() { tmux send-keys -t "${W[$1]}" "${@:2}"; }
build() { # case
    case "$1" in
        front) type_into front 'sleep 300' Enter ;;
        background) type_into background 'sleep 300 &' Enter ;;
        stopped) type_into stopped 'sleep 300' Enter; within kid_in_front stopped; type_into stopped C-z ;;
        through_tty) type_into through_tty 'sleep 300 < /dev/tty > /dev/null 2>&1 &' Enter ;;
        outside)
            setsid sleep 301 > "${TTY[outside]}" 2>/dev/null < /dev/null &
            OUTSIDE_PID=$!
            OUTSIDE_ID=$(identity "$OUTSIDE_PID")
            disown "$OUTSIDE_PID" ;; # no notice from bash when it is killed
        # It writes down its own id: nothing but the program itself knows it.
        orphan) type_into orphan "(setsid sh -c 'echo \$\$ > $T/orphan.pid; exec sleep 302' < /dev/tty > /dev/null 2>&1 &)" Enter ;;
        reading) type_into reading 'read x' Enter ;;
        unread) type_into unread abc ;;
        below) mkdir "${GROUP[below]}/below" ;;
    esac
}
kid_in_front() { local k; k=$(kid "$1") && [ "$(stat_field "${PID[$1]}" 8)" = "$(stat_field "$k" 5)" ] && [ "$k" != "${PID[$1]}" ]; }
kid_behind() { local k; k=$(kid "$1") && [ "$(stat_field "$k" 3)" = "$2" ] && [ "$(stat_field "${PID[$1]}" 8)" = "${PID[$1]}" ] && ! waits_for_lines "$1"; }
orphan_pid() { cat "$T/orphan.pid" 2>/dev/null; }
built() { # case: the state is there
    local pid=${PID[$1]} p
    case "$1" in
        idle) at_prompt idle ;;
        front) kid_in_front front && waits_for_lines front ;;
        background) kid_behind background S ;;
        stopped) kid_behind stopped T ;;
        through_tty) kid_behind through_tty S && p=$(kid through_tty) && [ "$(readlink "/proc/$p/fd/0" "/proc/$p/fd/1" "/proc/$p/fd/2" | tr '\n' ' ')" = "/dev/tty /dev/null /dev/null " ] ;;
        replaced) [ "$(cat "/proc/$pid/comm")" = sleep ] && [ -z "$(kid replaced)" ] ;;
        copied) [ "$(readlink "/proc/$pid/exe")" = "$T/bash" ] && at_prompt copied ;;
        outside)
            p=$OUTSIDE_PID
            at_prompt outside && [ "$(cat "/proc/$p/comm")" = sleep ] && [ "$(readlink "/proc/$p/fd/1")" = "${TTY[outside]}" ] \
                && [ "$(stat_field "$p" 7)" = 0 ] && [ "$(stat_field "$p" 4)" != "$pid" ] && [ "$(group_of "$p")" != "${GROUP[outside]}" ] ;;
        orphan)
            p=$(orphan_pid)
            # Noted as soon as the program has written its id down, so that
            # it is stopped also when the rest of its state is never reached.
            [ -z "$p" ] || [ -n "$ORPHAN_ID" ] || ORPHAN_ID=$(identity "$p")
            at_prompt orphan && [ "$(cat "/proc/$p/comm" 2>/dev/null)" = sleep ] && [ "$(readlink "/proc/$p/fd/0")" = /dev/tty ] \
                && [ "$(stat_field "$p" 7)" = 0 ] && [ "$(orphans)" = "$p" ] \
                && [ "$(group_of "$p")" = "${GROUP[orphan]}" ] && [ -n "${ORPHAN_ID#*:}" ] ;;
        reading) waits_for_lines reading && [ -z "$(kid reading)" ] ;;
        unread) [ "$(unread_bytes unread)" = 3 ] && ! waits_for_lines unread ;;
        shared) at_prompt shared && [ "$(group_of "$pid")" = "$(group_of $$)" ] ;;
        below) at_prompt below && [ -d "${GROUP[below]}/below" ] && [ "$(members "${GROUP[below]}")" = "$pid " ] ;;
    esac
}

STATES=(idle front background stopped through_tty replaced copied outside reading unread shared below)
for c in idle front background stopped through_tty outside orphan reading below; do
    within at_prompt "$c"
    build "$c"
done
build unread
declare -A BUILT
for c in "${STATES[@]}" orphan; do
    within built "$c" && BUILT[$c]=1
done

line() { echo "${W[$1]} ${PID[$1]} ${TTY[$1]}"; }
look() { python3 -I -B "$LOOK"; }
# reasons case, from the output on standard input: a state that was not
# built is an answer of its own, so a case cannot pass because its fixture
# failed. "none" is a window without a reason, "no line" one not answered.
reasons() {
    local id start exe rest
    if [ -z "${BUILT[$1]:-}" ]; then echo "not built"; return; fi
    while read -r id start exe rest; do
        if [ "$id" = "${W[$1]}" ]; then echo "${rest:-none}"; return; fi
    done
    echo "no line for it, start ${start:-}, executable ${exe:-}"
}

# --- the process that can be any terminal's, and its end
out=$(for c in orphan "${STATES[@]}"; do line "$c"; done | look)
assert_eq "$(reasons orphan <<< "$out")" "8.group 8.orphan" "a program with /dev/tty open and no controlling terminal: its own pane"
for c in "${STATES[@]}"; do
    assert_contains "$(reasons "$c" <<< "$out") " "8.orphan " "a program with /dev/tty open and no controlling terminal: the pane of $c"
done
[ -z "$ORPHAN_ID" ] || stop "$ORPHAN_ID"
orphan_gone() { [ "$(members "${GROUP[orphan]}")" = "${PID[orphan]} " ] && [ -z "$(orphans)" ]; }
assert_ok "the program that held /dev/tty is gone" within orphan_gone

# --- every other state, in one call. The last line names a terminal that is
# not the one its process is on: the pane of idle, the terminal of orphan.
W[mixed]=@901 PID[mixed]=${PID[idle]} TTY[mixed]=${TTY[orphan]} BUILT[mixed]=1
out=$(for c in "${STATES[@]}" orphan mixed; do line "$c"; done | look); status=$?
assert_eq "$status $(wc -l <<< "$out")" "0 14" "one line for each line, status 0"
assert_eq "$(head -n 1 <<< "$out")" "${W[idle]} $(stat_field "${PID[idle]}" 22) $(readlink "/proc/${PID[idle]}/exe")" "the first line: window, start time, executable"
is() { assert_eq "$(reasons "$1" <<< "$out")" "$2" "$3"; }
is idle       "none"                                  "an idle shell"
is front      "5.pgrp 8.group 8.child 8.tty 8.open 9.mode" "a program in front"
is background "8.group 8.child 8.tty 8.open"          "a program in the background"
is stopped    "8.group 8.child 8.tty 8.open"          "a program stopped with C-z"
is through_tty "8.group 8.child 8.tty 8.open"         "a program that has the terminal open through /dev/tty only"
is replaced   "5.exe 9.mode"                          "a program as the pane's own process"
is copied     "5.exe"                                 "a copy of a shell in another directory, named bash"
is outside    "8.open"                                "a program from elsewhere that has the terminal open"
is reading    "9.mode"                                "a shell inside read"
is unread     "5.exe 9.input"                         "input nobody has read"
is shared     "8.group"                               "a pane in its starter's control group"
is below      "8.group"                               "a control group below the pane's"
is orphan     "none"                                  "an idle shell again, once the holder of /dev/tty is gone"
is mixed      "5.pgrp 8.tty 8.open"                   "a process on another terminal than the line says"
out=$(python3 -I -B "$LOOK" 2> "${TTY[idle]}" < <(line idle))
is idle       "none"                                  "the script's own descriptors do not count, one on the pane's terminal here"

# --- the tests' own point: once per line, in their order, after the pane's
# own facts were read and before the processes are. The command prints and
# fails, which must not matter.
# Two readings that both failed would be equal too: the start time has to be
# there, at the time this is written and when the hook reads it again.
ENDED_START=$(stat_field "${PID[ended]}" 22)
cat > "$T/hook" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$T/hook.log"
echo noise
case "\$2" in
    ${W[at_work]}) tmux send-keys -t "\$2" 'sleep 300 &' Enter; until pgrep -P ${PID[at_work]} -x sleep; do sleep 0.05; done ;;
    ${W[in_front]}) tmux send-keys -t "\$2" 'sleep 300' Enter; until pgrep -P ${PID[in_front]} -x sleep; do sleep 0.05; done ;;
    ${W[ended]}) s=\$(sed 's/.*) //' /proc/${PID[ended]}/stat 2>/dev/null | cut -d' ' -f20); [ -n "\$s" ] && [ "\$s" = "${ENDED_START:-none}" ] && kill -KILL ${PID[ended]}; while [ -e /proc/${PID[ended]} ] || [ -e ${TTY[ended]} ]; do sleep 0.05; done ;;
esac
exit 3
EOF
chmod +x "$T/hook"
for c in at_work in_front ended; do within at_prompt "$c" && BUILT[$c]=1; done
out=$(for c in at_work idle in_front ended; do line "$c"; done | TMUX_TIDY_TEST_HOOK="$T/hook" timeout 20 python3 -I -B "$LOOK"); status=$?
assert_eq "$status $(wc -l <<< "$out")" "0 4" "the hook: its output and its failure do not matter"
assert_eq "$(cat "$T/hook.log")" "$(printf 'scan %s\n' "${W[at_work]}" "${W[idle]}" "${W[in_front]}" "${W[ended]}")" "the hook: once per line, in their order"
is at_work  "8.child 8.tty 8.open"                 "a program started after the control group was read: the pass sees it"
is in_front "5.unread 8.child 8.tty 8.open 9.mode" "a program that came in front meanwhile: the process is read once more"
is ended    "5.unread 9.unread"                    "a pane whose process and terminal went away meanwhile"
is idle     "none"                                 "an idle shell beside them"
out=$(line ended | look)
is ended    "5.unread 8.unread 9.unread"           "the same pane, gone before the look"
out=$(line idle | TMUX_TIDY_TEST_HOOK="$T/nothing here" look)
is idle     "none"                                 "a hook that cannot be started does not matter"

started=("${PID[@]}" "$OUTSIDE_PID")
for c in front background stopped through_tty at_work in_front; do p=$(kid "$c") && started+=("$p"); done
groups=("${GROUP[@]}")
teardown
left() { # the processes and control groups of the test that are still there
    local one
    for one in "${started[@]/#//proc/}" "${groups[@]}"; do [ ! -e "$one" ] || printf '%s ' "$one"; done
}
nothing_left() { [ -z "$(left)" ]; }
within nothing_left
assert_eq "$(left)" "" "every process and control group of the test is gone"
finish
