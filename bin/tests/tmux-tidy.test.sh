#!/usr/bin/env bash
# The dry run of tmux-tidy: a project with one window per state, each state
# checked by a reading of its own, what the dry run says about each, and that
# the closing form leaves alone what the dry run keeps. Then a small project
# of idle windows for what concerns a project as a whole. Then the closing
# form, on projects of five idle windows each. Last the key itself, pressed on
# attached clients, with the binding as it stands in ~/.tmux.conf.
# TMUX_TIDY_UNDER_TEST names another copy of the script (a mutated one).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$HOME/.claude/scripts/tests/assert.sh"
TIDY="${TMUX_TIDY_UNDER_TEST:-$HERE/../tmux-tidy}"

# Every tmux call, the script's own included, goes to a private server: a
# shim first on PATH pins the socket and skips ~/.tmux.conf. For the cases
# about a tmux that fails it can also answer and then fail (SHIM_FAIL names
# the command), not carry it out at all (SHIM_REFUSE), never answer
# (SHIM_HANG), carry it out and not say so in time (SHIM_LATE), let a session
# join the group
# right after a listing of the sessions (SHIM_JOIN, and SHIM_NAME for its
# name), or after the command rename the session acme (SHIM_RENAME) or end the
# session acme_9 (SHIM_END). For the kill it can keep the answer about one
# window to itself (SHIM_SWALLOW, its id), or say CLOSED and close nothing
# (SHIM_LIE). It notes a call that was handed descriptor 9, the one the key's
# lock is held on, and every call where SHIM_LOG is set.
# Guard mktemp: with an empty $T the shim never exists, PATH gains /bin and
# every tmux call (the kill-server included) would reach the live server.
if ! T="$(mktemp -d)" || [ -z "$T" ] || [ ! -d "$T" ]; then
    echo "tmux-tidy.test.sh: mktemp -d failed; refusing to run against the live tmux server" >&2
    exit 1
fi
TMPDIRS+=("$T")
mkdir "$T/bin" "$T/stand-in"
cat > "$T/bin/tmux" <<EOF
#!/bin/sh
real() { /usr/bin/tmux -f /dev/null -S "$T/sock" "\$@"; }
[ ! -e /proc/\$\$/fd/9 ] || echo "tmux \$*" >> "$T/inherited"
[ -z "\${SHIM_LOG:-}" ] || echo "\$*" >> "$T/calls"
case " \$* " in
    *" \${SHIM_FAIL:-no command} "*) real "\$@"; exit 1 ;;
    *" \${SHIM_REFUSE:-no command} "*) exit 1 ;;
    *" \${SHIM_HANG:-no command} "*) exec sleep 30 ;;
    *" \${SHIM_LATE:-no command} "*) real "\$@"; exec sleep 5 ;;
    *" \${SHIM_JOIN:-no command} "*) real "\$@" && real new-session -d -t =acme -s "\${SHIM_NAME:-other}"; exit ;;
    *" \${SHIM_RENAME:-no command} "*) real "\$@" && real rename-session -t =acme other; exit ;;
    *" \${SHIM_END:-no command} "*) real "\$@" && real kill-session -t =acme_9; exit ;;
    *" if-shell "*":\${SHIM_SWALLOW:-no window} "*) real "\$@" > /dev/null; exit ;;
    *" \${SHIM_LIE:-no command} "*) echo CLOSED; exit ;;
esac
exec /usr/bin/tmux -f /dev/null -S "$T/sock" "\$@"
EOF
chmod +x "$T/bin/tmux"
# A second barrier beside the shim: a tmux that was started without it would
# look for its default socket under $T, not for the live server's. It holds
# only while $T is there: tmux falls back to /tmp for a missing directory.
export PATH="$T/bin:$PATH" SHELL=/bin/sh XDG_RUNTIME_DIR="$T" LC_ALL=C.UTF-8 TMUX_TIDY_QUIET=2 TMUX_TMPDIR="$T"
unset TMUX TMUX_PANE TMUX_TIDY_MARK TMUX_TIDY_MAX TMUX_TIDY_TEST_HOOK
unset SHIM_LOG SHIM_FAIL SHIM_REFUSE SHIM_HANG SHIM_LATE SHIM_JOIN SHIM_NAME SHIM_RENAME SHIM_END SHIM_SWALLOW SHIM_LIE
if [ ! -x "$T/bin/tmux" ] || [ "$(command -v tmux)" != "$T/bin/tmux" ]; then
    echo "tmux-tidy.test.sh: the tmux shim is not in place; refusing to run against the live tmux server" >&2
    exit 1
fi
# The key's tests press what the owner's own configuration binds: that one line
# of it is loaded and nothing else of it.
mapfile -t BINDING < <(grep -E '^bind(-key)? ([^ ]+ )*T ' "$HOME/.tmux.conf")
if [ "${#BINDING[@]}" -ne 1 ] || [[ ${BINDING[0]} != *'tmux-tidy --ask '* ]]; then
    echo "tmux-tidy.test.sh: ~/.tmux.conf does not bind prefix T to tmux-tidy --ask in exactly one line" >&2
    exit 1
fi
# script(1) types the EOF character when its stdin ends; a FIFO opened
# read-write never ends.
mkfifo "$T/keep"

# --- readings of the test's own, none of them through the script
stat_field() { # pid field: a field of /proc/<pid>/stat, by its number in proc(5), from 3 on
    local text fields
    text=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
    read -r -a fields <<< "${text##*) }"
    echo "${fields[$2 - 3]}"
}
within() { # command: true once it is, or false after five seconds
    local i
    for ((i = 0; i < 50; i++)); do "$@" && return 0; sleep 0.1; done
    return 1
}
# A process is named by its id and its start time, so that a later process
# with the same id is not taken for it. One that was gone before its start
# time was read has none: it names no process, so it is neither one that was
# seen to end nor one to stop.
identity() { echo "$1:$(stat_field "$1" 22)"; }
ended() { [ -n "${1#*:}" ] && [ "$(stat_field "${1%:*}" 22)" != "${1#*:}" ]; }
stop() { [ -n "${1#*:}" ] && [ "$(stat_field "${1%:*}" 22)" = "${1#*:}" ] && kill "${1%:*}"; }

# The server's end ends its panes and its clients. A client that outlives it
# is stopped by the id noted when it was started; nothing else is stopped.
# The shim by path: once finish has removed $T, the trap's call fails
# instead of reaching the real tmux.
CLIENTS=()
teardown() {
    local client
    [ -n "$T" ] || return 0
    "$T/bin/tmux" kill-server 2>/dev/null
    for client in "${CLIENTS[@]}"; do within ended "$client" || stop "$client"; done
    CLIENTS=()
}
trap teardown EXIT

# shellcheck source=/dev/null
source "$TIDY"

declare -A W PID BUILT
fact() { tmux display-message -p -t "${W[$1]}" "$2"; } # case format
screen() { tmux capture-pane -p -t "${W[$1]}"; }
# The cursor's column and its line.
seen() {
    local x y
    IFS=' ' read -r x y < <(fact "$1" '#{cursor_x} #{cursor_y}')
    echo "$x $(tmux capture-pane -p -t "${W[$1]}" -S "$y" -E "$y")"
}
at_prompt() { [ "$(seen "$1")" = '2 ❯' ]; }
kid() { pgrep -P "${PID[$1]}"; }
in_front() { [ "$(stat_field "${PID[$1]}" 8)" = "$2" ]; } # case process group
alone() { # case: its pane's process is the only one of its control group
    local group
    group=$(sed -n 's|^0::|/sys/fs/cgroup|p' "/proc/${PID[$1]}/cgroup") && [ "$(cat "$group/cgroup.procs")" = "${PID[$1]}" ]
}
idle() { at_prompt "$1" && in_front "$1" "${PID[$1]}" && [ -z "$(kid "$1")" ] && alone "$1"; }
# The processes without a controlling terminal that hold /dev/tty: one of
# them on this machine keeps every window.
orphans() {
    local link pid
    find /proc/[0-9]*/fd -maxdepth 1 -lname /dev/tty 2>/dev/null | while IFS= read -r link; do
        pid=${link#/proc/}; pid=${pid%%/*}
        [ "$(stat_field "$pid" 7)" != 0 ] || echo "$pid"
    done
}

# --- the fixtures
IDLE=(-e 'PS1=❯ ' -e PROMPT_COMMAND= -e HISTFILE=/dev/null -e INPUTRC=/dev/null bash --norc --noprofile -i)
STARTED=()
known() { # case window: note the window and the process of its pane
    W[$1]=$2 PID[$1]=$(tmux display-message -p -t "$2" '#{pane_pid}')
    STARTED+=("$(identity "${PID[$1]}")")
}
open_window() { known "$1" "$(tmux new-window -d -t '=acme:' -P -F '#{window_id}' "${IDLE[@]}")"; }
open_client() { # session [file [columns]]: what the client draws goes into the file
    TERM=xterm-256color script -q -f -c "${3:+stty cols $3 rows 24; }exec tmux attach-session -t '=$1'" "${2:-/dev/null}" <> "$T/keep" >/dev/null 2>&1 &
    CLIENTS+=("$(identity "$!")")
    STARTED+=("${CLIENTS[-1]}")
}
enter() { # case line: at the prompt, since a line sent before it stands is echoed twice
    within at_prompt "$1"
    tmux send-keys -t "${W[$1]}" -l "$2"
    tmux send-keys -t "${W[$1]}" Enter
}
# The stand-in for an agent. tmux names a script by its interpreter, which
# would be a shell in front; an agent carries a name of its own.
cat > "$T/claude" <<'EOF'
#!/usr/bin/env bash
[ -n "${named:-}" ] || named=1 exec -a claude bash "$0"
stty -icanon -echo
printf '❯ '
while :; do sleep 600; done
EOF
chmod +x "$T/claude"
front() { # case: the stand-in is in front and has drawn its prompt
    local k
    k=$(kid "$1") && in_front "$1" "$k" && at_prompt "$1" && [ "$(fact "$1" '#{pane_current_command}')" = claude ] \
        && [ -n "$(pgrep -P "$k" -x sleep)" ]
}
# case state notice: the shell is in front, the stand-in behind it in that
# state. The stand-in's own mark reads like a prompt, hence the notice.
behind() {
    local k
    k=$(kid "$1") && in_front "$1" "${PID[$1]}" && at_prompt "$1" && [ "$(stat_field "$k" 3)" = "$2" ] \
        && [ "$(stat_field "$(pgrep -P "$k" -x sleep)" 3)" = "$2" ] && [[ $(screen "$1") == *"$3"* ]]
}

CASES=(idle titled pressed attached viewed named split dead mode pipe linked state_empty state_zero reading
    front front_state stopped stopped_state behind behind_state fresh)
tmux new-session -d -s acme -x 80 -y 24 "${IDLE[@]}"
tmux new-session -d -s bravo -x 80 -y 24 "${IDLE[@]}"
known idle "$(tmux display-message -p -t '=acme:' '#{window_id}')"
known bravo "$(tmux display-message -p -t '=bravo:' '#{window_id}')"
for c in "${CASES[@]:1}"; do open_window "$c"; done
SID=$(tmux display-message -p -t '=acme:' '#{session_id}')

assert_ok "precondition: a pane is alone in a control group of its own" within alone idle
unnamed() { # what an identity without a start time is taken for, of a process that lives and of one that does not
    local one
    for one in "$BASHPID:" 99999999:; do
        ! ended "$one" || printf '%s has ended ' "$one"
        ! stop "$one" || printf '%s was stopped ' "$one"
    done
}
assert_eq "$(unnamed)" "" "precondition: an identity without a start time is neither ended nor to be stopped"
assert_eq "$(orphans)" "" "precondition: nothing on this machine holds /dev/tty without a controlling terminal"

build() { # case
    local w=${W[$1]}
    case "$1" in
        # a view nobody claimed: no reason, so idle must stay without one
        idle) tmux new-session -d -t =acme -s acme_2 \; select-window -t "=acme_2:$w" ;;
        titled) enter titled "printf '\\033]2;✳ old\\033\\\\'" ;;
        pressed) tmux select-window -t "=acme:$w"; open_client acme ;;
        attached) tmux new-session -d -t =acme -s acme_1 \; select-window -t "=acme_1:$w"; open_client acme_1 ;;
        viewed) tmux new-session -d -t =acme -s acme_123 \; select-window -t "=acme_123:$w" \; set-option -t '=acme_123:' @view 1 ;;
        named) tmux rename-window -t "$w" logs ;;
        # the pane a look would find has a program in front, so its reasons
        # would show
        split) tmux split-window -t "$w" sleep 600 ;;
        dead) tmux set-option -w -t "$w" remain-on-exit on; enter dead exit ;;
        mode) tmux copy-mode -t "$w" ;;
        pipe) tmux pipe-pane -t "$w" 'cat >/dev/null' ;;
        linked) tmux link-window -d -s "=acme:$w" -t '=bravo:' ;;
        state_empty) tmux set-option -p -t "$w" @claude_state '' ;;
        state_zero) tmux set-option -p -t "$w" @claude_state 0 ;;
        reading) enter reading 'read x' ;;
        front*|stopped*|behind*)
            [[ $1 != *_state ]] || tmux set-option -p -t "$w" @claude_state working
            enter "$1" "$T/claude"
            within front "$1"
            [[ $1 == front* ]] || tmux send-keys -t "$w" C-z
            # Started with & it would stop at once, on the first stty.
            [[ $1 != behind* ]] || { within behind "$1" T Stopped; enter "$1" bg; } ;;
    esac
}
state_of() { tmux show-options -pq -t "${W[$1]}" @claude_state; }
built() { # case: the state is there
    case "$1" in
        idle) idle idle && [ "$(on acme_2)" = "0  ${W[idle]}" ] ;;
        titled) idle titled && [ "$(fact titled '#{pane_title}')" = '✳ old' ] ;;
        pressed) idle pressed && [ "$(on acme)" = "1  ${W[pressed]}" ] ;;
        attached) idle attached && [ "$(on acme_1)" = "1  ${W[attached]}" ] ;;
        viewed) idle viewed && [ "$(on acme_123)" = "0 1 ${W[viewed]}" ] ;;
        named) idle named && [ "$(fact named '#{window_name}')" = logs ] ;;
        split) [ "$(fact split '#{window_panes} #{pane_current_command}')" = "2 sleep" ] ;;
        dead) [ ! -e "/proc/${PID[dead]}" ] && [[ $(screen dead) == *'Pane is dead'* ]] ;;
        mode) idle mode && [ "$(fact mode '#{pane_mode}')" = copy-mode ] ;;
        pipe) idle pipe && [ "$(fact pipe '#{pane_pipe}')" = 1 ] ;;
        linked) idle linked && [ "$(tmux list-windows -a -F '#{session_name} #{window_id}' | grep -c -x -e "acme ${W[linked]}" -e "bravo ${W[linked]}")" = 2 ] ;;
        state_empty) idle state_empty && [ "$(state_of state_empty)" = "@claude_state ''" ] ;;
        state_zero) idle state_zero && [ "$(state_of state_zero)" = '@claude_state 0' ] ;;
        reading) [ "$(seen reading)" = '0 ' ] && [ -z "$(kid reading)" ] && stty -a -F "$(fact reading '#{pane_tty}')" | grep -q ' icanon' ;;
        fresh) idle fresh && [ $((EPOCHSECONDS - $(fact fresh '#{window_activity}'))) -lt 2 ] ;;
        front) front front && [ -z "$(state_of front)" ] ;;
        front_state) front front_state && [ "$(state_of front_state)" = '@claude_state working' ] ;;
        stopped) behind stopped T Stopped && [ -z "$(state_of stopped)" ] ;;
        stopped_state) behind stopped_state T Stopped && [ "$(state_of stopped_state)" = '@claude_state working' ] ;;
        behind) behind behind S 'claude &' && [ -z "$(state_of behind)" ] ;;
        behind_state) behind behind_state S 'claude &' && [ "$(state_of behind_state)" = '@claude_state working' ] ;;
    esac
}
on() { tmux list-sessions -F '#{session_name}:#{session_attached} #{@view} #{window_id}' | sed -n "s/^$1://p"; } # session
young() { # the windows of acme whose stamp is less than two seconds old
    tmux list-windows -t '=acme' -F '#{window_id} #{window_activity}' | awk -v now="$EPOCHSECONDS" 'now - $2 < 2 { print $1 }'
}
listed() { tmux list-windows -t "=$1" -F '#{window_index}  #{window_id}'; } # session

for c in "${CASES[@]}"; do within idle "$c"; done
for c in "${CASES[@]}"; do build "$c"; done
for c in "${CASES[@]:0:${#CASES[@]}-1}"; do within built "$c" && BUILT[$c]=1; done
for c in front front_state stopped stopped_state behind behind_state; do
    k=$(kid "$c") && STARTED+=("$(identity "$k")" "$(identity "$(pgrep -P "$k" -x sleep)")")
done
STARTED+=("$(identity "$(tmux list-panes -t "${W[split]}" -F '#{pane_pid}' | tail -n 1)")")
sleep 3
echoed() { [ "$(fact fresh '#{cursor_x}')" = 3 ]; }
freshen() {
    # One after the other: when both reach the shell at once its line editor
    # takes the space back before it has drawn it, and nothing moves the
    # stamp.
    tmux send-keys -t "${W[fresh]}" Space
    within echoed
    tmux send-keys -t "${W[fresh]}" C-u
    within built fresh && BUILT[fresh]=1
}
freshen
assert_eq "$(young)" "${W[fresh]}" "precondition: every window but one has been quiet for two seconds"

# --- one dry run for all of them
# run command: leaves out, status, $T/err and in ms how long it took. The
# output goes through a file: a function substitution hands its shell's
# standard output on to every command in it, so with a pipe a process that
# the command leaves behind would be waited for as well.
run() {
    local began=$EPOCHREALTIME now
    "$@" >"$T/out" 2>"$T/err"; status=$?
    now=$EPOCHREALTIME
    out=$(cat "$T/out")
    ms=$(( (${now/[.,]/} - ${began/[.,]/}) / 1000 ))
}
# The status, the output, and the number of lines on standard error.
outcome() { echo "$status [$out] $(wc -l < "$T/err")"; }
numbers() { sed -E 's/  (close|keep  .*)$//' <<< "$out"; }
# says case: the text after the window's id. A state that was not built is an
# answer of its own, so a case cannot pass because its fixture failed.
says() {
    local line
    if [ -z "${BUILT[$1]:-}" ]; then echo "not built"; return; fi
    while IFS= read -r line; do
        if [[ $line =~ ^[0-9]+\ \ ${W[$1]}\ \ (.*)$ ]]; then echo "${BASH_REMATCH[1]}"; return; fi
    done <<< "$out"
    echo "no line for it"
}
run "$TIDY" acme
dry=$out
assert_eq "$status $(cat "$T/err")" "0 " "the dry run ends with 0 and without a word on standard error (it took $ms ms)"
assert_eq "$(numbers)" "$(listed acme)" "one line per window, in the order of the window numbers"

assert_eq "$(says idle)"          "close"                      "an idle shell, the current window of a view nobody claimed"
assert_eq "$(says titled)"        "close"                      "an idle shell with the title an agent left"
assert_eq "$(says pressed)"       "keep  2.shown 2.client"     "shown by a client of the holder"
assert_eq "$(says attached)"      "keep  2.shown 2.client"     "shown by a client of a view"
assert_eq "$(says viewed)"        "keep  2.shown"              "the current window of a view marked @view that has no client"
assert_eq "$(says named)"         "keep  4.named"              "named by hand"
assert_eq "$(says split)"         "keep  3.panes"              "split in two"
assert_eq "$(says dead)"          "keep  3.dead"               "the shell ended, the pane kept"
assert_eq "$(says mode)"          "keep  3.mode"               "in copy mode"
assert_eq "$(says pipe)"          "keep  3.pipe"                "piped"
assert_eq "$(says linked)"        "keep  1.linked"             "linked into another project"
assert_eq "$(says state_empty)"   "keep  6.state"              "an agent state set to the empty value"
assert_eq "$(says state_zero)"    "keep  6.state"              "an agent state set to 0"
assert_eq "$(says fresh)"         "keep  7.fresh"              "a space typed and taken back a second ago"
assert_eq "$(says reading)"       "keep  9.mode 10.line 10.col" "a shell inside read"
assert_eq "$(says front)"         "keep  5.front 5.pgrp 8.group 8.child 8.tty 8.open"         "an agent in front"
assert_eq "$(says front_state)"   "keep  5.front 5.pgrp 6.state 8.group 8.child 8.tty 8.open" "an agent in front, with its state"
assert_eq "$(says stopped)"       "keep  8.group 8.child 8.tty 8.open"                        "an agent stopped"
assert_eq "$(says stopped_state)" "keep  6.state 8.group 8.child 8.tty 8.open"                "an agent stopped, with its state"
assert_eq "$(says behind)"        "keep  8.group 8.child 8.tty 8.open"                        "an agent in the background"
assert_eq "$(says behind_state)"  "keep  6.state 8.group 8.child 8.tty 8.open"                "an agent in the background, with its state"

# --- the same project by a view's name and by a session's id
but_fresh() { grep -v " ${W[fresh]} " <<< "$out"; }
by_name=$(but_fresh)
run "$TIDY" acme_123
assert_eq "$status $(but_fresh)" "0 $by_name" "a view's name reads its project"
run "$TIDY" "$SID"
assert_eq "$status $(but_fresh)" "0 $by_name" "a session's id reads its project"

# --- the lines and the facts the closing form works with
facts() { tmux display-message -p -t "${W[$1]}" '#{window_index} #{window_id} #{pane_id} #{pane_pid} #{window_activity}'; }
lines=${ tidy_candidates acme "${W[pressed]}"; }; status=$?
assert_eq "$status $(grep " ${W[pressed]} " <<< "$lines")" "0 $(facts pressed) 2.shown 2.client 2.pressed" "candidates: the window the key was pressed in"
assert_eq "$(grep " ${W[idle]} " <<< "$lines")" "$(facts idle) -" "candidates: an idle shell"
# tmux walks the members by their ids, and lists the sessions by their names.
# shellcheck disable=SC2153  # tidy_candidates sets them
assert_eq "$TIDY_KEY|$TIDY_GEN|$TIDY_SID|$TIDY_GROUP|$TIDY_MEMBERS" \
    "acme|$(tmux display-message -p -t '=acme:' '#{start_time}-#{pid}|#{session_id}|#{session_group}')|$(tmux list-sessions -F '#{session_id}=#{session_name}' | grep '=acme' | sort -t '$' -k 2n | tr '\n' ' ')" \
    "candidates: the facts of the project"

# --- bad arguments
wrong_use() { # prints what did not end as a usage error
    local args
    while IFS='|' read -r -a args; do
        run "$TIDY" "${args[@]}"
        [ "$(outcome)" = "2 [] 1" ] || printf '%s: %s ' "${args[*]@Q}" "$(outcome)"
    done <<EOF
nosuch
acm
=acme
acme:
acm*
\$99999
${SID#\$}
--help
-x
acme|bravo
EOF
    run "$TIDY" ""
    [ "$(outcome)" = "2 [] 1" ] || printf 'the empty name: %s ' "$(outcome)"
    run "$TIDY"
    [ "$(outcome)" = "2 [] 1" ] || printf 'none, outside tmux: %s ' "$(outcome)"
}
assert_eq "$(wrong_use)" "" "a session that is not there, two of them, an option, an empty name, or none outside tmux: status 2 and one line"

# --- the closing form on the same windows, four at a time, from the client
# that is on the holder. What the dry run keeps has to live, and because of a
# rule: a window that only had no turn before the time was over would live as
# well, so every window of a batch has to have had its look, and the batch to
# end before its time does. A kill is sent for no window that is kept.
cat > "$T/note" <<'EOF'
#!/bin/sh
echo "$1 $2" >> "${0%/*}/points"
EOF
chmod +x "$T/note"
for c in "${CASES[@]}"; do built "$c" || unset "BUILT[$c]"; done
gen=$(tmux display-message -p '#{start_time}-#{pid}')
IFS=' ' read -r -a client < <(tmux list-clients -t =acme -F '#{client_name} #{client_pid} #{client_created}')
batches="" expected="" slowest=0
for ((i = 0; i < ${#CASES[@]}; i += 4)); do
    tuples=() closes=0
    for c in "${CASES[@]:i:4}"; do
        tuples+=("$(tmux display-message -p -t "$SID:${W[$c]}" '#{window_id}:#{window_index}:#{pane_id}:#{pane_pid}')")
        [[ $dry != *" ${W[$c]}  close"* ]] || closes=$((closes + 1))
        # It has been quiet for a while by now.
        [ "$c" != fresh ] || freshen
    done
    : > "$T/points"
    TMUX_TIDY_TEST_HOOK="$T/note" run "$TIDY" --close "$gen" "${client[@]}" "$SID" "${tuples[@]}"
    batches+="$(outcome) looks $(grep -c '^scan ' "$T/points") kills $(grep -c '^sent ' "$T/points")"$'\n'
    expected+="0 [closed $closes, kept $((${#tuples[@]} - closes))] 0 looks ${#tuples[@]} kills $closes"$'\n'
    [ "$ms" -le "$slowest" ] || slowest=$ms
done
assert_eq "$batches" "$expected" "the closing form on every state: each window had its look, and only what the dry run closes got a kill"
assert_ok "the closing form on every state: no batch ran into its time (the slowest took $slowest ms)" test "$slowest" -lt 2500
survivors=$(tmux list-windows -t =acme -F '#{window_id}')
fates() { # each case with its window and what became of it, or with "said" what the dry run said would
    local c word
    for c in "${CASES[@]}"; do
        if [ "${1:-}" = said ]; then word=$(out=$dry says "$c"); word=${word%% *}
        elif grep -q -x -- "${W[$c]}" <<< "$survivors"; then word=keep
        else word=close; fi
        echo "$c ${W[$c]} $word"
    done
}
assert_eq "$(fates)" "$(fates said)" "the closing form on every state: the windows that live are those the dry run keeps, an agent's in front, stopped or in the background among them"

# --- a small project for the rest. Its group is named after the view, as it
# can be after a restore. Its age does not matter from here on.
for s in acme acme_1 acme_2 acme_123; do tmux kill-session -t "=$s"; done
export TMUX_TIDY_QUIET=0
tmux new-session -d -s acme_123 -x 80 -y 24 "${IDLE[@]}"
tmux new-session -d -t =acme_123 -s acme
known one "$(tmux display-message -p -t '=acme:' '#{window_id}')"
open_window two
within idle one && within idle two
both() { listed "${2:-acme}" | sed "s/\$/  $1/"; } # text [session]: the output that says it of each window
run "$TIDY" acme
assert_eq "$(outcome)" "0 [$(both close)] 0" "control: both windows of the small project"
run env PATH="$T/bin:/usr/bin:/bin" "$TIDY" acme
assert_eq "$(outcome)" "0 [$(both close)] 0" "the look is found where ~/bin is not on PATH"

# --- run inside tmux: the pressing window
inside() { TMUX="$T/sock,1,0" TMUX_PANE="$1" run "$TIDY" "${@:2}"; } # pane arguments...
pressed_one() { both close | sed "s/ ${W[one]}  close/ ${W[one]}  keep  2.pressed/"; }
inside "$(fact one '#{pane_id}')"
assert_eq "$(outcome)" "0 [$(pressed_one)] 0" "in a pane, without a session: its project, and its window is the pressed one"
inside "$(fact one '#{pane_id}')" acme_123
assert_eq "$(outcome)" "0 [$(pressed_one)] 0" "in a pane, with a session"
inside %99999
assert_eq "$(outcome)" "4 [] 1" "in a pane tmux does not know"
TMUX_PANE="$(fact one '#{pane_id}')" run "$TIDY"
assert_eq "$(outcome)" "2 [] 1" "TMUX_PANE without TMUX is not inside tmux"

# --- the other project, one session without a group, with a terminal on it
tmux select-window -t "=bravo:${W[bravo]}"
open_client bravo
on_bravo() { [ "$(on bravo)" = "1  ${W[bravo]}" ] && at_prompt bravo; }
assert_ok "precondition: a client shows the first window of bravo" within on_bravo
run "$TIDY" bravo
BUILT[bravo]=1
assert_eq "$(numbers)" "$(listed bravo)" "from bravo: its own windows"
assert_eq "$(grep -c -e " ${W[one]} " -e " ${W[two]} " <<< "$out")" "0" "from bravo: no window of acme"
assert_eq "$(says linked)" "keep  1.group" "a project without a group: an idle shell"
assert_eq "$(says bravo)" "keep  1.group 2.shown 2.client" "a project without a group: shown by its client"
enter bravo "'$TIDY' > '$T/typed'; echo \$? > '$T/typed.status'"
typed() { [ -s "$T/typed.status" ]; }
within typed
out=$(cat "$T/typed") status=$(cat "$T/typed.status")
assert_eq "$status $(numbers)" "0 $(listed bravo)" "typed in a pane, its output in a file: the windows of that pane's project"
# The script is in front of its own pane, and its own descriptors on the
# pane's terminal are not a reason (no 8.open).
assert_eq "$(says bravo)" "keep  1.group 2.shown 2.client 2.pressed 5.pgrp 7.fresh 8.group 8.child 8.tty 9.mode 10.line 10.col" "typed in a pane: that pane"

# --- tmux or the look fails. Each prints its answer first, so it is the
# status that has to be read.
for command in list-sessions list-windows; do
    SHIM_FAIL=$command run "$TIDY" acme
    assert_eq "$(outcome)" "4 [] 1" "tmux fails at $command"
done
# The screen is asked for with the same command, and an answer of a call
# that failed is not a screen that was read.
SHIM_FAIL=display-message run "$TIDY" acme
assert_eq "$(outcome)" "0 [$(both 'keep  1.unread 10.unread')] 0" "tmux fails when it is asked for the members of the group, and for the screen"
SHIM_HANG=list-windows run timeout 10 "$TIDY" acme
assert_eq "$(outcome)" "4 [] 1" "tmux does not answer"
cat > "$T/stand-in/tmux-tidy-look" <<EOF
#!/usr/bin/env bash
echo \$\$ > "$T/stand-in/pid"
[ ! -e /proc/\$\$/fd/9 ] || echo look >> "$T/inherited"
[ "\$LOOK" != hangs ] || exec sleep 30
[ "\$LOOK" != slow ] || sleep 1
if [ "\$LOOK" = once ]; then [ ! -e "$T/stand-in/looked" ] || exit 1; : > "$T/stand-in/looked"; fi
"$HERE/../tmux-tidy-look" | case "\$LOOK" in
    passes_on|fails|slow|once) cat ;;
    skips) tail -n +2 ;;
    other_start) awk '{ \$2 = 1; print }' ;;
    not_known) awk '{ \$2 = \$3 = "-"; print \$0, "5.unread" }' ;;
    new_word) sed 's/\$/ 9.new 5.unread/' ;;
    silent) cat > /dev/null ;;
    bare) awk '{ \$2 = \$3 = "-"; print }' ;;
    broken) awk '{ print; print " 8.child" }' ;;
    differs) awk '{ print; \$2 = 1; print }' ;;
esac
[ "\$LOOK" != fails ]
EOF
chmod +x "$T/stand-in/tmux-tidy-look"
look_that() { LOOK=$1 PATH="$T/stand-in:$PATH" run timeout 10 "$TIDY" acme; }
look_that fails
assert_eq "$(outcome)" "4 [] 1" "the look fails"
look_that hangs
assert_eq "$(outcome)" "4 [] 1" "the look does not end"
assert_nofile "/proc/$(cat "$T/stand-in/pid")" "the look that did not end was stopped"
look_that skips
assert_eq "$(outcome)" "0 [$(both close | sed '1s/close/keep  5.unread 8.unread 9.unread/')] 0" "the look leaves a window out"
look_that other_start
assert_eq "$(outcome)" "0 [$(both 'keep  5.changed')] 0" "the pane's process is another one than in the look"
# The look says 5.unread with every value it does not know, so such a window
# is kept; a changed process would add 5.changed to it.
look_that not_known
assert_eq "$(outcome)" "0 [$(both 'keep  5.unread')] 0" "what the look does not know is not compared, and its own word keeps the window"
look_that new_word
assert_eq "$(outcome)" "0 [$(both 'keep  5.unread 9.new')] 0" "a word the script does not know keeps the window"
# The script does not rest on the look saying 5.unread itself, nor on its
# answer being whole: a reason that slid onto a line of its own (a path that
# ends in a line break did that) would otherwise be lost, and the window with it.
look_that bare
assert_eq "$(outcome)" "0 [$(both 'keep  5.unread')] 0" "a value the look does not know keeps the window, whatever the look says of it"
look_that broken
assert_eq "$(outcome)" "4 [] 1" "an answer of the look with a line that is no record is no answer"
look_that differs
assert_eq "$(outcome)" "0 [$(both 'keep  5.unread')] 0" "two answers for one window that do not agree keep it"
rm -f "$T/inherited"
exec 9>"$T/lock"
lines=$(LOOK=passes_on PATH="$T/stand-in:$PATH" tidy_candidates acme -)
exec 9>&-
assert_eq "$(grep -c -- ' -$' <<< "$lines")" "2" "descriptor 9: the project was read with the lock's descriptor open"
assert_nofile "$T/inherited" "descriptor 9: neither tmux nor the look inherits it"

# --- rule 1, the group. A session that joins after the sessions were listed
# is in the member list a kill is guarded with, so it has to count.
SHIM_JOIN=list-sessions run "$TIDY" acme
assert_eq "$(tmux display-message -p -t '=other:' '#{session_group}')" "acme_123" "precondition: a third session joined the group"
assert_eq "$(outcome)" "0 [$(both 'keep  1.group')] 0" "a session that is no view joins while the dry run reads"
run "$TIDY" acme
assert_eq "$(outcome)" "0 [$(both 'keep  1.group')] 0" "a session that is no view is in the group"
tmux kill-session -t =other
# White space in a member's name: one name only ends in a space, the other
# holds what reads like one more member.
id_of() { # name: the id of the member of the group that has exactly this name
    local id group name
    while IFS=: read -r id group name; do
        [ "$group:$name" != "acme_123:$1" ] || echo "$id"
    done < <(tmux list-sessions -F '#{session_id}:#{session_group}:#{session_name}')
}
# shellcheck disable=SC2016  # the $ is part of the name
for name in 'acme_2 ' 'acme_1 $9=acme_2'; do
    tmux new-session -d -t =acme -s "$name"
    id=$(id_of "$name")
    assert_eq "${id:0:1}" "\$" "precondition: [$name] is in the group"
    run "$TIDY" acme
    assert_eq "$(outcome)" "0 [$(both 'keep  1.group')] 0" "white space in a member's name: [$name]"
    [ -z "$id" ] || tmux kill-session -t "$id"
done
SHIM_JOIN=list-sessions SHIM_NAME='acme_2 ' run "$TIDY" acme
id=$(id_of 'acme_2 ')
assert_eq "${id:0:1}" "\$" "precondition: [acme_2 ] joined the group"
assert_eq "$(outcome)" "0 [$(both 'keep  1.group')] 0" "white space in the name of a member that joins while the dry run reads"
[ -z "$id" ] || tmux kill-session -t "$id"
tmux rename-session -t =acme 'a}b' \; rename-session -t =acme_123 'a}b_123'
run "$TIDY" 'a}b'
assert_eq "$(outcome)" "0 [$(both 'keep  1.group' 'a}b')] 0" "a key the kill condition cannot carry"
tmux rename-session -t '=a}b' acme \; rename-session -t '=a}b_123' acme_123
tmux new-session -d -t =bravo -s acme_7
run "$TIDY" acme_7
assert_eq "$(numbers)" "$(listed bravo)" "a view in another project's group: the windows are those of its group"
assert_eq "$(says linked)" "keep  1.holder" "a view in another project's group: the holder is not in it"
tmux kill-session -t =acme
run "$TIDY" acme_123
assert_eq "$(outcome)" "0 [$(both 'keep  1.holder' acme_123)] 0" "the holder was killed and a view lives"
# The group keeps the name it was made with.
tmux kill-session -t =acme_123
tmux new-session -d -s 'a}b' -x 80 -y 24 "${IDLE[@]}"
tmux new-session -d -t '=a}b' -s acme_1 \; rename-session -t '=a}b' acme
known one "$(tmux display-message -p -t '=acme:' '#{window_id}')"
within idle one
assert_eq "$(tmux display-message -p -t '=acme:' '#{session_group}')" "a}b" "precondition: a group with a brace in its name"
run "$TIDY" acme
assert_eq "$(outcome)" "0 [$(both 'keep  1.group')] 0" "a group name the kill condition cannot carry"

# --- what no state of a project reaches, directly: a holder that went away
# or changed its name between the two listings
holder_gone() ( # members
    TIDY_SID="\$1" TIDY_KEY=acme TIDY_GROUP=acme TIDY_MEMBERS=$1
    tidy_group_reason
)
assert_eq "$(holder_gone "\$1=acme \$2=acme_1 ")" "" "the group: a holder and its view"
assert_eq "$(holder_gone "\$2=acme_1 ")" "1.holder" "the group: only the view is left"
assert_eq "$(holder_gone "\$1=acme_9 \$2=acme_1 ")" "1.holder" "the group: the holder has another name"

# --- the pane's process once more, directly
assert_eq "$(tidy_same_process $$ "$(stat_field $$ 22)" "$(readlink /proc/$$/exe)")" "" "same process: this one"
assert_eq "$(tidy_same_process $$ 1 /usr/bin/bash)" "5.changed" "same process: another start time"
assert_eq "$(tidy_same_process $$ "$(stat_field $$ 22)" /usr/bin/dash)" "5.changed" "same process: another executable"
assert_eq "$(tidy_same_process $$ - -)" "" "same process: nothing known to compare with"
assert_eq "$(tidy_same_process 99999999 1 /usr/bin/bash)" "5.unread" "same process: no such process"
# A shell whose file is gone, as after an upgrade, with a name that looks
# like the end of a name: it asks about itself.
cp /usr/bin/bash "$T/a) b (c"
# shellcheck disable=SC2016  # expanded by the bash that is started
own=$("$T/a) b (c" -c 'rm "$1"; source "$2"; readlink /proc/$$/exe
    IFS= read -r stat < /proc/$$/stat; read -r -a f <<< "${stat##*) }"; echo "[$(tidy_same_process $$ "${f[19]}" "$1")]"' - "$T/a) b (c" "$TIDY")
assert_eq "$own" "$T/a) b (c (deleted)"$'\n[]' "same process: a shell whose file was replaced"
# shellcheck disable=SC2016  # expanded by the bash that is started
assert_eq "$(env -u TMUX_TIDY_QUIET bash -c 'source "$1"; echo "$TIDY_QUIET"' - "$TIDY")" "6" "quiet is six seconds unless a test says otherwise"

# --- the closing form, on a server of its own. A project has five idle
# windows, a holder and a view of it, both on the first window. acme is for
# the runs that close nothing; every run that closes has a project of its own.
teardown
export TMUX_TIDY_QUIET=2
CLOSING=(five keys client session rename split mode state respawn link move kill
    holder lost max foreign pane leave slow once late sessions)
note_panes() { # session
    local pid
    while IFS= read -r pid; do STARTED+=("$(identity "$pid")"); done < <(tmux list-panes -s -t "=$1" -F '#{pane_pid}' 2>/dev/null)
}
project() { # key
    local i
    tmux new-session -d -s "$1" -x 80 -y 24 "${IDLE[@]}"
    tmux new-session -d -t "=$1" -s "${1}_1"
    for i in 2 3 4 5; do tmux new-window -d -t "=$1:" "${IDLE[@]}"; done
}
declare -A SHOWN
show_one() { # key view [file]: a sixth window, shown by a client on the view
    SHOWN[$1]=$(tmux new-window -d -t "=$1:" -P -F '#{window_id}' "${IDLE[@]}")
    tmux select-window -t "=$2:${SHOWN[$1]}"
    open_client "$2" "${3:-}"
}
tmux new-session -d -s bravo -x 80 -y 24 "${IDLE[@]}"
# With this setting every later number is another one after the first kill.
tmux set-option -g renumber-windows on
project acme
show_one acme acme_1 "$T/drawn"
for c in "${CLOSING[@]}"; do project "acme-$c"; done
show_one acme-client acme-client_1
show_one acme-leave acme-leave_1
# The holder was on the second window before it came to the first, so it goes
# back there when the first is closed.
tmux select-window -t "=acme-sessions:1" \; select-window -t "=acme-sessions:0" \; select-window -t "=acme-sessions_1:1"
tmux new-session -d -t =acme-sessions -s acme-sessions_2
show_one acme-sessions acme-sessions_2
for s in bravo acme "${CLOSING[@]/#/acme-}"; do note_panes "$s"; done
clients_there() { [ "$(tmux list-clients | wc -l)" = 4 ]; }
settled() { [ "$(tmux list-panes -a -F '#{cursor_x} #{pane_current_command}' | sort -u)" = "2 bash" ]; }
quiet() { [ "$(tmux list-windows -a -F '#{window_activity}' | sort -n | tail -n 1)" -le $((EPOCHSECONDS - 2)) ]; }
assert_ok "precondition: four clients are attached" within clients_there
assert_ok "precondition: every window shows a prompt" within settled
assert_ok "precondition: every window has been quiet for two seconds" within quiet
gen=$(tmux display-message -p '#{start_time}-#{pid}')
foreign=$(tmux list-windows -t =bravo -F '#{window_id}:#{window_index}:#{pane_id}:#{pane_pid}')

# The windows are handled by their numbers, the first one last, since the
# sessions are on it. So the second one handled is the third by number.
take() { # key: a project for the runs that follow, its windows as the question would name them
    local number wid pane pid reasons lines
    key=$1 ids=() tuples=() client=(- - -)
    sid=$(tmux display-message -p -t "=$1:" '#{session_id}')
    lines=${ tidy_candidates "$1" -; }
    while IFS=' ' read -r number wid pane pid _ reasons; do
        [ "$reasons" != - ] || { ids+=("$wid"); tuples+=("$wid:$number:$pane:$pid"); }
    done <<< "$lines"
    second=${ids[2]:-none}
    assert_eq "${#ids[@]}" "5" "precondition: $1 has five windows to close"
}
press_from() { # session: the runs that follow name the client that is on it
    IFS=' ' read -r -a client < <(tmux list-clients -t "=$1" -F '#{client_name} #{client_pid} #{client_created}')
    assert_eq "${#client[@]} $(on "$1")" "3 1  ${SHOWN[$key]}" "precondition: a client on $1 shows a window that is not among the five"
}
# What the server noted as put on that client's status line, the newest first.
messages() { tmux show-messages -t "${client[0]}" 2>/dev/null | sed -n "s|^.* ${client[0]} message: ||p"; }
close() { # [--key] tuple...: one run on that project, and whether its lock is free right after it
    local key_form=() before
    [ "${1:-}" != --key ] || { key_form=(--key); shift; }
    before=$(messages | wc -l)
    rm -f "$T/hooked" "$T/changed" "$T/marker"
    run "$TIDY" --close "${key_form[@]}" "$gen" "${client[@]}" "$sid" "$@"
    if flock -n "$T/tmux-attach-$key.lock" true; then lock=free; else lock=busy; fi
    told=$(messages | head -n "-$before")
}
alive() { # which of the five windows are still on the server, each after a space
    local wid all
    all=$(tmux list-windows -a -F '#{window_id}')
    for wid in "${ids[@]}"; do ! grep -q -x -- "$wid" <<< "$all" || printf ' %s' "$wid"; done
}
# The status, the output, the text on standard error, the lock, and what is left.
said() { echo "$status [$out] [$(cat "$T/err")] $lock$(alive)"; }
windows() { tmux list-windows -t "=$1" -F '#{window_id}' 2>/dev/null; } # session

# The command of the tests' named points. It notes each point it is called at
# and, at HOOK_AT, makes one change (HOOK_DO) and notes that it is there. KEY
# is the project's, CLIENT the pressing client's name.
cat > "$T/hook" <<'EOF'
#!/usr/bin/env bash
T=${0%/*} w=$2
echo "$1 $w" >> "$T/hooked"
[ ! -e /proc/$$/fd/9 ] || echo "hook $1" >> "$T/inherited"
[ "$1 $w" = "$HOOK_AT" ] || exit 0
fact() { tmux display-message -p -t "$w" "$1"; }
in_session() { tmux list-windows -t "=$1" -F '#{window_id}' | grep -c -x -- "$w"; }
holder() { tmux display-message -p -t "=$KEY:" '#{session_id}'; }
pid=$(fact '#{pane_pid}') first_holder=$(holder)
case $HOOK_DO in
    keys) tmux send-keys -t "$w" -l "> '$T/marker'"; tmux send-keys -t "$w" Enter ;;
    client|session) tmux select-window -t "=${KEY}_1:$w" ;;
    rename) tmux rename-window -t "$w" logs ;;
    split) tmux split-window -t "$w" sleep 600 ;;
    mode) tmux copy-mode -t "$w" ;;
    state) tmux set-option -p -t "$w" @claude_state working ;;
    respawn) tmux respawn-pane -k -t "$w" ;;
    link) tmux link-window -d -s "=$KEY:$w" -t '=bravo:' ;;
    move) tmux move-window -d -s "=$KEY:$w" -t '=bravo:' ;;
    kill) tmux kill-window -t "=$KEY:$w" ;;
    holder) tmux kill-session -t "=$KEY"; tmux new-session -d -t "=${KEY}_1" -s "$KEY" ;;
    leave) tmux detach-client -t "$CLIENT" ;;
    sleeper) sleep 30 </dev/null >/dev/null 2>&1 & read -r -a stat < "/proc/$!/stat"; echo "$!:${stat[21]}" > "$T/sleeper" ;;
esac
there() {
    case $HOOK_DO in
        keys) [ -e "$T/marker" ] ;;
        client) [ "$(tmux list-clients -t "=${KEY}_1" -F '#{window_id}')" = "$w" ] ;;
        session) [ "$(fact '#{window_active_sessions} #{window_active_clients}')" = "1 0" ] ;;
        rename) [ "$(fact '#{window_name}')" = logs ] ;;
        split) [ "$(fact '#{window_panes}')" = 2 ] ;;
        mode) [ "$(fact '#{pane_mode}')" = copy-mode ] ;;
        state) [ "$(fact '#{@claude_state}')" = working ] ;;
        respawn) [ "$(fact '#{pane_pid}')" != "$pid" ] ;;
        link) [ "$(in_session "$KEY") $(in_session bravo)" = "1 1" ] ;;
        move) [ "$(in_session "$KEY") $(in_session bravo)" = "0 1" ] ;;
        kill) ! tmux list-windows -a -F '#{window_id}' | grep -q -x -- "$w" ;;
        holder) [[ "$(holder) $first_holder $(in_session "$KEY")" =~ ^(\$[0-9]+)\ (\$[0-9]+)\ 1$ && ${BASH_REMATCH[1]} != "${BASH_REMATCH[2]}" ]] ;;
        leave) ! tmux list-clients -F '#{client_name}' | grep -q -x -- "$CLIENT" ;;
    esac
}
for ((i = 0; i < 40; i++)); do
    if there; then : > "$T/changed"; break; fi
    sleep 0.05
done
# Long enough that less than half a second of the three is left after it,
# however little the run had used before.
[ "$HOOK_DO" != late ] || sleep 2.5
EOF
chmod +x "$T/hook"
hooked() { # change point tuple...: one run in which the hook does that to the second window handled
    HOOK_DO=$1 HOOK_AT="$2 $second" KEY=$key CLIENT=${client[0]} TMUX_TIDY_TEST_HOOK="$T/hook" close "${@:3}"
    [ -e "$T/changed" ] || out="the change was not there: $out"
    note_panes "$key"
}

# The stand-in for the search for a running restore: it says what PGREP is.
mkdir "$T/no-pgrep"
cat > "$T/no-pgrep/pgrep" <<'EOF'
#!/bin/sh
echo "$*" >> "${0%/*}/asked"
exit "$PGREP"
EOF
chmod +x "$T/no-pgrep/pgrep"
# close_beside status home [--key] tuple...: a run in which that search ends
# with the status, from another home, so that no file of the real one counts.
close_beside() {
    rm -f "$T/no-pgrep/asked"
    PGREP=$1 HOME=$2 PATH="$T/no-pgrep:$PATH:$HERE/.." close "${@:3}"
}
mkdir "$T/home" "$T/home_without_restore"
: > "$T/home_without_restore/tmux_no_auto_restore"
rm -f "$T/inherited"

# --- the closing form: what closes nothing. All five windows are named each
# time, and what is left are all five.
take acme
all=${ids[*]}
exec 8>"$T/tmux-attach-acme.lock"
flock -n 8
close "${tuples[@]}"
exec 8>&-
assert_eq "$(said)" "3 [] [tmux-tidy: the project is busy, nothing closed] busy $all" "close: the lock is held by someone else"
assert_ok "close: a busy lock is waited for (it took $ms ms)" test "$ms" -ge 1900
XDG_RUNTIME_DIR="$T/nosuch" close "${tuples[@]}"
assert_eq "$(said)" "3 [] [tmux-tidy: the lock cannot be opened, nothing closed] free $all" "close: the lock cannot be opened"
gen=1-1 close "${tuples[@]}"
assert_eq "$(said)" "2 [] [tmux-tidy: this is another tmux server, nothing closed] free $all" "close: another server than the one that asked"
sid=\$99999 close "${tuples[@]}"
assert_eq "$(said)" "2 [] [tmux-tidy: there is no session \$99999, nothing closed] free $all" "close: no such session"
IFS=: read -r wid number pane pid <<< "${tuples[3]}"
renumbered=("${tuples[@]:0:3}" "$wid:$((number + 1)):$pane:$pid" "${tuples[4]}")
close "${renumbered[@]}"
assert_eq "$(said)" "0 [the windows changed, press the key again] [] free $all" "close: a window has another number than in the question"
SHIM_RENAME=show-option close "${tuples[@]}"
assert_eq "$(tmux display-message -p -t "$sid:" '#{session_name}')" "other" "precondition: the session was renamed after its lock was chosen"
tmux rename-session -t =other acme
assert_eq "$(said)" "3 [] [tmux-tidy: the session belongs to another project now, nothing closed] free $all" "close: the session belongs to another project by the time the lock is held"

press_from acme_1
there=("${client[@]}")
close_as() { # client pid created: a run for that client, with a window that is nowhere
    client=("$@")
    close "${tuples[@]}" @99999:9:%99999:1
    client=("${there[@]}")
}
nobody="0 [closed 0, kept 5, gone 1] [] free $all"
close_as /dev/pts/nosuch "${client[@]:1}"
assert_eq "$(said)" "$nobody" "close: a client that is not there, and a window that is nowhere"
close_as "${client[0]}" 1 "${client[2]}"
assert_eq "$(said)" "$nobody" "close: the client's name belongs to another process"
close_as "${client[@]:0:2}" 1
assert_eq "$(said)" "$nobody" "close: the client was made at another time"

for command in display-message list-clients list-sessions list-windows; do
    SHIM_FAIL=$command close "${tuples[@]}"
    assert_eq "$(said)" "4 [] [tmux-tidy: tmux or the processes could not be read, nothing closed] free $all" "close: tmux fails at $command"
done
LOOK=fails PATH="$T/stand-in:$PATH" close "${tuples[@]}"
assert_eq "$(said)" "4 [] [tmux-tidy: tmux or the processes could not be read, nothing closed] free $all" "close: the look fails"
SHIM_LIE=if-shell close "${tuples[@]}"
assert_eq "$(said)" "0 [closed 0, kept 5] [] free $all" "close: a window tmux calls closed is still there"
SHIM_LIE=if-shell SHIM_FAIL='list-windows -a -F' close "${tuples[@]}" @99999:9:%99999:1
assert_eq "$(said)" "0 [closed 5, kept 1] [] free $all" "close: without the listing at the end the answers alone decide"
# Each kill is waited for a whole second, so two or three can be sent.
SHIM_HANG=if-shell TMUX_TIDY_TEST_HOOK="$T/hook" close "${tuples[@]}"
sent=$(grep -c '^sent ' "$T/hooked")
assert_eq "$(said)" "0 [closed 0, kept $((5 - sent)), not known $sent] [] free $all" "close: no kill is answered"
assert_ok "close: no kill is answered, and the time is over with windows left" test "$sent" -lt 5
assert_ok "close: no kill is answered, and it ends all the same (it took $ms ms)" test "$ms" -lt 3500
# The time can also run out inside a look. That is no failure of tmux or of
# the look, also when nothing was sent before it.
LOOK=slow PATH="$T/stand-in:$PATH" close "${tuples[@]/:%/:%9999}"
assert_eq "$(said)" "0 [closed 0, kept 5] [] free $all" "close: every window has another pane, and the time is over during a look"

# The session of the question ends between the choice of the lock and the
# reading under it. It is a view here, so the project stays as it was.
tmux new-session -d -t =acme -s acme_9
view=$(tmux display-message -p -t =acme_9: '#{session_id}')
sid=$view SHIM_END=show-option close "${tuples[@]}"
assert_fail "precondition: the session ended during the run" tmux has-session -t =acme_9
assert_eq "$(said)" "2 [] [tmux-tidy: there is no session $view, nothing closed] free $all" "close: the session is gone by the time the lock is held"

# A restore of the session plugin, asked for as tmux-attach does.
tmux set-option -g @continuum-restore on
for answer in 0 3; do
    close_beside "$answer" "$T/home" "${tuples[@]}"
    assert_eq "$(said)" "3 [] [tmux-tidy: a restore is running or cannot be ruled out, nothing closed] free $all" \
        "close: the search for a restore ends with $answer"
done

wrong_close() { # prints what did not end as a usage error; each argument in turn is a bad one
    local good=("$gen" "${client[@]}" "$sid" "${tuples[@]}") i bad args
    while IFS='|' read -r i bad; do
        args=("${good[@]}")
        args[i]=$bad
        run "$TIDY" --close "${args[@]}"
        [ "$(outcome)" = "2 [] 1" ] || printf '%s|%s: %s ' "$i" "$bad" "$(outcome)"
    done <<EOF
0|
0|1
0|1-2-3
1|
1|-
1|-x
1|two words
2|-
2|x
3|-
3|
4|
4|acme
4|=acme
5|
5|${ids[0]}
5|${tuples[0]#@}
5|${ids[0]}:x:%1:1
5|${ids[0]}:0:1:1
5|${ids[0]}:0:%1:
5|${tuples[0]}:1
9|${tuples[0]}
9|${ids[0]}:9:%9:9
EOF
    run "$TIDY" --close "${good[@]:0:5}"
    [ "$(outcome)" = "2 [] 1" ] || printf 'no window: %s ' "$(outcome)"
    run "$TIDY" --close
    [ "$(outcome)" = "2 [] 1" ] || printf 'nothing at all: %s ' "$(outcome)"
}
assert_eq "$(wrong_close)$(alive)" " $all" "close: a bad argument, the same window twice, no window: status 2 and one line"

# From the key: nothing printed, status 0, and the text on the client.
close --key "${tuples[@]}" "${tuples[0]}"
assert_eq "$(said) $told" "0 [] [] free $all tmux-tidy: bad arguments for --close, nothing closed" "close --key: a bad argument"
gen=1-1 close --key "${tuples[@]}"
assert_eq "$(said) $told" "0 [] [] free $all tmux-tidy: this is another tmux server, nothing closed" "close --key: another server"
close --key "${renumbered[@]}"
assert_eq "$(said) $told" "0 [] [] free $all tmux-tidy: the windows changed, press the key again" "close --key: another number"
close_beside 3 "$T/home" --key "${tuples[@]}"
assert_eq "$(said) $told" "0 [] [] free $all tmux-tidy: a restore is running or cannot be ruled out, nothing closed" "close --key: a restore"
client[0]=/dev/pts/nosuch
close --key "${tuples[@]}"
assert_eq "$(said)" "0 [] [] free $all" "close --key: a client that is not there"
client=(- - -)
close --key "${tuples[@]}"
assert_eq "$(said)" "0 [] [] free $all" "close --key: without a client"
client=("${there[@]}")
run "$TIDY" --close --key
assert_eq "$(outcome)" "0 [] 0" "close --key: without anything else"
# tmux reads #{ and % in a message, and #[ once more when it draws it.
# shellcheck disable=SC2016  # expanded by tmux, if it were
tidy_tell "${client[@]}" 'at 100% %H #{pid} #[fg=red]#'
drawn() { grep -a -q -F 'at 100% %H #{pid} #[fg=red]#' "$T/drawn"; }
assert_ok "a message is shown as it is" within drawn

# --- the closing form: what it closes. The first run is the plain one, with
# the search for a restore asked and answered with none.
take acme-five
assert_eq "$(on acme-five)|$(on acme-five_1)" "0  ${ids[0]}|0  ${ids[0]}" "precondition: the holder and its view are on a window of the list"
close_beside 1 "$T/home" "${tuples[@]}"
assert_eq "$(said)" "0 [closed 5, kept 0] [] free" "five idle windows are closed (it took $ms ms)"
assert_eq "$(windows acme-five)" "" "and are gone from the holder"
assert_file "$T/no-pgrep/asked" "with the restore switched on it is searched for"
take acme-max
TMUX_TIDY_MAX=3 close_beside 3 "$T/home_without_restore" "${tuples[@]}"
assert_eq "$(said)" "0 [closed 3, kept 2 (3 of 5)] [] free ${ids[0]} ${ids[4]}" "at most three in one run: the first three in the order of closing"
assert_nofile "$T/no-pgrep/asked" "with the file that switches the restore off it is not searched for"
tmux set-option -gu @continuum-restore

# One change to the second window handled, between its look and its kill.
after_look() { # change text message ["and is gone"]
    local left
    take "acme-$1"
    left=" $second"
    [ -z "${4:-}" ] || left=""
    [ "$1" != client ] || press_from acme-client_1
    hooked "$1" looked "${tuples[@]}"
    assert_eq "$(said)" "0 [$2] [] free$left" "after the look: $3"
}
after_look keys    "closed 4, kept 1"         "a line is typed and has run"
after_look client  "closed 4, kept 1"         "a client is switched to the window"
after_look session "closed 4, kept 1"         "a session without a client selects it"
after_look rename  "closed 4, kept 1"         "it is named by hand"
after_look split   "closed 4, kept 1"         "it is split"
after_look mode    "closed 4, kept 1"         "it is in copy mode"
after_look state   "closed 4, kept 1"         "an agent's state is set"
after_look respawn "closed 4, kept 1"         "its pane has a new shell"
after_look link    "closed 4, kept 1"         "it is linked into another project"
after_look move    "closed 4, kept 0, gone 1" "it is moved to another project"
assert_eq "$(windows bravo | grep -c -x -- "$second")" "1" "after the look: the window that was moved lives in the other project"
after_look kill    "closed 4, kept 0, gone 1" "someone else closes it" "and is gone"

# With the holder every window of the question is out of reach: the kill of
# the second one finds none, and the others are not even looked at.
take acme-holder
hooked holder looked "${tuples[@]}"
assert_eq "$(said)" "0 [closed 1, kept 4] [] free ${ids[0]} ${ids[2]} ${ids[3]} ${ids[4]}" "after the look: the holder is replaced by another session of its name"

# The answer about one window is lost. The points show the order as well: by
# number, and the window the sessions are on last. And they show that a
# window is looked at when its turn comes and not before.
take acme-lost
SHIM_SWALLOW=$second hooked note sent "${tuples[@]}"
assert_eq "$(said)" "0 [closed 4, kept 0, not known 1] [] free" "a kill whose answer is lost"
assert_eq "$(tr '\n' ' ' < "$T/hooked")" \
    "$(for i in 1 2 3 4 0; do printf 'scan %s looked %s sent %s ' "${ids[i]}" "${ids[i]}" "${ids[i]}"; done)" "the order of closing, and no window is looked at before its own turn"

# What the hook leaves running must not hold the lock.
take acme-foreign
hooked sleeper looked "${tuples[@]}" "$foreign"
sleeper=$(cat "$T/sleeper")
STARTED+=("$sleeper")
assert_fail "precondition: what the hook started lives on" ended "$sleeper"
assert_eq "$(said)" "0 [closed 5, kept 1] [] free" "a window of another project among them, and a hook that leaves a process behind"
assert_eq "$(windows bravo | grep -c -x -- "${foreign%%:*}")" "1" "the window of the other project is still there"
stop "$sleeper"

# Between the question and the run: another pane, another process, and a
# program started in the background of a third window.
take acme-pane
IFS=: read -r wid number pane pid <<< "${tuples[1]}"
tuples[1]=$wid:$number:%99999:$pid
IFS=: read -r wid number pane pid <<< "${tuples[2]}"
tuples[2]=$wid:$number:$pane:1
W[later]=${ids[3]} PID[later]=${tuples[3]##*:}
enter later 'sleep 600 &'
has_kid() { [ -n "$(kid later)" ] && at_prompt later; }
assert_ok "precondition: a program runs in the background of one window" within has_kid
STARTED+=("$(identity "$(kid later)")")
close "${tuples[@]}"
assert_eq "$(said)" "0 [closed 2, kept 3] [] free ${ids[1]} ${ids[2]} ${ids[3]}" "since the question: another pane, another process, a program started"

take acme-leave
press_from acme-leave_1
hooked leave looked "${tuples[@]}"
assert_eq "$(said)" "0 [closed 1, kept 4] [] free ${ids[0]} ${ids[2]} ${ids[3]} ${ids[4]}" "the client goes away before the second kill"

take acme-slow
LOOK=slow PATH="$T/stand-in:$PATH" close "${tuples[@]}"
kept=$(alive | wc -w)
assert_eq "$(outcome) $lock" "0 [closed $((5 - kept)), kept $kept] 0 free" "a look that takes a second: what was not reached is kept"
assert_ok "a look that takes a second: at least one window is kept" test "$kept" -ge 1
assert_ok "a look that takes a second: over in three seconds (it took $ms ms)" test "$ms" -lt 3500

# A look that fails for every window means that nothing is closed (above).
# Once a window was closed the run may not say so any more.
rm -f "$T/stand-in/looked"
take acme-once
LOOK=once PATH="$T/stand-in:$PATH" close "${tuples[@]}"
assert_eq "$(said)" "0 [closed 1, kept 4] [] free ${ids[0]} ${ids[2]} ${ids[3]} ${ids[4]}" "every look but the first fails: the rest is kept"

take acme-late
hooked late looked "${tuples[@]}"
assert_eq "$(said)" "0 [closed 1, kept 4] [] free ${ids[0]} ${ids[2]} ${ids[3]} ${ids[4]}" "no kill is sent in the last half second"

# Two sessions without a client on two windows of the list: the one on the
# first is moved to the second, which is then no longer quiet.
take acme-sessions
press_from acme-sessions_2
assert_eq "$(on acme-sessions)|$(on acme-sessions_1)" "0  ${ids[0]}|0  ${ids[1]}" "precondition: two sessions without a client are on two windows of the list"
close --key "${tuples[@]}"
assert_eq "$(said) $told" "0 [] [] free ${ids[1]} closed 4, kept 1" "close --key: two sessions on two of the windows, and the report on the client"
assert_eq "$(tmux list-clients -t =acme-sessions_2 -F '#{window_id}')" "${SHOWN[acme-sessions]}" "the window the client shows is still the one it showed"
assert_nofile "$T/inherited" "descriptor 9: neither tmux nor the look nor a hook inherits it"

# --- the closing form's limits, directly
granted() ( # hundredths of a second that are left, seconds asked for: the status and the limit
    now=${ tidy_uptime; }
    TIDY_DEADLINE=$((now + $1))
    limit=${ tidy_limit "$2"; }
    echo "$? $limit"
)
assert_eq "$(tidy_limit 2)" "2.00" "limits: outside the closing form a command has its own"
assert_eq "$(granted 500 2)" "0 2.00" "limits: more is left than the command may take"
assert_ok "limits: less is left than the command may take ($(granted 30 2))" grep -q -x '0 0\.[23][0-9]' <<< "$(granted 30 2)"
assert_eq "$(granted 0 2)" "124 " "limits: nothing is left"
nothing_left_for() ( # what the commands say when they may not even start
    # shellcheck disable=SC2034  # read by the functions of the script
    TIDY_DEADLINE=1
    tidy_tmux list-sessions; echo "$?"
    tidy_look '@1 1 /dev/pts/0'; echo "$?"
    tidy_same_process $$ - -
)
assert_eq "$(nothing_left_for)" $'124\n124\n5.unread' "limits: with nothing left no command is started"

teardown
run "$TIDY" acme
assert_eq "$(outcome)" "4 [] 1" "the server is gone"
close "${tuples[@]}"
assert_eq "$(outcome) $lock" "4 [] 1 free" "the server is gone: the closing form"

# --- the key, on a server of its own. A run from a key has the server's
# environment and not the test's, so what a case needs is set there, and HOME
# is one whose bin leads to the script under test.
teardown
mkdir -p "$T/key_home/bin"
ln -s "$(realpath "$TIDY")" "$T/key_home/bin/tmux-tidy"
ln -s "$(realpath "$HERE/../tmux-tidy-look")" "$T/key_home/bin/tmux-tidy-look"
printf '%s\n' "${BINDING[0]}" > "$T/binding.conf"
given() { # name [value]: from now on in the server's environment, or no more
    if [ $# -eq 2 ]; then tmux set-environment -g "$1" "$2"; else tmux set-environment -gu "$1"; fi
}
# A project with an idle window at each number, and one that the client on its
# view shows. A window is as high as the client leaves room for, so attaching
# does not make the shells draw their prompt again.
lay_out() { # key columns shown-number number...
    local number
    tmux set-option -g base-index "$3"
    tmux new-session -d -s "$1" -x "$2" -y 23 "${IDLE[@]}"
    tmux new-session -d -t "=$1" -s "${1}_1"
    for number in "${@:4}"; do tmux new-window -d -t "=$1:$number" "${IDLE[@]}"; done
    SHOWN[$1]=$(tmux display-message -p -t "=$1:" '#{window_id}')
    note_panes "$1"
    open_client "${1}_1" "$T/$1.drawn" "$2"
}
KEYED=(acme acme-two acme-runs acme-one acme-late acme-moved acme-twice)
tmux new-session -d -s bravo -x 80 -y 23 "${IDLE[@]}"
note_panes bravo
given HOME "$T/key_home"
given SHIM_LOG 1
tmux source-file "$T/binding.conf"
tmux set-option -g renumber-windows on
# shellcheck disable=SC2046  # one word per number
lay_out acme 62 80 $(seq 1 2 79)
lay_out acme-two 80 3 1 5 8
lay_out acme-runs 80 12 1 2 3 8 10 11
lay_out acme-one 80 1 8
lay_out acme-late 80 1 2
lay_out acme-moved 80 4 1 2 3
lay_out acme-twice 80 4 1 2 3
tmux set-option -g base-index 1
tmux rename-window -t =acme-two:5 logs
tmux link-window -d -s =acme-twice:1 -t =acme-twice:20
key_clients() { [ "$(tmux list-clients | wc -l)" = "${#KEYED[@]}" ]; }
assert_ok "precondition: a client on each project of the key" within key_clients
assert_ok "precondition: every window of the key's projects shows a prompt" within settled
assert_ok "precondition: every window of the key's projects has been quiet for two seconds" within quiet
gen=$(tmux display-message -p '#{start_time}-#{pid}')

at() { # key: the project whose client the keys that follow are pressed on
    key=$1 drawn=$T/$1.drawn sid=$(tmux display-message -p -t "=$1_1:" '#{session_id}')
    IFS=' ' read -r -a client < <(tmux list-clients -t "=$1_1" -F '#{client_name} #{client_pid} #{client_created}')
}
strike() { # key...: pressed on the client, and what it draws is read from here on
    SEEN=$(stat -c %s "$drawn")
    tmux send-keys -K -c "${client[0]}" "$@"
}
drew() { tail -c "+$((SEEN + 1))" "$drawn" | grep -a -q -F -e "$1"; } # text
columns() { tmux list-clients -f "#{==:#{client_name},${client[0]}}" -F '#{client_width}'; }
# The last row of the client's terminal, once the text was drawn there since the
# last key, or after eight seconds without it: what the client drew so far is
# played to a pane of the same size. Then whether the pane the key was pressed
# in is in a mode.
bottom() { # text
    local i
    for ((i = 0; i < 80; i++)); do ! drew "$1" || break; sleep 0.1; done
    cp "$drawn" "$T/replayed"
    tmux new-session -d -s replay -x "$(columns)" -y 24 "stty -echo; cat '$T/replayed'; tmux wait-for -S replayed; exec sleep 60"
    tmux wait-for replayed
    sleep 0.2
    printf '%s [%s]' "$(tmux capture-pane -p -t =replay: -S 23 -E 23)" "$(tmux display-message -p -t "${SHOWN[$key]}" '#{pane_in_mode}')"
    tmux kill-session -t =replay
}
# What a case expects: that text on the last row, and the pane in no mode.
shows() { assert_eq "$(bottom "$1")" "$1 [0]" "$2"; } # text message
window_at() { tmux list-windows -t "=$key" -F '#{window_index} #{window_id}' | sed -n "s/^$1 //p"; } # number
numbered() { tmux list-windows -t "=${1:-$key}" -F '#{window_index}:#{window_id}' | paste -sd' '; }
typed_in() { [ "$(tmux capture-pane -p -t "${SHOWN[$key]}" | sed '/^$/d' | tail -n 1)" = "$1" ]; } # line

# The worked example, and before the answer that closes everything that does
# not: the windows have to be the same after each of them.
at acme-two
two_windows=$(numbered)
two='close 2 idle shells of acme-two (1 8)? (y/n)'
given TMUX_TIDY_TEST_HOOK "$T/note"
: > "$T/points"
strike C-b T
shows "$two" "the key: the question names the count and the numbers"
given TMUX_TIDY_TEST_HOOK
assert_eq "$(grep -v '^scan ' "$T/points")" "asked ${SHOWN[acme-two]}" "the key: the named point before the question, with the window the key was pressed in"
assert_eq "$(grep -c ' confirm-before ' "$T/calls")" "1" "the key: the script it ran used the shim"
strike n
assert_ok "the key, n: the question goes" within drew acme-two
strike C-b T
shows "$two" "the key, after an n: it asks again"
# A second press does not ask again: tmux takes the prefix for an answer.
strike C-b T
assert_ok "a second press: the T is typed into the pane" within typed_in '❯ T'
assert_eq "$(bottom acme-two | grep -c -F close)" "0" "a second press: the question is gone"
strike y
assert_ok "a second press: a y after it is typed into the pane" within typed_in '❯ Ty'
strike C-u
# The lock is taken once the question stands, so the answer's run waits for it.
busy='tmux-tidy: the project is busy, nothing closed'
lock_file=$T/tmux-attach-acme-two.lock
lock_waited_for() { grep -q -e "-> FLOCK .*:$(stat -c %i "$lock_file") " /proc/locks; }
strike C-b T
shows "$two" "the key: it asks, and the lock is free"
assert_ok "the key: while the question stands nothing holds the lock" flock -n "$lock_file" true
exec 8>"$lock_file"
flock -n 8
strike y
shows "$busy" "the key, y with the lock held"
exec 8>&-
# Another asking run holds the lock for a moment, and shared: that is neither
# a closing run nor a terminal that opens, and it does not keep a question
# back. Two presses at once would otherwise put "busy" over a question.
exec 8>"$lock_file"
flock -s -n 8
strike C-b T
shows "$two" "the key: a shared hold of the lock keeps no question back"
exec 8>&-
strike n
assert_ok "the key, n after a shared hold: the question goes" within drew acme-two
# A press while the answer's run is at work: that run's message would hide a
# second question, and a key would still answer it. So there is none.
strike C-b T
shows "$two" "a press during a closing run: the question of the first"
exec 8>"$lock_file"
flock -n 8
asked=$(grep -c ' confirm-before ' "$T/calls") said_before=$(messages | wc -l)
strike y
assert_ok "precondition: the closing run waits for the lock" within lock_waited_for
strike C-b T
both_said() { [ "$(messages | wc -l)" = $((said_before + 2)) ]; }
assert_ok "a press during a closing run: each of the two runs says something" within both_said
shows "$busy" "a press during a closing run: the client is told"
assert_eq "$(messages | head -n 2 | sort -u)" "$busy" "a press during a closing run: both say that the project is busy"
assert_eq "$(grep -c ' confirm-before ' "$T/calls")" "$asked" "a press during a closing run: no second question"
exec 8>&-
strike y
assert_ok "a press during a closing run: a y after it is typed into the pane" within typed_in '❯ y'
strike C-u
given SHIM_FAIL list-windows
strike C-b T
unread='tmux-tidy: tmux or the processes could not be read, nothing closed'
shows "$unread" "the key: tmux fails at list-windows"
given SHIM_FAIL
# The look at the processes, through the stand-in of the dry run's cases: it
# fails, and then it ends well and names no window. Neither is a tidy project.
given PATH "$T/stand-in:$PATH"
given LOOK fails
strike C-b T
shows "$unread" "the key: the look at the processes fails"
given LOOK silent
strike C-b T
shows 'tmux-tidy: 2 windows of acme-two could not be read, nothing closed' "the key: the look names no window, and that is not called nothing to close"
given LOOK
given PATH "$PATH"
given SHIM_REFUSE confirm-before
strike C-b T
shows 'tmux-tidy: tmux did not take the question, nothing closed' "the key: tmux refuses the question"
given SHIM_REFUSE
assert_eq "$(numbered)" "$two_windows" "the key: an n, a second press, a busy lock and a failure close nothing"
strike C-b T
shows "$two" "the key: it asks once more"
strike y
shows 'closed 2, kept 0' "the key, y: both are closed, and the client is told"
assert_eq "$(numbered)" "1:${SHOWN[acme-two]} 2:$(tmux list-windows -t =acme-two -f '#{==:#{window_name},logs}' -F '#{window_id}')" "the key, y: the window the client shows and the one with a name are left"

# Runs of numbers, more windows than one run takes, and two presses before
# the first question is there.
at acme-runs
given TMUX_TIDY_MAX 3
strike C-b T
shows 'close 6 idle shells of acme-runs (1-3 8 10-11)? (y/n)' "the key: runs of numbers are ranges"
strike y
shows 'closed 3, kept 3 (3 of 6)' "the key: more windows than one run takes"
given TMUX_TIDY_MAX
cat > "$T/gate" <<'EOF'
#!/bin/sh
[ "$1" = asked ] || exit 0
echo "$2" >> "${0%/*}/gates"
gate=${0%/*}/gate-$(wc -l < "${0%/*}/gates")
while [ ! -e "$gate" ]; do sleep 0.05; done
EOF
chmod +x "$T/gate"
at_gate() { [ -e "$T/gates" ] && [ "$(wc -l < "$T/gates")" = "$1" ]; }
given TMUX_TIDY_TEST_HOOK "$T/gate"
strike C-b T
assert_ok "two presses: the first question is ready" within at_gate 1
last=$(window_at 3)
tmux rename-window -t "$last" logs
strike C-b T
assert_ok "two presses: the second question is ready" within at_gate 2
: > "$T/gate-1"
shows 'close 3 idle shells of acme-runs (1-3)? (y/n)' "two presses: the first question"
: > "$T/gate-2"
shows 'close 2 idle shells of acme-runs (1-2)? (y/n)' "two presses: the second question takes its place"
given TMUX_TIDY_TEST_HOOK
strike y
shows 'closed 2, kept 0' "two presses: y answers the second question"
strike y
assert_ok "two presses: another y is typed into the pane" within typed_in '❯ y'
assert_eq "$(numbered)" "1:$last 2:${SHOWN[acme-runs]}" "two presses: what the second question did not name is left"

# One window, and then nothing to close. The message stands for some seconds,
# and the pane under it is drawn meanwhile: an agent may be at work in it.
at acme-one
strike C-b T
shows 'close 1 idle shell of acme-one (8)? (y/n)' "the key: a single window"
strike y
shows 'closed 1, kept 0' "the key: a single window is closed"
strike C-b T
nothing='tmux-tidy: no idle shells to close in acme-one'
shows "$nothing" "the key: nothing to close, and nothing is asked"
printf 'under the message\r\n' > "$(tmux display-message -p -t "${SHOWN[acme-one]}" '#{pane_tty}')"
sleep 2
assert_ok "a message: what the pane writes is drawn while it stands" drew 'under the message'
shows "$nothing" "a message: it still stands after two seconds"

# tmux takes the question and does not say so in time. That is no refusal: a
# message would hide the question, and a key would still answer it.
at acme-late
late='close 1 idle shell of acme-late (2)? (y/n)'
given SHIM_LATE confirm-before
strike C-b T
shows "$late" "tmux takes the question and does not answer in time: it stands"
sleep 2
shows "$late" "tmux takes the question and does not answer in time: nothing is put over it"
assert_eq "$(messages)" "" "tmux takes the question and does not answer in time: nothing is said"
given SHIM_LATE
strike y
shows 'closed 1, kept 0' "tmux takes the question and does not answer in time: a y answers it"
assert_eq "$(numbered)" "1:${SHOWN[acme-late]}" "tmux takes the question and does not answer in time: the window is closed"

# Between the question and the answer: a window goes, so that the others have
# other numbers. Then one gets another shell, just as idle and quiet.
at acme-moved
moved=("$(window_at 2)" "$(window_at 3)")
strike C-b T
shows 'close 3 idle shells of acme-moved (1-3)? (y/n)' "the windows change: the question"
tmux kill-window -t "=acme-moved:1"
strike y
shows 'tmux-tidy: the windows changed, press the key again' "the windows change: the answer closes nothing"
assert_eq "$(numbered)" "1:${moved[0]} 2:${moved[1]} 3:${SHOWN[acme-moved]}" "the windows change: they are all still there"
strike C-b T
shows 'close 2 idle shells of acme-moved (1-2)? (y/n)' "another shell in a window: the question"
tmux respawn-pane -k -t "${moved[1]}" "${IDLE[@]}"
known respawned "${moved[1]}"
assert_ok "precondition: the new shell is idle" within idle respawned
assert_ok "precondition: the new shell has been quiet for two seconds" within quiet
run "$TIDY" acme-moved
assert_contains "$out" "2  ${moved[1]}  close" "precondition: a look alone would let the window with the new shell go"
strike y
shows 'closed 1, kept 1' "another shell in a window: it is kept"
assert_eq "$(numbered)" "1:${moved[1]} 2:${SHOWN[acme-moved]}" "another shell in a window: it is still there"

# A window that is linked twice into its holder has two numbers and two lines
# in the listing. It is left out, and the others are closed all the same.
at acme-twice
twice=$(window_at 1)
assert_eq "$(window_at 20) $(tmux display-message -p -t "$twice" '#{window_linked_sessions}')" "$twice 1" "precondition: a window is linked twice into its project"
# The dry run is what the owner reads to know what the key will do, so it
# keeps the window on both of its lines and says why.
run "$TIDY" acme-twice
assert_eq "$(grep -F " $twice " <<< "$out" | sed -E 's/^[0-9]+  //' | sort | uniq -c | sed -E 's/^ +//')" "2 $twice  keep  1.twice" "a window linked twice: the dry run keeps it on both of its lines"
assert_eq "$(grep -c '  close$' <<< "$out")" "2" "a window linked twice: the dry run still lets the other two go"
strike C-b T
shows 'close 2 idle shells of acme-twice (2-3)? (y/n)' "a window linked twice: the question leaves it out"
strike y
shows 'closed 2, kept 0' "a window linked twice: the others are closed"
assert_eq "$(windows acme-twice | sort -u | grep -c -x -e "$twice" -e "${SHOWN[acme-twice]}")" "2" "a window linked twice: it is still there"
tmux kill-session -t =acme-twice
strike C-b T
shows 'tmux-tidy: no idle shells to close in acme-twice (1.holder)' "the key: the holder was killed"

# The numbers do not fit: the count alone, and where that does not fit either
# no question at all.
at acme
cells() { [ "$(columns)" = "$1" ]; }
resize() { # columns; tmux gives them to the window the client shows and to no other yet
    stty -F "${client[0]}" cols "$1"
    assert_ok "precondition: the client is $1 cells wide" within cells "$1"
}
strike C-b T
shows 'close 40 idle shells of acme? run tmux-tidy to list them (y/n)' "62 cells: the count and the hint, whose last cell is the client's"
strike n
resize 61
strike C-b T
shows 'tmux-tidy: this terminal is too narrow to ask' "61 cells: no question"
resize 12
asked=$(grep -c ' confirm-before ' "$T/calls")
strike C-b T
shows 'tmux-tidy: t' "12 cells: no question, and what fits of the message"
assert_eq "$(messages | head -n 1) $(grep -c ' confirm-before ' "$T/calls")" "tmux-tidy: this terminal is too narrow to ask $asked" "12 cells: the message, and tmux was not asked"

# The asking form by hand, for what the key cannot hand over. It says nothing
# and ends with 0, and none of these runs asks.
at acme-one
: > "$T/calls"
ask() { # argument...: a run, and what the client was told meanwhile
    local before
    before=$(messages | wc -l)
    SHIM_LOG=1 run "$TIDY" --ask "$@"
    told=$(messages | head -n "-$before")
}
# acme-moved still has a window to close: a run that wrongly went on would ask.
shown=${SHOWN[acme-one]}
moved_sid=$(tmux display-message -p -t =acme-moved: '#{session_id}')
ask 1-1 "${client[@]}" "$moved_sid" "$shown"
assert_eq "$(outcome) $told" "0 [] 0 tmux-tidy: this is another tmux server, nothing closed" "ask: another server than the one the key was pressed on"
ask "$gen" "${client[@]}" "\$99999" "$shown"
assert_eq "$(outcome) $told" "0 [] 0 tmux-tidy: there is no session \$99999, nothing closed" "ask: no such session"
ask "$gen" "${client[@]}" "$(tmux display-message -p -t =bravo: '#{session_id}')" "$shown"
assert_eq "$(outcome) $told" "0 [] 0 tmux-tidy: no idle shells to close in bravo (1.group)" "ask: a project without a group"
SHIM_FAIL=display-message ask "$gen" "${client[@]}" "$sid" "$shown"
assert_eq "$(outcome) $told" "0 [] 0 tmux-tidy: no idle shells to close in acme-one (1.unread)" "ask: the members of the group cannot be read"
XDG_RUNTIME_DIR="$T/nosuch" ask "$gen" "${client[@]}" "$moved_sid" "$shown"
assert_eq "$(outcome) $told" "0 [] 0 tmux-tidy: the lock cannot be opened, nothing closed" "ask: the lock cannot be opened"
ask "$gen" "${client[@]}" acme-one "$shown"
assert_eq "$(outcome) $told" "0 [] 0 tmux-tidy: bad arguments for --ask, nothing closed" "ask: a bad argument"
wrong_ask() { # prints what did not end in silence; each argument in turn is a bad one
    local good=("$gen" "${client[@]}" "$moved_sid" "$shown") i bad args
    while IFS='|' read -r i bad; do
        args=("${good[@]}")
        args[i]=$bad
        ask "${args[@]}"
        [ "$(outcome)" = "0 [] 0" ] || printf '%s|%s: %s ' "$i" "$bad" "$(outcome)"
    done <<EOF
0|
0|1
0|$gen'
1|
1|-
1|-x
1|two words
1|${client[0]}'
1|${client[0]}"
1|${client[0]};
1|\$HOME
1|/dev/pts/nosuch
2|
2|x
2|1
3|
3|1
4|
4|=acme-moved
4|$moved_sid'
5|
5|1
5|$shown'
EOF
    ask "${good[@]:0:5}"
    [ "$(outcome)" = "0 [] 0" ] || printf 'no window: %s ' "$(outcome)"
    ask "${good[@]}" "$shown"
    [ "$(outcome)" = "0 [] 0" ] || printf 'one too many: %s ' "$(outcome)"
    ask
    [ "$(outcome)" = "0 [] 0" ] || printf 'nothing at all: %s ' "$(outcome)"
}
assert_eq "$(wrong_ask)" "" "ask: a bad argument, a client that is not there, one argument too few or too many: silence and status 0"
assert_eq "$(grep -c ' confirm-before ' "$T/calls")" "0" "ask: none of these runs asked"
assert_eq "$(tidy_ranges 1 2 3 8 10 11)|$(tidy_ranges 5)|$(tidy_ranges 1 3 4 6)" "1-3 8 10-11|5|1 3-4 6" "ranges"

# tmux expands % in a question as a time. A look keeps every window of a
# project with such a name (1.unread), so the asking form is given a reading
# of its own here. The question is just as wide as the client: a % that is
# written twice counts once.
percent='close 1 idle shell of acme%H (1)? (y/n)'
printf -v pad '%*s' $((80 - ${#percent})) ''
percent=${percent/acme/acme${pad// /x}}
asks_about_percent() (
    # shellcheck disable=SC2034,SC2329  # what the asking form reads and calls
    tidy_candidates() { TIDY_GEN=$gen TIDY_KEY=${percent#* of }; TIDY_KEY=${TIDY_KEY% (1)*}; echo '1 @1 %1 1 1 -'; }
    tidy_question "$gen" "${client[@]}" "$sid" "$shown"
)
strike C-u
assert_eq "$(asks_about_percent)" "" "a % in the name: the question is asked"
shows "$percent" "a % in the name: it is shown as it is, and counted once"
strike n

# The client goes away after the question was built.
at acme-moved
HOOK_DO=leave HOOK_AT="asked ${SHOWN[acme-moved]}" KEY=$key CLIENT=${client[0]} TMUX_TIDY_TEST_HOOK="$T/hook" ask "$gen" "${client[@]}" "$sid" "${SHOWN[acme-moved]}"
assert_eq "$(outcome) $(grep -c ' confirm-before ' "$T/calls")" "0 [] 0 1" "ask: the client goes away before it is asked"
assert_eq "$(numbered)" "1:${moved[1]} 2:${SHOWN[acme-moved]}" "ask: the client goes away, and nothing is closed"
assert_nofile "$T/inherited" "descriptor 9: nothing on the key's path inherits it"

teardown
run "$TIDY" --ask "$gen" "${client[@]}" "$sid" "${SHOWN[acme-moved]}"
assert_eq "$(outcome)" "0 [] 0" "the server is gone: the asking form"
left() { # the processes of the test that are still there
    local one
    for one in "${STARTED[@]}"; do ended "$one" || printf '%s ' "$one"; done
}
nothing_left() { [ -z "$(left)" ]; }
within nothing_left
assert_eq "$(left)" "" "every process the test started is gone"
finish
