#!/usr/bin/env bash
# Rule 10 of tmux-tidy, the bare prompt: one window per state of a screen,
# and what tidy_screen says about it.
# TMUX_TIDY_UNDER_TEST names another copy of the script (a mutated one).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$HOME/.claude/scripts/tests/assert.sh"
TIDY="${TMUX_TIDY_UNDER_TEST:-$HERE/../tmux-tidy}"

# Every tmux call, the script's own included, goes to a private server: a
# shim first on PATH pins the socket and skips ~/.tmux.conf. It also notes
# each call.
# Guard mktemp: with an empty $T the shim never exists, PATH gains /bin and
# every tmux call (the kill-server included) would reach the live server.
if ! T="$(mktemp -d)" || [ -z "$T" ] || [ ! -d "$T" ]; then
    echo "tmux-tidy-screen.test.sh: mktemp -d failed; refusing to run against the live tmux server" >&2
    exit 1
fi
TMPDIRS+=("$T")
mkdir "$T/bin"
cat > "$T/bin/tmux" <<EOF
#!/bin/sh
echo "\$*" >> "$T/calls"
exec /usr/bin/tmux -f /dev/null -S "$T/sock" "\$@"
EOF
chmod +x "$T/bin/tmux"
# A second barrier beside the shim: a tmux that was started without it would
# look for its default socket under $T, not for the live server's. It holds
# only while $T is there: tmux falls back to /tmp for a missing directory.
export PATH="$T/bin:$PATH" SHELL=/bin/sh XDG_RUNTIME_DIR="$T" LC_ALL=C.UTF-8 TMUX_TMPDIR="$T"
unset TMUX TMUX_PANE TMUX_TIDY_MARK
if [ ! -x "$T/bin/tmux" ] || [ "$(command -v tmux)" != "$T/bin/tmux" ]; then
    echo "tmux-tidy-screen.test.sh: the tmux shim is not in place; refusing to run against the live tmux server" >&2
    exit 1
fi
# The shim by path: once finish has removed $T, the trap's call fails
# instead of reaching the real tmux.
teardown() { [ -z "$T" ] || "$T/bin/tmux" kill-server 2>/dev/null; }
trap teardown EXIT

# shellcheck source=/dev/null
source "$TIDY"

# A shell with a startup of its own: no prompt program, no history, and no
# key bindings of whoever runs this. Its prompt has two lines above the mark,
# so the cursor's line is never the first one of the screen.
rc() {
    cat <<EOF
PS1='\nacme\n$1'
PS2='∙ '
PROMPT_COMMAND=
HISTFILE=/dev/null
EOF
}
rc '❯ ' > "$T/rc"
rc '$ ' > "$T/rc.other_mark"
rc '>>> ' > "$T/rc.long_mark"
new_shell() { # case: a window for it, its id printed
    local file="$T/rc"
    [ ! -e "$file.$1" ] || file="$file.$1"
    tmux new-window -d -t '=acme:' -P -F '#{window_id}' -e INPUTRC=/dev/null bash --rcfile "$file" -i
}

CASES=(idle bottom typed continued two_lines wrapped read_e other_mark spaces long_mark all_three)
tmux new-session -d -s acme -x 80 -y 24 bash --rcfile "$T/rc" -i
declare -A W
for c in "${CASES[@]}"; do W[$c]=$(new_shell "$c"); done

# The screen of w, read without the script: the cursor's column, the number
# of lines under the cursor's, the cursor's line with the spaces typed at
# its end (-T and -N together), and the last line that holds text.
seen() {
    local x y height
    read -r x y height < <(tmux display -p -t "$w" '#{cursor_x} #{cursor_y} #{pane_height}')
    printf '%s %s|%s|%s' "$x" "$((height - 1 - y))" "$(tmux capture-pane -p -TN -t "$w" -S "$y" -E "$y")" \
        "$(tmux capture-pane -p -t "$w" | grep -v '^$' | tail -n 1)"
}
within() { # command: true once it is, or false after five seconds
    local i
    for ((i = 0; i < 50; i++)); do "$@" && return 0; sleep 0.1; done
    return 1
}
at_prompt() { [[ $(seen) == [24]' '*'|'*' |'* ]]; }
second_prompt() { [ "$(seen)" = '2 18|❯ |❯' ]; }

# continued and read_e start with an Enter, so that a bare mark stands further
# up, where a reading of another line than the cursor's would find it. What is
# typed before the second prompt stands there is echoed twice.
keys() { # case: what is typed into its window
    case "$1" in
        bottom) tmux send-keys -t "$w" -N 40 Enter ;;
        typed) tmux send-keys -t "$w" -l 'git sta' ;;
        continued) tmux send-keys -t "$w" Enter; within second_prompt; tmux send-keys -t "$w" -l 'echo "abc'; tmux send-keys -t "$w" Enter ;;
        two_lines) tmux send-keys -t "$w" C-v C-j; tmux send-keys -t "$w" -l 'echo hidden'; tmux send-keys -t "$w" C-a ;;
        wrapped) tmux send-keys -t "$w" -l "$(printf '%110s' '')echo wrapped"; tmux send-keys -t "$w" C-a ;;
        read_e) tmux send-keys -t "$w" Enter; within second_prompt; tmux send-keys -t "$w" -l "ask() { read -e -p 'name: ' name; }; ask"; tmux send-keys -t "$w" Enter ;;
        spaces) tmux send-keys -t "$w" -l '   '; tmux send-keys -t "$w" C-a ;;
        all_three) tmux send-keys -t "$w" -l 'echo one'; tmux send-keys -t "$w" C-v C-j C-v C-j
            tmux send-keys -t "$w" -l 'echo two'; tmux send-keys -t "$w" C-a C-f C-f ;;
    esac
}

shows() { # case: the state is there
    local s
    s=$(seen)
    case "$1" in
        idle) [ "$s" = '2 21|❯ |❯' ] ;;
        # 41 prompts of three lines on 24: with 99 scrolled off no key is on
        # its way
        bottom) [ "$s $(tmux display -p -t "$w" '#{history_size}')" = '2 0|❯ |❯ 99' ] ;;
        typed) [[ $s == '9 '*'|❯ git sta|❯ git sta' ]] ;;
        continued) [ "$s" = '2 17|∙ |∙' ] ;;
        two_lines) [[ $s == '2 '*'|❯ |echo hidden' ]] ;;
        wrapped) [[ $s == '2 '*"|❯$(printf '%79s' '')|$(printf '%32s' '')echo wrapped" ]] ;;
        read_e) [ "$s" = '6 17|name: |name:' ] ;;
        other_mark) [[ $s == '2 '*'|$ |$' ]] ;;
        spaces) [[ $s == '2 '*'|❯    |❯' ]] ;;
        long_mark) [[ $s == '4 '*'|>>> |>>>' ]] ;;
        # an empty line between the two, so the text is not right below
        all_three) [[ $s == '4 '*'|❯ echo one|echo two' && $(tmux capture-pane -p -t "$w") == $'\nacme\n❯ echo one\n\necho two' ]] ;;
    esac
}

# built case: the window's id, once its screen shows the state. A state that
# was not built gives no id, and that reads as 10.unread, which no row about
# a state expects.
built() {
    local w=${W[$1]}
    if within shows "$1"; then printf '%s' "$w"
    else echo "the state $1 was not built: [$(seen)]" >&2
    fi
}

for c in "${CASES[@]}"; do w=${W[$c]}; within at_prompt; keys "$c"; done
idle=$(built idle) bottom=$(built bottom) typed=$(built typed) continued=$(built continued)
two_lines=$(built two_lines) wrapped=$(built wrapped) read_e=$(built read_e)
other_mark=$(built other_mark) spaces=$(built spaces) long_mark=$(built long_mark)
all_three=$(built all_three)

assert_eq "$(tidy_screen "$idle")"        ""                     "an idle prompt"
assert_eq "$(tidy_screen "$bottom")"      ""                     "an idle prompt on the bottom line of the screen"
assert_eq "$(tidy_screen "$typed")"       "10.line 10.col"       "git sta typed and not entered"
assert_eq "$(tidy_screen "$continued")"   "10.line"              "a continuation line"
assert_eq "$(tidy_screen "$two_lines")"   "10.below"             "an empty first line, text on the second, cursor at the start"
assert_eq "$(tidy_screen "$wrapped")"     "10.below"             "110 spaces and text, cursor at the start"
assert_eq "$(tidy_screen "$read_e")"      "10.line 10.col"       "a function at read -e"
assert_eq "$(tidy_screen "$other_mark")"  "10.line"              "a prompt with another mark"
assert_eq "$(tidy_screen "$spaces")"      ""                     "three spaces, cursor at the start: the accepted leftover"
# shellcheck disable=SC2016  # expanded by the bash that is started
assert_eq "$(LC_ALL=C bash -c '. "$0"; tidy_screen "$1"' "$TIDY" "$idle")" "" "an idle prompt, read from a locale without UTF-8"

# --- what the states above do not reach
assert_eq "$(tidy_screen "$all_three")" "10.line 10.col 10.below" "all three reasons, in their order"
# shellcheck disable=SC2016  # expanded by the bash that is started
assert_eq "$(TMUX_TIDY_MARK='>>>' bash -c 'source "$1"; tidy_screen "$2"' - "$TIDY" "$long_mark")" "" \
    "a longer mark named by TMUX_TIDY_MARK: the line and the column follow it"

: > "$T/calls"
tidy_screen "$idle" >/dev/null
assert_eq "$(wc -l < "$T/calls")" "1" "cursor and screen come from one tmux call"

# The blank lines at the bottom are what a cut answer loses first, and
# nothing else about it looks wrong.
cut_answer() (
    # shellcheck disable=SC2329  # called by tidy_screen
    tidy_tmux() { tmux -u "$@" | head -n -1; }
    tidy_screen "$1"
)
assert_eq "$(cut_answer "$idle")" "10.unread" "an answer that lost its last line"
# A call that failed or ran out of time can have printed all it had, or a
# part that happens to look whole. Neither is a screen that was read.
failed_answer() (
    status=$2
    # shellcheck disable=SC2329  # called by tidy_screen
    tidy_tmux() { tmux -u "$@"; return "$status"; }
    tidy_screen "$1"
)
assert_eq "$(failed_answer "$idle" 1)|$(failed_answer "$idle" 124)" "10.unread|10.unread" "a whole answer of a call that failed, or that was given up"

assert_eq "$(tidy_screen @999999)" "10.unread" "a window that does not exist"
# For an empty target tmux takes a window of its own choice, and a name can
# move to another window: only ids are sent.
wrong_targets() {
    local target
    for target in '' acme '=acme:' "$idle;" "${idle#@}"; do
        printf '[%s: %s] ' "$target" "$(tidy_screen "$target")"
    done
}
assert_eq "$(wrong_targets)" "[: 10.unread] [acme: 10.unread] [=acme:: 10.unread] [$idle;: 10.unread] [${idle#@}: 10.unread] " \
    "a target that is not an id"
SID=$(tmux display -p -t '=acme:' '#{session_id}')
PANE=$(tmux display -p -t "$typed" '#{pane_id}')
assert_eq "$(tidy_screen "$SID:$typed")|$(tidy_screen "$PANE")" "10.line 10.col|10.line 10.col" "a window inside its session, and a pane"

# shellcheck disable=SC2016  # expanded by the bash that is started
assert_eq "$(bash -c '. "$0"' "$TIDY" 2>&1)" "" "sourced by a shell that carries its name, the script runs nothing"

teardown
assert_eq "$(tidy_screen "$idle")" "10.unread" "the server is gone"
finish
