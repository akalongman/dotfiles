#!/usr/bin/env bash
# The dry run of tmux-tidy: a project with one window per state, each state
# checked by a reading of its own, and what the dry run says about each. Then
# a small project of idle windows for what concerns a project as a whole.
# TMUX_TIDY_UNDER_TEST names another copy of the script (a mutated one).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$HOME/.claude/scripts/tests/assert.sh"
TIDY="${TMUX_TIDY_UNDER_TEST:-$HERE/../tmux-tidy}"

# Every tmux call, the script's own included, goes to a private server: a
# shim first on PATH pins the socket and skips ~/.tmux.conf. For the cases
# about a tmux that fails it can also answer and then fail (SHIM_FAIL names
# the command), never answer (SHIM_HANG), or let a session join the group
# right after a listing of the sessions (SHIM_JOIN, and SHIM_NAME for its
# name). It notes a call that was handed descriptor 9, the one the key's lock
# is held on.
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
case " \$* " in
    *" \${SHIM_FAIL:-no command} "*) real "\$@"; exit 1 ;;
    *" \${SHIM_HANG:-no command} "*) exec sleep 30 ;;
    *" \${SHIM_JOIN:-no command} "*) real "\$@" && real new-session -d -t =acme -s "\${SHIM_NAME:-other}"; exit ;;
esac
exec /usr/bin/tmux -f /dev/null -S "$T/sock" "\$@"
EOF
chmod +x "$T/bin/tmux"
export PATH="$T/bin:$PATH" SHELL=/bin/sh XDG_RUNTIME_DIR="$T" LC_ALL=C.UTF-8 TMUX_TIDY_QUIET=2
unset TMUX TMUX_PANE TMUX_TIDY_MARK TMUX_TIDY_TEST_HOOK SHIM_FAIL SHIM_HANG SHIM_JOIN SHIM_NAME
if [ ! -x "$T/bin/tmux" ] || [ "$(command -v tmux)" != "$T/bin/tmux" ]; then
    echo "tmux-tidy.test.sh: the tmux shim is not in place; refusing to run against the live tmux server" >&2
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
# with the same id is not taken for it.
identity() { echo "$1:$(stat_field "$1" 22)"; }
ended() { [ "$(stat_field "${1%:*}" 22)" != "${1#*:}" ]; }

# The server's end ends its panes and its clients. A client that outlives it
# is stopped by the id noted when it was started; nothing else is stopped.
# The shim by path: once finish has removed $T, the trap's call fails
# instead of reaching the real tmux.
CLIENTS=()
teardown() {
    local client
    [ -n "$T" ] || return 0
    "$T/bin/tmux" kill-server 2>/dev/null
    for client in "${CLIENTS[@]}"; do within ended "$client" || kill "${client%:*}"; done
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
open_client() { # session
    TERM=xterm-256color script -q -f -c "tmux attach-session -t '=$1'" /dev/null <> "$T/keep" >/dev/null 2>&1 &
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
# One after the other: when both reach the shell at once its line editor
# takes the space back before it has drawn it, and nothing moves the stamp.
tmux send-keys -t "${W[fresh]}" Space
echoed() { [ "$(fact fresh '#{cursor_x}')" = 3 ]; }
within echoed
tmux send-keys -t "${W[fresh]}" C-u
within built fresh && BUILT[fresh]=1
assert_eq "$(young)" "${W[fresh]}" "precondition: every window but one has been quiet for two seconds"

# --- one dry run for all of them
run() { out=$("$@" 2>"$T/err"); status=$?; } # command: leaves out, status and $T/err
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
began=$EPOCHREALTIME
run "$TIDY" acme
now=$EPOCHREALTIME
ms=$(( (${now/[.,]/} - ${began/[.,]/}) / 1000 ))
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
SHIM_FAIL=display-message run "$TIDY" acme
assert_eq "$(outcome)" "0 [$(both 'keep  1.unread')] 0" "tmux fails when it is asked for the members of the group"
SHIM_HANG=list-windows run timeout 10 "$TIDY" acme
assert_eq "$(outcome)" "4 [] 1" "tmux does not answer"
cat > "$T/stand-in/tmux-tidy-look" <<EOF
#!/usr/bin/env bash
echo \$\$ > "$T/stand-in/pid"
[ ! -e /proc/\$\$/fd/9 ] || echo look >> "$T/inherited"
[ "\$LOOK" != hangs ] || exec sleep 30
"$HERE/../tmux-tidy-look" | case "\$LOOK" in
    passes_on|fails) cat ;;
    skips) tail -n +2 ;;
    other_start) awk '{ \$2 = 1; print }' ;;
    not_known) awk '{ \$2 = \$3 = "-"; print }' ;;
    new_word) sed 's/\$/ 9.new 5.unread/' ;;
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
look_that not_known
assert_eq "$(outcome)" "0 [$(both close)] 0" "what the look does not know is not compared"
look_that new_word
assert_eq "$(outcome)" "0 [$(both 'keep  5.unread 9.new')] 0" "a word the script does not know keeps the window"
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

teardown
run "$TIDY" acme
assert_eq "$(outcome)" "4 [] 1" "the server is gone"
left() { # the processes of the test that are still there
    local one
    for one in "${STARTED[@]}"; do ended "$one" || printf '%s ' "$one"; done
}
nothing_left() { [ -z "$(left)" ]; }
within nothing_left
assert_eq "$(left)" "" "every process the test started is gone"
finish
