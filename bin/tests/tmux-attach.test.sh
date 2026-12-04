#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$HOME/.claude/scripts/tests/assert.sh"
ATTACH="$HERE/../tmux-attach"

# Every tmux call, the script's own included, goes to a private server: a
# shim first on PATH pins the socket and replaces ~/.tmux.conf with a file
# the tests own (empty unless a case needs an option). TMUX_TMPDIR is not
# enough: tmux 3.4 falls back to /tmp when that directory is missing.
# The shim is also the interleaving control: when the file named by
# TMUX_ATTACH_TEST_DELAY exists it sleeps before every list command, and
# when the file named by TMUX_ATTACH_TEST_PAUSE exists it sleeps before an
# attach, so a test can force two terminals to read the same state or hold
# one between its claim and its attach.
# Guard mktemp: with an empty $T the shim never exists, PATH gains /bin and
# every tmux call (the kill-server included) would reach the live server.
if ! T="$(mktemp -d)" || [ -z "$T" ] || [ ! -d "$T" ]; then
    echo "tmux-attach.test.sh: mktemp -d failed; refusing to run against the live tmux server" >&2
    exit 1
fi
TMPDIRS+=("$T")
mkdir "$T/bin"
: > "$T/tmux.conf"
cat > "$T/bin/tmux" <<EOF
#!/bin/sh
case "\$1" in
    list-sessions|list-windows) [ -e "\${TMUX_ATTACH_TEST_DELAY:-/nonexistent}" ] && sleep 0.5 ;;
    attach-session) [ -e "\${TMUX_ATTACH_TEST_PAUSE:-/nonexistent}" ] && sleep 3 ;;
esac
exec /usr/bin/tmux -f "$T/tmux.conf" -S "$T/sock" "\$@"
EOF
chmod +x "$T/bin/tmux"
export PATH="$T/bin:$PATH" SHELL=/bin/sh XDG_RUNTIME_DIR="$T" XDG_STATE_HOME="$T/state"
unset TMUX TMUX_PANE TMUX_ATTACH_TEST_DELAY TMUX_ATTACH_TEST_PAUSE ZED_TERM
if [ ! -x "$T/bin/tmux" ] || [ "$(command -v tmux)" != "$T/bin/tmux" ]; then
    echo "tmux-attach.test.sh: the tmux shim is not in place; refusing to run against the live tmux server" >&2
    exit 1
fi
# A stand-in for the user's shell in the fallback cases: it records its
# environment and exits, so a fallback never leaves a shell waiting.
printf '#!/bin/sh\nenv > "%s/shell.env"\n' "$T" > "$T/fakeshell"; chmod +x "$T/fakeshell"
# script(1) copies its stdin into the pty and types the EOF character
# when stdin ends, which would close the shell a terminal lands on; a FIFO
# opened read-write never ends. Killing the server does not end a fake
# client whose command fell back to a shell, so teardown kills the clients
# by pid (fake_client records them) before it waits.
mkfifo "$T/keep"
TABS=()
# The shim by path: once finish has removed $T, the trap's call fails instead of reaching the real tmux.
teardown() { [ -n "$T" ] || return 0; "$T/bin/tmux" kill-server 2>/dev/null; [ "${#TABS[@]}" -eq 0 ] || kill "${TABS[@]}" 2>/dev/null; wait; TABS=(); }
trap teardown EXIT

# A home tree: a repository at its root (the yadm gitlink makes every
# unmanaged directory under ~ look like part of one repository), a private
# dotfiles repository, and the project directories of the spec's key table.
H="$T/home"
mkdir -p "$H/projects/acme/iac/ansible" "$H/projects/personal/iac" \
    "$H/projects/acme/widgets/.worktrees/feature-x" "$H/projects/acme/widgets/src" \
    "$H/projects/oss/laravel/framework/src" "$H/projects/acme/acme-api" \
    "$H/projects/globex" "$H/projects/globex/company" "$H/.dotfiles-private/machine" \
    "$H/Downloads" "$H/.claude" "$H/projects/personal/my_tool" \
    "$H/projects/personal/My Project" "$H/___"
git -C "$H" init -q
git -C "$H/.dotfiles-private" init -q
export HOME="$H"

# A fake client: a command on its own pty in a directory, its pid recorded
# for teardown. A terminal is tmux-attach started that way, one second
# apart, as a person opens tabs; tab_now starts one without the pause.
fake_client() { ( cd "$1" && exec script -q -f -c "$2" /dev/null <> "$T/keep" >/dev/null 2>&1 ) & TABS+=("$!"); }
tab_now() { fake_client "$1" "$ATTACH"; }
tab() { tab_now "$1"; sleep 1; }
attached() { tmux list-sessions -F '#{session_name} #{session_attached}' 2>/dev/null | awk -v n="$1" '$1 == n { print $2 }'; }
group_of() { tmux list-sessions -F '#{session_name} #{session_group}' 2>/dev/null | awk -v n="$1" '$1 == n { print $2 }'; }
views_of() { # holder -> names of the other members of its group, sorted
    tmux list-sessions -F '#{session_name} #{session_group}' 2>/dev/null \
        | awk -v g="$(group_of "$1")" -v h="$1" 'g != "" && $2 == g && $1 != h { print $1 }' | sort
}
shown() { # holder -> current window of every attached member of its group, sorted
    tmux list-sessions -F '#{session_group} #{session_attached} #{window_id}' 2>/dev/null \
        | awk -v g="$(group_of "$1")" 'g != "" && $1 == g && $2 > 0 { print $3 }' | sort | tr '\n' ' '
}
windows_of() { tmux list-windows -t "=$1" -F '#{window_id}' 2>/dev/null | wc -l; }
window_of() { tmux display -p -t "=$1:" '#{window_id}' 2>/dev/null; }
path_of() { tmux display -p -t "=$1:" '#{pane_current_path}' 2>/dev/null; }
n_tabs_n_windows() { # holder n
    local s; s="$(shown "$1")"
    assert_eq "$(printf '%s' "$s" | wc -w)" "$2" "$1: $2 terminals attached"
    # shellcheck disable=SC2086
    assert_eq "$(printf '%s\n' $s | sort -u | wc -l)" "$2" "$1: the terminals show different windows"
}

# --- Task 1: the key
key() { "$ATTACH" --key "$1"; }
assert_eq "$(key "$H")" "main" "key: home is main"
assert_eq "$(key "$H/projects/acme/iac/ansible")" "acme-iac" "key: org and project, subdirectory ignored"
assert_eq "$(key "$H/projects/personal/iac")" "personal-iac" "key: same project name under another org"
assert_eq "$(key "$H/projects/acme/widgets/.worktrees/feature-x")" "acme-widgets" "key: a worktree shares the project key"
assert_eq "$(key "$H/projects/oss/laravel/framework/src")" "oss-laravel-framework" "key: three components under oss"
assert_eq "$(key "$H/projects/acme/acme-api")" "acme-acme-api" "key: a repeated org name is kept"
assert_eq "$(key "$H/projects/globex")" "globex" "key: an org directory falls through to its basename"
assert_eq "$(key "$H/.dotfiles-private/machine")" "dotfiles-private" "key: git top level outside ~, leading dot dropped"
assert_eq "$(key "$H/Downloads")" "Downloads" "key: the yadm gitlink does not make ~ the top level"
assert_eq "$(key "$H/.claude")" "claude" "key: dotted directory under ~"
assert_eq "$(key "$H/projects/personal/my_tool")" "personal-my-tool" "key: underscore becomes a dash"
assert_eq "$(key "$H/projects/personal/My Project")" "personal-My-Project" "key: space becomes a dash, case kept"
assert_eq "$(cd "$H/projects/acme/iac/ansible" && "$ATTACH" --key)" "acme-iac" "key: --key without a directory reads the current one"
"$ATTACH" --key "$H/___" >/dev/null 2>&1; assert_eq "$?" "1" "key: a name of excluded characters only exits 1"
assert_eq "$(key "$H/___" 2>/dev/null)" "" "key: the error prints nothing on stdout"
"$ATTACH" --key "$H/gone" >/dev/null 2>&1; assert_eq "$?" "1" "key: a missing directory exits 1"

# --- Task 2: first, second and third terminal
P="$H/projects/acme/widgets"
tab "$P"
assert_eq "$(attached acme-widgets)" "0" "first terminal: the holder stays unattached"
v1=$(views_of acme-widgets)
assert_eq "$(printf '%s\n' "$v1" | grep -c .)" "1" "first terminal: one view"
assert_eq "${v1%_*}" "acme-widgets" "first terminal: the view is named after the key"
case "${v1##*_}" in ''|*[!0-9]*) assert_eq "${v1##*_}" "digits" "first terminal: the view suffix is a pid" ;; *) assert_eq 1 1 "first terminal: the view suffix is a pid" ;; esac
assert_eq "$(attached "$v1")" "1" "first terminal: the view is attached"
assert_eq "$(tmux show-option -t "=$v1:" -v destroy-unattached)" "on" "first terminal: the view destroys itself on detach"
assert_eq "$(tmux show-option -t "=$v1:" -qv @view)" "1" "first terminal: the view carries the claim marker"
assert_eq "$(window_of "$v1")" "$(tmux list-windows -t =acme-widgets -F '#{window_id}' | head -1)" "first terminal: the view shows the holder's first window"
assert_eq "$(path_of "$v1")" "$P" "first terminal: the holder's window is in the project directory"
tmux new-window -d -t =acme-widgets: -c "$P"
tab "$P"
n_tabs_n_windows acme-widgets 2
assert_eq "$(windows_of acme-widgets)" "2" "second terminal: the free window is reused, none added"
tab "$P/src"
n_tabs_n_windows acme-widgets 3
assert_eq "$(windows_of acme-widgets)" "3" "third terminal: no window was free, one was added"
v3=$(views_of acme-widgets | tail -1)
assert_eq "$(path_of "$v3")" "$P/src" "third terminal: the new window opens in the terminal's directory"

# A legacy direct client on the holder (tmux attach by hand) takes its
# window, even before any view has made the holder a group.
tmux new-session -d -s personal-iac -c "$H/projects/personal/iac"
tmux new-window -d -t =personal-iac: -c "$H/projects/personal/iac"
fake_client "$H" "tmux attach-session -t =personal-iac"
sleep 1
tab "$H/projects/personal/iac"
assert_eq "$(attached personal-iac)" "1" "direct client: the holder stays attached by hand"
v=$(views_of personal-iac)
assert_eq "$(tmux list-sessions -F '#{session_name} #{window_id}' | awk -v a=personal-iac -v b="$v" '$1 == a || $1 == b { print $2 }' | sort -u | wc -l)" "2" "direct client: the terminal does not share its window"
assert_eq "$(windows_of personal-iac)" "2" "direct client: the second window was free"

# No tmux: the terminal gets a plain shell with NO_TMUX=1, not a dead tab.
mkdir "$T/broken"
printf '#!/bin/sh\nexit 1\n' > "$T/broken/tmux"; chmod +x "$T/broken/tmux"
( cd "$P" && PATH="$T/broken:$PATH" SHELL="$T/fakeshell" "$ATTACH" 2>"$T/fallback.err" )
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env")" "1" "no server: the plain shell runs with NO_TMUX=1"
assert_eq "$(grep -c 'tmux-attach:' "$T/fallback.err")" "1" "no server: one line explains the fallback"
rm -f "$T/shell.env"
( cd "$P" && TMUX=fake SHELL="$T/fakeshell" "$ATTACH" 2>"$T/fallback.err" )
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env")" "1" "inside tmux: the plain shell runs with NO_TMUX=1"
assert_eq "$(wc -c < "$T/fallback.err")" "0" "inside tmux: no message"
rm -f "$T/shell.env"
( cd "$H/___" && SHELL="$T/fakeshell" "$ATTACH" 2>"$T/fallback.err" )
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env")" "1" "empty key: the plain shell runs with NO_TMUX=1"
rm -f "$T/shell.env"

# --- Task 3: a claimed window is taken before its client attaches
C="$H/projects/globex/company"
tmux new-session -d -s globex-company -c "$C"
tmux new-window -d -t =globex-company: -c "$C"
touch "$T/pause"
TMUX_ATTACH_TEST_PAUSE="$T/pause" fake_client "$C" "$ATTACH"
sleep 1
assert_eq "$(views_of globex-company | grep -c .)" "1" "paused claim: the first view exists before it attaches"
assert_eq "$(tmux list-sessions -F '#{session_name} #{session_attached}' | awk -v g="$(group_of globex-company)" -v h=globex-company '$1 != h && $1 ~ "^globex-company_" { print $2 }')" "0" "paused claim: the first view is not attached yet"
tab "$C"
sleep 3
n_tabs_n_windows globex-company 2
assert_eq "$(windows_of globex-company)" "2" "paused claim: the second terminal took the other free window"
rm -f "$T/pause"

# A stale view with this terminal's pid (pids repeat after a reboot): an
# unattached one in the holder's group gives way, and the window it marked
# as claimed is free again; anything else falls back.
I="$H/projects/acme/acme-api"
tmux new-session -d -s acme-acme-api -c "$I"
fake_client "$I" "sh -c 'tmux new-session -d -t =acme-acme-api -s acme-acme-api_\$\$ \\; set-option -t =acme-acme-api_\$\$: @view 1; exec $ATTACH'"
sleep 2
assert_eq "$(views_of acme-acme-api | grep -c .)" "1" "stale view: one view of that pid remains"
assert_eq "$(attached "$(views_of acme-acme-api)")" "1" "stale view: the remaining view is the live one"
assert_eq "$(windows_of acme-acme-api)" "1" "stale view: its claimed window was free again, none added"
( cd "$H/projects/personal/iac" && SHELL="$T/fakeshell" sh -c 'tmux new-session -d -s personal-iac_$$; exec "$0"' "$ATTACH" 2>"$T/fallback.err" )
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env")" "1" "stale view outside the group: the plain shell runs"
assert_eq "$(grep -c 'exists' "$T/fallback.err")" "1" "stale view outside the group: the message names the cause"
rm -f "$T/shell.env"

# --- Task 4: terminals that open together never share a window
A="$H/projects/acme/iac"
tmux new-session -d -s acme-iac -c "$A"
touch "$T/delay"
export TMUX_ATTACH_TEST_DELAY="$T/delay"
tab_now "$A"; tab_now "$A"; tab_now "$A"
sleep 10
unset TMUX_ATTACH_TEST_DELAY; rm -f "$T/delay"
n_tabs_n_windows acme-iac 3
assert_eq "$(windows_of acme-iac)" "3" "race: the holder has exactly three windows"

# The lock stays busy: a plain shell, never an unlocked pick.
flock -o "$T/tmux-attach-acme-iac.lock" sleep 20 &
holder_pid=$!
sleep 0.5
( cd "$A" && SHELL="$T/fakeshell" "$ATTACH" 2>"$T/fallback.err" )
kill "$holder_pid" 2>/dev/null; wait "$holder_pid" 2>/dev/null
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env")" "1" "busy lock: the plain shell runs with NO_TMUX=1"
assert_eq "$(grep -c 'lock' "$T/fallback.err")" "1" "busy lock: the message names the lock"
assert_eq "$(views_of acme-iac | grep -c .)" "3" "busy lock: no view was created"
rm -f "$T/shell.env"

# A server started under the lock must not keep it. A second shim on its
# own socket answers the bare server check while no server runs there, so
# the holder's new-session starts the server inside the locked region.
mkdir "$T/bin2"
cat > "$T/bin2/tmux" <<SHIM
#!/bin/sh
[ "\$*" = list-sessions ] && exit 0
exec /usr/bin/tmux -f "$T/tmux.conf" -S "$T/sock2" "\$@"
SHIM
chmod +x "$T/bin2/tmux"
O="$H/projects/oss/laravel/framework"
PATH="$T/bin2:$PATH" fake_client "$O" "$ATTACH"
sleep 1
assert_eq "$("$T/bin2/tmux" list-sessions -F '#{session_name} #{session_attached}' 2>/dev/null | awk '$1 ~ /^oss-laravel-framework_/ { print $2 }')" "1" "server under the lock: the terminal is attached to its view"
flock -n "$T/tmux-attach-oss-laravel-framework.lock" true
assert_eq "$?" "0" "server under the lock: the lock is free once the view exists"
"$T/bin2/tmux" kill-server 2>/dev/null

# --- Task 5: a drifted group and a missing holder (carried over from zed-term)
# tmux-resurrect restores a view first, so the group carries the view's
# name and the holder is a mere member.
L="$H/projects/personal/longmanme"; mkdir -p "$L"
tmux new-session -d -s personal-longmanme_555 -c "$L"
tmux new-window -d -t =personal-longmanme_555: -c "$L"
tmux new-session -d -t =personal-longmanme_555 -s personal-longmanme
assert_eq "$(group_of personal-longmanme)" "personal-longmanme_555" "precondition: the group carries a view's name"
tab "$L"; tab "$L"
n_tabs_n_windows personal-longmanme 2
assert_eq "$(windows_of personal-longmanme)" "2" "drifted group: free windows reused, none added"

# The holder is gone, two views survive under a group named after one of them.
O="$H/projects/oss/laravel/framework"
tmux new-session -d -s oss-laravel-framework_1 -c "$O"
tmux new-window -d -t =oss-laravel-framework_1: -c "$O"
tmux new-session -d -t =oss-laravel-framework_1 -s oss-laravel-framework_2
tab "$O"
assert_eq "$(group_of oss-laravel-framework)" "$(group_of oss-laravel-framework_1)" "missing holder: the recreated holder joins the surviving views"
assert_eq "$(windows_of oss-laravel-framework)" "2" "missing holder: the holder shares the surviving windows"
assert_eq "$(attached oss-laravel-framework)" "0" "missing holder: the recreated holder is not attached"

# A lone surviving view with no group at all: tmux-resurrect recreates a
# session whose group members are all gone as an ordinary session.
G="$H/projects/xyz/xyz"; mkdir -p "$G"
tmux new-session -d -s xyz-xyz_9 -c "$G"
tmux new-window -d -t =xyz-xyz_9: -c "$G"
tab "$G"
assert_eq "$(views_of xyz-xyz | grep -c .)" "2" "lone view: the ungrouped survivor and the terminal are the holder's members"
assert_eq "$(windows_of xyz-xyz)" "2" "lone view: the holder shares the survivor's windows"

# --- Task 6: the .bashrc sequence of finding 4, and a dotted directory
# Terminal 1 and 2 at ~, terminal 1 exits its shell and closes, terminal 3
# opens: it must not mirror terminal 2 and main must stay unattached.
tab "$H"; tab "$H"
m1=$(views_of main | head -1); m2=$(views_of main | tail -1)
w2=$(window_of "$m2")
tmux send-keys -t "=$m1:" 'exit' Enter
sleep 1
tmux kill-session -t "=$m1"
sleep 1
assert_eq "$(windows_of main)" "1" "precondition: terminal 1's window is gone"
tab "$H"
m3=$(views_of main | grep -v "^$m2$")
assert_eq "$(printf '%s\n' "$m3" | grep -c .)" "1" "bashrc sequence: terminal 3 is one view"
assert_eq "$(window_of "$m2")" "$w2" "bashrc sequence: terminal 2 kept its window"
case "$(window_of "$m3")" in "$w2") assert_eq "$(window_of "$m3")" "another window" "bashrc sequence: terminal 3 does not mirror terminal 2" ;; *) assert_eq 1 1 "bashrc sequence: terminal 3 does not mirror terminal 2" ;; esac
assert_eq "$(attached main)" "0" "bashrc sequence: main is never attached directly"

# A dotted directory gets a view, not a direct attach.
tab "$H/.dotfiles-private/machine"
d=$(views_of dotfiles-private)
assert_eq "${d%_*}" "dotfiles-private" "dotted directory: the view is named after the key"
assert_eq "$(attached "$d")" "1" "dotted directory: the view is attached"
assert_eq "$(attached dotfiles-private)" "0" "dotted directory: the holder is not"

# --- Task 7: the first terminals after a boot wait for the continuum restore
# The fake restore scripts outlast the 3-second age guard, so a wait that
# looked at the server's age alone would create the holder too early.
mkdir -p "$T/tmux-resurrect/scripts" "$T/tmux-continuum/scripts"
printf '#!/bin/sh\nsleep 6\n' > "$T/tmux-resurrect/scripts/restore.sh"
printf '#!/bin/sh\nsleep 6\n' > "$T/tmux-continuum/scripts/continuum_restore.sh"
chmod +x "$T/tmux-resurrect/scripts/restore.sh" "$T/tmux-continuum/scripts/continuum_restore.sh"
R="$H/projects/akalongman/nbg-rates-mcp"; mkdir -p "$R"
# Server running (a seed session), restore on, the resurrect script running.
teardown
tmux new-session -d -s seed
tmux set-option -g @continuum-restore on
bash "$T/tmux-resurrect/scripts/restore.sh" &
restore_pid=$!
tab_now "$R"
sleep 4.5
assert_fail "startup wait: no holder while the restore runs past the age guard" tmux has-session -t =akalongman-nbg-rates-mcp
wait "$restore_pid"
sleep 2
assert_ok "startup wait: the holder exists once the restore ended" tmux has-session -t =akalongman-nbg-rates-mcp
assert_eq "$(views_of akalongman-nbg-rates-mcp | grep -c .)" "1" "startup wait: the terminal attached afterwards"
# No server at all: the terminal starts it with a throwaway session, the
# option comes from the configuration file, the continuum wrapper (which
# sleeps before it starts the resurrect script) counts as a running
# restore, and the throwaway is gone after.
teardown
printf 'set -g @continuum-restore on\n' > "$T/tmux.conf"
bash "$T/tmux-continuum/scripts/continuum_restore.sh" &
restore_pid=$!
tab_now "$R"
sleep 4.5
assert_eq "$(tmux list-sessions -F '#{session_name}' | tr '\n' ' ')" "tmux-attach_boot " "boot: only the throwaway session exists while the restore runs"
wait "$restore_pid"
sleep 2
assert_ok "boot: the holder exists once the restore ended" tmux has-session -t =akalongman-nbg-rates-mcp
assert_fail "boot: the throwaway session is gone" tmux has-session -t =tmux-attach_boot
assert_eq "$(views_of akalongman-nbg-rates-mcp | grep -c .)" "1" "boot: the terminal attached afterwards"
: > "$T/tmux.conf"

# --- The windows terminals showed come back after a restore
# Five windows A to E, terminals on B, D and E. The terminals close; the
# plugin writes a layout (the state notes A0 B1 C2 D3 E4 for it); then A is
# killed and the rest renumber. The restore is played by hand: a new server,
# its window ids shifted by an unrelated session, whose only session of the
# key is a leftover view with the saved layout A B C D E. The restore hook
# takes the lines through the noted indices to the new ids of B, D and E,
# and three terminals opened together land on them.
teardown
rm -rf "$T/state" "$T/res"
mkdir -p "$T/res"
STATE="$T/state/tmux-attach/state"
SLOTS="$T/state/tmux-attach/slots"
W="$H/projects/acme/widgets"
names_shown() { tmux list-sessions -F '#{session_attached} #{window_name}' 2>/dev/null | awk '$1 > 0 { print $2 }' | sort | tr '\n' ' '; }
close_tabs() { [ "${#TABS[@]}" -eq 0 ] || kill "${TABS[@]}" 2>/dev/null; wait; TABS=(); sleep 1; }
# recorded: "<window name>=<owner>" for every w line of the state, sorted; the
# owner is a slot, v for an attached view without one, - for a waiting window
recorded() {
    awk -F'\t' 'FILENAME == "-" { name[$1] = $2; next } $1 == "w" { o = $5; sub(/^v[0-9]+$/, "v", o); print (($3 in name) ? name[$3] : $3) "=" o }' \
        - "$STATE" < <(tmux list-windows -a -F "#{window_id}$(printf '\t')#{window_name}") | sort | tr '\n' ' '
}
expect() { printf '%s\n' "$@" | sort | tr '\n' ' '; }
server_name() { tmux display -p '#{start_time}-#{pid}'; }
index_of() { tmux list-windows -t "=$1" -F '#{window_index} #{window_name}' | awk -v n="$2" '$2 == n { print $1 }'; }
layout() { # session window-name...: a detached session in the project with those windows
    local s=$1 n i=0
    shift
    tmux new-session -d -s "$s" -c "$W"
    tmux set-option -g renumber-windows on
    for n in "$@"; do
        [ "$i" -eq 0 ] || tmux new-window -d -t "=$s:" -c "$W"
        tmux rename-window -t "=$s:$i" "$n"
        i=$((i + 1))
    done
}
pad() { tmux new-session -d -s pad -c /; local i; for i in $(seq 1 "${1:-2}"); do tmux new-window -d -t =pad:; done; } # shifts the ids of what follows
# plugin_save: what the plugin does around its hook: write a layout, run the
# hook with it, point "last" at it
plugin_save() {
    local f
    f="$T/res/layout.$(date +%s%N)"
    tmux list-windows -a -F '#{session_name} #{window_index} #{window_name}' > "$f"
    "$ATTACH" --snapshot "$f" || return 1
    ln -sfn "${f##*/}" "$T/res/last"
}
layout acme-widgets A B C D E
tab "$W"; tab "$W"; tab "$W"
sleep 1
i=0
for v in $(views_of acme-widgets); do
    i=$((i + 1))
    case "$i" in 1) tmux select-window -t "=$v:1" ;; 2) tmux select-window -t "=$v:3" ;; 3) tmux select-window -t "=$v:4" ;; esac
done
assert_eq "$(names_shown)" "B D E " "shown: the terminals show B, D and E"
assert_ok "shown: a save succeeds" "$ATTACH" --saved
assert_eq "$(recorded)" "B=v D=v E=v " "shown: the save records the three windows, each for its view"
close_tabs
assert_eq "$(views_of acme-widgets | grep -c .)" "0" "shown: the views are gone with their terminals"
assert_ok "shown: the plugin's save succeeds" plugin_save
assert_eq "$(recorded)" "B=- D=- E=- " "shown: the windows of closed terminals wait"
assert_eq "$(awk -F'\t' '$1 == "i" { print $2, $4 }' "$STATE" | sort | tr '\n' ',')" "acme-widgets 0,acme-widgets 1,acme-widgets 2,acme-widgets 3,acme-widgets 4," "shown: the state notes the five indices of the saved layout"
assert_eq "$(awk -F'\t' '$1 == "l" { print $2 }' "$STATE")" "$(sha256sum < "$T/res/last" | cut -d' ' -f1)" "shown: and the layout's checksum"
# A snapshot without its layout writes nothing.
cp "$STATE" "$T/state.snap"
assert_fail "shown: a snapshot without a layout fails" "$ATTACH" --snapshot
assert_fail "shown: a snapshot with a layout that is not there fails" "$ATTACH" --snapshot "$T/res/none"
assert_eq "$(cat "$STATE")" "$(cat "$T/state.snap")" "shown: and both leave the state as it was"
tmux kill-window -t "=acme-widgets:0"
assert_eq "$(tmux list-windows -t =acme-widgets -F '#{window_index}#{window_name}' | tr '\n' ' ')" "0B 1C 2D 3E " "shown: the windows renumbered after A closed"
assert_ok "shown: a save after the renumbering succeeds" "$ATTACH" --saved
assert_eq "$(recorded)" "B=- D=- E=- " "shown: the lines follow their windows through a renumbering"
assert_eq "$(awk -F'\t' '$1 == "i" { print $2, $4 }' "$STATE" | sort | tr '\n' ',')" "acme-widgets 0,acme-widgets 1,acme-widgets 2,acme-widgets 3,acme-widgets 4," "shown: a save leaves the noted indices alone"
teardown
pad
layout acme-widgets_999 A B C D E
# tmux fires its hooks while the plugin is still restoring: a save that runs
# before the restore hook must leave the old server's lines as they are.
cp "$STATE" "$T/state.old"
assert_ok "shown: a save before the restore hook succeeds" "$ATTACH" --saved
assert_eq "$(sort "$STATE")" "$(sort "$T/state.old")" "shown: a save before the restore keeps the old server's lines untouched"
tmux set-option -w -t "=acme-widgets_999:1" @shown 1
assert_eq "$(tmux list-windows -a -F '#{@shown}' | grep -c .)" "1" "shown: a mark of the first version is there"
assert_ok "shown: the restore hook succeeds" "$ATTACH" --restored
assert_eq "$(tmux list-windows -a -F '#{@shown}' | grep -c .)" "0" "shown: the mark of the first version is cleared"
assert_eq "$(recorded)" "B=- D=- E=- " "shown: the lines name B, D and E in the new server, by the indices of the saved layout"
assert_eq "$(cut -f1,4,5 "$STATE" | awk -F'\t' '$1 == "w" { print $2 } $1 == "i" { print $3 } $1 == "l" { print $2 }' | sort -u)" "$(server_name)" "shown: every line is of the new server"
assert_eq "$(awk -F'\t' '$1 == "i" && $2 == "acme-widgets" { print $4 }' "$STATE" | sort | tr '\n' ' ')" "0 1 2 3 4 " "shown: the indices are noted anew for the new server"
cp "$STATE" "$T/state.before"
tmux kill-window -t "=acme-widgets_999:2"
assert_ok "shown: the restore hook can run twice" "$ATTACH" --restored
assert_eq "$(cat "$STATE")" "$(cat "$T/state.before")" "shown: a second run in the same server changes nothing, even after a window closed"
tab_now "$W"; tab_now "$W"; tab_now "$W"
sleep 4
n_tabs_n_windows acme-widgets 3
assert_eq "$(names_shown)" "B D E " "shown: three terminals opened together show B, D and E again"
tab "$W"
assert_eq "$(names_shown)" "A B D E " "shown: a fourth terminal takes the window nothing is recorded for"
assert_eq "$(windows_of acme-widgets)" "4" "shown: no window was added"
assert_eq "$(ls "$SLOTS" 2>/dev/null | grep -c .)" "0" "shown: a terminal that Zed did not start gets no slot"
# The state still holds B, D and E as waiting; A is not in it. A lone new
# terminal takes B, which a terminal showed, not A, which is lower.
close_tabs
tab "$W"
assert_eq "$(names_shown)" "B " "shown: a window a terminal showed is preferred to a lower one nothing is recorded for"

# The same with tmux's hooks writing the state at every attach: the first
# terminal back must not make the windows that still wait look free.
teardown
rm -rf "$T/state"
layout acme-widgets A B C D
tab "$W"; tab "$W"
i=0
for v in $(views_of acme-widgets); do
    i=$((i + 1))
    case "$i" in 1) tmux select-window -t "=$v:1" ;; 2) tmux select-window -t "=$v:3" ;; esac
done
assert_ok "hooked: the plugin's save succeeds" plugin_save
close_tabs
teardown
pad 3
layout acme-widgets_999 A B C D
assert_ok "hooked: the restore hook succeeds" "$ATTACH" --restored
tmux set-hook -g 'client-attached[20]' "run-shell -b '$ATTACH --saved'"
tmux set-hook -g 'session-window-changed[20]' "run-shell -b '$ATTACH --saved'"
tab "$W"; sleep 2
assert_eq "$(recorded)" "B=v D=- " "hooked: the first terminal back takes B, and D still waits after the hook's save"
tab "$W"; sleep 2
assert_eq "$(names_shown)" "B D " "hooked: the second terminal takes D, not the lower A"
# A terminal without a slot that is switched leaves its old window.
v=$(views_of acme-widgets | head -n 1)
tmux select-window -t "=$v:$(index_of acme-widgets C)"; sleep 2
assert_eq "$(recorded | tr ' ' '\n' | grep -c -x -e 'C=v')" "1" "hooked: a switched terminal's new window is recorded"
assert_eq "$(recorded | tr ' ' '\n' | grep -c .)" "2" "hooked: and its old one is not kept beside it"

# --- One slot per Zed terminal: a tab returns to its own window
teardown
rm -rf "$T/state"
ztab_now() { fake_client "$1" "env ZED_TERM=true $ATTACH"; }
ztab() { ztab_now "$1"; sleep 1; }
slot_of() { tmux show-options -qv -t "=$1:" @attach_slot 2>/dev/null; }
client_of() { tmux list-clients -F '#{client_pid} #{session_name}' | awk -v s="$1" '$2 == s { print $1 }'; }
client_dir() { readlink "/proc/$(client_of "$1")/cwd"; }
view_of_slot() { tmux list-sessions -F '#{session_name}|#{@attach_slot}|#{session_attached}' | awk -F'|' -v s="$1" '$2 == s && $3 > 0 { print $1 }'; }
close_view() { kill "$(client_of "$1")" 2>/dev/null; sleep 1; }
slot_shows() { tmux list-sessions -F '#{session_attached}|#{@attach_slot}|#{window_name}' 2>/dev/null | awk -F'|' '$1 > 0 { print ($2 == "" ? "-" : $2) "=" $3 }' | sort | tr '\n' ' '; }
layout acme-widgets A B C D
ztab "$W"; v1=$(views_of acme-widgets)
ztab "$W"; v2=$(views_of acme-widgets | grep -vx "$v1")
ztab "$W"; v3=$(views_of acme-widgets | grep -vx -e "$v1" -e "$v2")
s1=$(slot_of "$v1"); s2=$(slot_of "$v2"); s3=$(slot_of "$v3")
assert_eq "$(printf '%s\n' "$s1" "$s2" "$s3" | grep -cE '^[0-9]+-[0-9]+$')" "3" "slot: each Zed terminal's view carries a slot"
assert_eq "$(printf '%s\n' "$s1" "$s2" "$s3" | sort -u | grep -c .)" "3" "slot: the three slots differ"
assert_eq "$(client_dir "$v1") $(client_dir "$v2") $(client_dir "$v3")" "$SLOTS/$s1/widgets $SLOTS/$s2/widgets $SLOTS/$s3/widgets" "slot: each client's directory is its slot directory, named after the project's"
assert_eq "$(cat "$SLOTS/$s1.dir" "$SLOTS/$s2.dir" "$SLOTS/$s3.dir" | sort -u)" "$W" "slot: each slot records the directory the terminal was opened in"
assert_eq "$(slot_shows)" "$(expect "$s1=A" "$s2=B" "$s3=C")" "slot: the terminals took A, B and C"
tab "$W"
assert_eq "$(slot_shows)" "$(expect "$s1=A" "$s2=B" "$s3=C" "-=D")" "slot: a terminal that Zed did not start has no slot"
assert_eq "$(ls "$SLOTS" | grep -c -v '\.dir$')" "3" "slot: and no slot directory was made for it"
close_view "$(tmux list-sessions -F '#{session_name}|#{@attach_slot}|#{session_attached}' | awk -F'|' '$2 == "" && $3 > 0 { print $1 }')"
tmux select-window -t "=$v1:$(index_of acme-widgets D)"
assert_ok "slot: a save succeeds" "$ATTACH" --saved
assert_eq "$(recorded)" "$(expect "B=$s2" "C=$s3" "D=$s1")" "slot: the state holds each slot's window"
# One tab closes while the others stay: its line must stay.
close_view "$v2"
assert_ok "slot: a save with one tab closed succeeds" "$ATTACH" --saved
assert_eq "$(recorded)" "$(expect "B=$s2" "C=$s3" "D=$s1")" "slot: a closed tab's line stays while other tabs of the key are attached"
# Zed restarts, the server stays. The tabs start one after another in the
# order that index order would get wrong.
close_tabs
ztab "$SLOTS/$s3/widgets"; ztab "$SLOTS/$s2/widgets"; ztab "$SLOTS/$s1/widgets"
assert_eq "$(slot_shows)" "$(expect "$s1=D" "$s2=B" "$s3=C")" "slot: after Zed restarts, each tab is back on its own window"
assert_eq "$(windows_of acme-widgets)" "4" "slot: no window was added"
assert_eq "$(ls "$SLOTS" | grep -c -v '\.dir$')" "3" "slot: a returning tab keeps its slot"
assert_eq "$(client_dir "$(view_of_slot "$s1")")" "$SLOTS/$s1/widgets" "slot: and is in its slot directory again"
tab "$W"
assert_eq "$(slot_shows)" "$(expect "$s1=D" "$s2=B" "$s3=C" "-=A")" "slot: a new terminal takes the window nothing is recorded for"

# The same after a restore, with tabs that arrive late. The state holds D,
# B and C for the three slots and A for a terminal without one. Only the
# second tab returns at first: it takes B. A terminal without a slot takes
# A, the next one gets a new window, because C and D wait for their tabs,
# which then arrive and take them.
assert_ok "slot: the plugin's save before the restore succeeds" plugin_save
close_tabs
teardown
pad
layout acme-widgets_999 A B C D
assert_ok "slot: the restore hook succeeds" "$ATTACH" --restored
assert_eq "$(recorded)" "$(expect "A=-" "B=$s2" "C=$s3" "D=$s1")" "slot: the restore fits every line to the new server"
ztab "$SLOTS/$s2/widgets"
assert_eq "$(slot_shows)" "$(expect "$s2=B")" "slot: after a restore the second tab takes its window"
tab "$W"
assert_eq "$(slot_shows)" "$(expect "$s2=B" "-=A")" "slot: a terminal without a slot takes the window one showed before"
tab "$W"
assert_eq "$(windows_of acme-widgets)" "5" "slot: the next one gets a new window"
assert_eq "$(names_shown | tr ' ' '\n' | grep -c -x -e C -e D)" "0" "slot: C and D are left for their tabs"
assert_ok "slot: a save while tabs are still to come succeeds" "$ATTACH" --saved
assert_eq "$(recorded | tr ' ' '\n' | grep -x -e "C=.*" -e "D=.*" | tr '\n' ' ')" "C=$s3 D=$s1 " "slot: a save keeps the lines of tabs still to come"
# A second restart before the plugin has saved again: the lines are of the
# restored server and must find their windows once more.
close_tabs
teardown
pad 4
layout acme-widgets_999 A B C D
assert_ok "slot: a save early in the second server succeeds" "$ATTACH" --saved
assert_ok "slot: the second restore hook succeeds" "$ATTACH" --restored
assert_eq "$(recorded | tr ' ' '\n' | grep -x -e "B=.*" -e "C=.*" -e "D=.*" | tr '\n' ' ')" "B=$s2 C=$s3 D=$s1 " "slot: a second restore without a plugin save in between keeps every tab's window"
assert_eq "$(awk -F'\t' '$1 == "w" { print $4 }' "$STATE" | sort -u)" "$(server_name)" "slot: and the lines are of the second server"
ztab "$SLOTS/$s2/widgets"
tab "$W"
tab "$W"
ztab_now "$SLOTS/$s1/widgets"; ztab_now "$SLOTS/$s3/widgets"
sleep 3
assert_eq "$(slot_shows | tr ' ' '\n' | grep -x -e "$s1=.*" -e "$s2=.*" -e "$s3=.*" | tr '\n' ' ')" "$(expect "$s1=D" "$s2=B" "$s3=C")" "slot: the late tabs take D and C"
assert_eq "$(windows_of acme-widgets)" "5" "slot: and add no window"
# Two terminals start in one slot directory at the same moment, the first
# held between its claim and its attach: one keeps the slot, the other gets
# a slot and a window of its own, and both attach.
close_view "$(view_of_slot "$s3")"
before=$(tmux list-sessions -F '#{session_name}' | sort)
touch "$T/pause"
TMUX_ATTACH_TEST_PAUSE="$T/pause" ztab_now "$SLOTS/$s3/widgets"
sleep 1
ztab "$SLOTS/$s3/widgets"
sleep 3
rm -f "$T/pause"
both=$(tmux list-sessions -F '#{session_name}|#{session_attached}|#{@attach_slot}|#{window_name}' | grep -vF -f <(printf '%s\n' "$before" | sed 's/$/|/') | sort -t'|' -k4)
assert_eq "$(printf '%s\n' "$both" | awk -F'|' '$2 > 0' | grep -c .)" "2" "slot: two terminals started in one slot directory both attach"
assert_eq "$(printf '%s\n' "$both" | awk -F'|' -v s="$s3" '$3 == s { print $4 }')" "C" "slot: one of them holds the slot, on the slot's window"
assert_eq "$(printf '%s\n' "$both" | awk -F'|' -v s="$s3" '$3 != s && $3 ~ /^[0-9]+-[0-9]+$/ && $4 != "C"' | grep -c .)" "1" "slot: the other has a slot of its own and another window"
# A split: Zed starts a second terminal in the directory of a live one.
before=$(views_of acme-widgets)
ztab "$SLOTS/$s2/widgets"
new=$(views_of acme-widgets | grep -vxF -e "$before")
ns=$(slot_of "$new")
assert_eq "$(printf '%s\n' "$ns" | grep -cE '^[0-9]+-[0-9]+$')" "1" "slot: a second terminal in a live tab's slot directory has a slot"
assert_fail "slot: and it is not the live tab's" test "$ns" = "$s2"
assert_eq "$(client_dir "$new")" "$SLOTS/$ns/widgets" "slot: and its client moved into its own slot directory"
# Two tabs on one window: it stays the first one's, whatever the order of
# the views' names; when the second tab closes nothing has changed.
tmux select-window -t "=$(view_of_slot "$s2"):$(index_of acme-widgets D)"
assert_ok "slot: a save with two tabs on one window succeeds" "$ATTACH" --saved
assert_eq "$(recorded | tr ' ' '\n' | grep -x "D=.*")" "D=$s1" "slot: a window two tabs show stays the tab's that had it"
tmux select-window -t "=$(view_of_slot "$s1"):$(index_of acme-widgets B)"
assert_ok "slot: a save after the first tab left succeeds" "$ATTACH" --saved
assert_eq "$(recorded | tr ' ' '\n' | grep -x -e "D=.*" -e "B=.*" | tr '\n' ' ')" "B=$s1 D=$s2 " "slot: when the first tab leaves, the window is the second's and the first has its new one"
tmux select-window -t "=$(view_of_slot "$s1"):$(index_of acme-widgets D)"
assert_ok "slot: a save with the tabs back on one window succeeds" "$ATTACH" --saved
assert_eq "$(recorded | tr ' ' '\n' | grep -x "D=.*")" "D=$s2" "slot: and it stays the second tab's now, which had it"
tmux select-window -t "=$(view_of_slot "$s2"):$(index_of acme-widgets B)"
tmux select-window -t "=$(view_of_slot "$s1"):$(index_of acme-widgets D)"
tmux select-window -t "=$(view_of_slot "$s2"):$(index_of acme-widgets B)"
assert_ok "slot: a save with the tabs apart again succeeds" "$ATTACH" --saved
assert_eq "$(recorded | tr ' ' '\n' | grep -x -e "D=.*" -e "B=.*" | tr '\n' ' ')" "B=$s2 D=$s1 " "slot: and apart again each has its own"
# The owner switches a tab to a window that waits for a closed tab: the
# window is that tab's now, and the closed tab's line goes.
close_view "$(view_of_slot "$s3")"
assert_ok "slot: a save after a tab closed succeeds" "$ATTACH" --saved
assert_eq "$(recorded | tr ' ' '\n' | grep -x "C=.*")" "C=$s3" "slot: the closed tab's window waits for it"
tmux select-window -t "=$(view_of_slot "$s1"):$(index_of acme-widgets C)"
assert_ok "slot: a save after the switch succeeds" "$ATTACH" --saved
assert_eq "$(recorded | tr ' ' '\n' | grep -x -e "C=.*" -e "D=.*" -e ".*=$s1" -e ".*=$s3" | sort -u | tr '\n' ' ')" "C=$s1 " "slot: a terminal switched to a waiting window takes it over, and leaves its old one"
# A line nobody has been seen on for longer than the keeping time goes; a
# younger one stays as it is.
close_tabs
assert_ok "slot: a save with every tab closed succeeds" "$ATTACH" --saved
lines=$(grep -c '^w' "$STATE")
assert_eq "$(recorded | tr ' ' '\n' | grep -c "=$s1$")" "1" "slot: with every terminal closed the lines stay"
now=$(date +%s)
awk -F'\t' -v OFS='\t' -v n="$now" '$1 == "w" { c++; $6 = (c == 1) ? n - 120 : n - 10 } { print }' "$STATE" > "$T/state.aged" && cp "$T/state.aged" "$STATE"
young=$(awk -F'\t' '$1 == "w"' "$STATE" | sed -n 2p)
assert_ok "slot: a save with a keeping time succeeds" env TMUX_ATTACH_KEEP=60 "$ATTACH" --saved
assert_eq "$(grep -c '^w' "$STATE")" "$((lines - 1))" "slot: the line older than the keeping time goes"
assert_eq "$(grep -cxF "$young" "$STATE")" "1" "slot: a younger line stays exactly as it was"
# What the installed version wrote (shown: key, index, window id, start
# time) is read once, when there is no state yet; a broken line and a line
# for a window that is gone are dropped.
mv "$STATE" "$T/state.moved"
printf 'acme-widgets\t0\t%s\t%s\n' "$(tmux list-windows -t =acme-widgets -F '#{window_id} #{window_name}' | awk '$2 == "A" { print $1 }')" "$(tmux display -p '#{start_time}')" > "$T/state/tmux-attach/shown"
printf 'not a line of the record\nacme-widgets\t9\t@999999\t%s\n' "$(tmux display -p '#{start_time}')" >> "$T/state/tmux-attach/shown"
assert_ok "slot: a save over the installed version's record succeeds" "$ATTACH" --saved
assert_eq "$(recorded)" "A=- " "slot: a line of the installed version is taken over"
assert_eq "$(wc -l < "$STATE" | tr -d ' ')" "1" "slot: a broken line and one for a lost window are not"
printf 'not a line of the state\nw\tacme-widgets\tnot-an-id\t%s\t-\t1\n' "$(server_name)" >> "$STATE"
assert_ok "slot: a save over a state with broken lines succeeds" "$ATTACH" --saved
assert_eq "$(wc -l < "$STATE" | tr -d ' ')" "1" "slot: broken lines of the state are dropped"
# A state that cannot be read is left as it is, the save says so, and a
# terminal takes no window on trust: it gets a new one.
cp "$STATE" "$T/state.keep"
chmod 000 "$STATE"
assert_fail "slot: a save over an unreadable state fails" "$ATTACH" --saved
count=$(windows_of acme-widgets)
tab "$W"
assert_eq "$(windows_of acme-widgets)" "$((count + 1))" "slot: with an unreadable state a terminal gets a new window"
chmod 644 "$STATE"
assert_eq "$(cat "$STATE")" "$(cat "$T/state.keep")" "slot: and the state is as it was"
# The layout that is restored is not the one the indices were noted for
# (the plugin's last points elsewhere): nothing is fitted on trust.
close_tabs
assert_ok "slot: the plugin's save succeeds" plugin_save
assert_eq "$(grep -c '^w' "$STATE")" "1" "slot: one window waits before the restore"
printf 'another layout\n' > "$T/res/layout.other"
ln -sfn layout.other "$T/res/last"
teardown
pad
layout acme-widgets_999 A B C D
assert_ok "slot: the restore hook succeeds over another layout" "$ATTACH" --restored
assert_eq "$(wc -l < "$STATE" | tr -d ' ')" "0" "slot: lines are not fitted to a layout they were not noted for"

# --- The hooks of tmux write the state without being asked
teardown
rm -rf "$T/state"
layout acme-widgets A B C
tmux set-hook -g 'client-attached[20]' "run-shell -b '$ATTACH --saved'"
tmux set-hook -g 'session-window-changed[20]' "run-shell -b '$ATTACH --saved'"
ztab "$W"; sleep 2
v1=$(views_of acme-widgets); s1=$(slot_of "$v1")
assert_eq "$(recorded)" "A=$s1 " "hook: an attach writes the state"
ztab "$W"; v2=$(views_of acme-widgets | grep -vx "$v1"); s2=$(slot_of "$v2")
ztab "$W"; v3=$(views_of acme-widgets | grep -vx -e "$v1" -e "$v2"); s3=$(slot_of "$v3")
tmux select-window -t "=$v1:2"; tmux select-window -t "=$v3:0"; sleep 3
assert_eq "$(recorded)" "$(expect "A=$s3" "B=$s2" "C=$s1")" "hook: window switches write the state"
# Zed restarts: the three tabs start at the same moment, every listing they
# make is slowed down, and the hooks save while they pick.
close_tabs
touch "$T/delay"
export TMUX_ATTACH_TEST_DELAY="$T/delay"
ztab_now "$SLOTS/$s1/widgets"; ztab_now "$SLOTS/$s2/widgets"; ztab_now "$SLOTS/$s3/widgets"
sleep 12
unset TMUX_ATTACH_TEST_DELAY; rm -f "$T/delay"
sleep 3
assert_eq "$(slot_shows)" "$(expect "$s1=C" "$s2=B" "$s3=A")" "hook: three tabs started together, with the hooks saving meanwhile, each take their own window"
assert_eq "$(recorded)" "$(expect "A=$s3" "B=$s2" "C=$s1")" "hook: and the state says so"
assert_eq "$(windows_of acme-widgets)" "3" "hook: no window was added"

# --- Directories in the slots that are not what they seem
# Without a record, with one that names no directory, with one of two lines,
# and the directories above a slot's own: a plain shell, never a key.
mkdir -p "$SLOTS/1-1/widgets" "$SLOTS/2-2/widgets" "$SLOTS/4-4/widgets"
printf 'projects/acme/widgets\n' > "$SLOTS/2-2.dir"
printf '%s\n%s\n' "$H/projects/acme" "widgets" > "$SLOTS/4-4.dir"
mkdir -p "$SLOTS/5-5/widgets"
printf '%s\n%s' "$H/projects/acme" "widgets" > "$SLOTS/5-5.dir"
for bad in "$SLOTS/1-1/widgets" "$SLOTS/2-2/widgets" "$SLOTS/4-4/widgets" "$SLOTS/5-5/widgets" "$SLOTS/1-1" "$SLOTS"; do
    rm -f "$T/shell.env"
    ( cd "$bad" && ZED_TERM=true SHELL="$T/fakeshell" "$ATTACH" 2>"$T/fallback.err" )
    assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env" 2>/dev/null)" "1" "slots: ${bad#"$SLOTS"} gives the plain shell"
    assert_eq "$(grep -c 'names no project directory' "$T/fallback.err")" "1" "slots: ${bad#"$SLOTS"} says why"
done
rm -f "$T/shell.env"
assert_eq "$(tmux list-sessions -F '#{session_name}' | grep -c -x -e widgets -e slots -e 1-1 -e acme)" "0" "slots: no session was named after a directory in the slots"
# Inside tmux already (Zed was started from a pane): the plain shell, as
# before, and in the project's directory, not in the slot's.
mkdir -p "$SLOTS/6-6/widgets"
printf '%s\n' "$W" > "$SLOTS/6-6.dir"
rm -f "$T/shell.env"
( cd "$SLOTS/6-6/widgets" && TMUX=fake ZED_TERM=true SHELL="$T/fakeshell" "$ATTACH" 2>"$T/fallback.err" )
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env" 2>/dev/null)" "1" "slots: inside tmux a tab in its slot directory gets the plain shell"
assert_eq "$(grep '^PWD=' "$T/shell.env")" "PWD=$W" "slots: and the shell is in the project's directory"
rm -f "$T/shell.env"
# A real pane: the terminal is a pane's, so the plain shell, whatever Zed's
# marker says (a server started from a Zed tab hands it to every pane).
tmux new-session -d -s paneproof -c "$SLOTS/6-6/widgets" "env ZED_TERM=true SHELL=$T/fakeshell $ATTACH 2>$T/fallback.err"
sleep 2
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env" 2>/dev/null)" "1" "slots: a tab in a real pane gets the plain shell"
assert_eq "$(tmux list-sessions -F '#{@attach_slot}' | grep -c -x '6-6')" "0" "slots: and no view was made for it"
rm -f "$T/shell.env"
tmux kill-session -t =paneproof 2>/dev/null
# Zed was started from a pane: its tabs inherit TMUX but sit on terminals of
# their own. Such a tab attaches like any other and keeps its slot.
before=$(views_of acme-widgets)
fake_client "$SLOTS/6-6/widgets" "env TMUX=$T/sock,1,0 TMUX_PANE=%0 ZED_TERM=true $ATTACH"
sleep 2
new=$(views_of acme-widgets | grep -vxF -e "$before")
assert_eq "$(slot_of "$new")" "6-6" "slots: a tab that only inherited TMUX attaches with its slot"
assert_eq "$(attached "$new")" "1" "slots: and is attached"
assert_eq "$(client_dir "$new")" "$SLOTS/6-6/widgets" "slots: and its client stays in the slot directory"
# The server TMUX names is gone (no listing, and nothing answers): there is
# no pane to be in, so the tab attaches. A server that answers but does not
# list its panes: the plain shell.
mkdir -p "$T/nopanes" "$T/noserver" "$SLOTS/7-7/widgets"
printf '%s\n' "$W" > "$SLOTS/7-7.dir"
cat > "$T/nopanes/tmux" <<NOPANES
#!/bin/sh
case "\$1" in list-panes) exit 1 ;; esac
exec "$T/bin/tmux" "\$@"
NOPANES
cat > "$T/noserver/tmux" <<NOSERVER
#!/bin/sh
case "\$*" in list-panes*|"display -p #{pid}") exit 1 ;; esac
exec "$T/bin/tmux" "\$@"
NOSERVER
chmod +x "$T/nopanes/tmux" "$T/noserver/tmux"
before=$(views_of acme-widgets)
fake_client "$SLOTS/7-7/widgets" "env PATH=$T/noserver:$PATH TMUX=$T/sock,1,0 ZED_TERM=true $ATTACH"
sleep 2
new=$(views_of acme-widgets | grep -vxF -e "$before")
assert_eq "$(slot_of "$new")" "7-7" "slots: with no server behind an inherited TMUX the tab attaches with its slot"
close_view "$new"
( cd "$SLOTS/7-7/widgets" && exec script -q -f -c "env PATH=$T/nopanes:$PATH TMUX=$T/sock,1,0 ZED_TERM=true SHELL=$T/fakeshell $ATTACH" /dev/null < /dev/null > /dev/null 2>&1 )
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env" 2>/dev/null)" "1" "slots: a server that answers but does not list its panes gives the plain shell"
rm -f "$T/shell.env"
# The same without Zed's marker: the plain shell, as before this change.
( cd "$W" && exec script -q -f -c "env TMUX=$T/sock,1,0 SHELL=$T/fakeshell $ATTACH" /dev/null < /dev/null > /dev/null 2>&1 )
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env" 2>/dev/null)" "1" "slots: a terminal Zed did not start, with TMUX set, gets the plain shell"
rm -f "$T/shell.env"
# A failed listing of this terminal's own name (a pid the kernel reused): the
# plain shell, and a session that carries the name is not touched.
mkdir -p "$T/nolist"
cat > "$T/nolist/tmux" <<NOLIST
#!/bin/sh
case "\$*" in *'#{session_name}|#{session_attached}|#{session_group}'*) exit 1 ;; esac
exec "$T/bin/tmux" "\$@"
NOLIST
chmod +x "$T/nolist/tmux"
( cd "$H/projects/personal/iac" && PATH="$T/nolist:$PATH" SHELL="$T/fakeshell" sh -c 'echo $$ > "$1"; tmux new-session -d -s personal-iac_$$; exec "$0"' "$ATTACH" "$T/reused.pid" 2>"$T/fallback.err" )
assert_eq "$(grep -c '^NO_TMUX=1$' "$T/shell.env" 2>/dev/null)" "1" "reused pid: when the name cannot be looked up, the plain shell runs"
assert_ok "reused pid: and the session that carries the name is still there" tmux has-session -t "=personal-iac_$(cat "$T/reused.pid")"
tmux kill-session -t "=personal-iac_$(cat "$T/reused.pid")" 2>/dev/null
rm -f "$T/shell.env"
# Under another state directory (the setting changed since): still a slot.
mkdir -p "$T/old/tmux-attach/slots/3-3/widgets"
printf '%s\n' "$W" > "$T/old/tmux-attach/slots/3-3.dir"
ztab "$T/old/tmux-attach/slots/3-3/widgets"
assert_eq "$(tmux list-sessions -F '#{session_group}|#{@attach_slot}|#{session_attached}' | grep -c "^$(group_of acme-widgets)|3-3|1$")" "1" "slots: a slot directory under another state directory is still that slot, in its project's group"
assert_fail "slots: and no session was named after its directory" tmux has-session -t =widgets
# A project whose directory is called dir.
mkdir -p "$H/projects/acme/dir"
ztab "$H/projects/acme/dir"
v=$(views_of acme-dir); s=$(slot_of "$v")
assert_eq "$(client_dir "$v")" "$SLOTS/$s/dir" "slots: a project directory called dir gets its slot directory"
assert_eq "$(cat "$SLOTS/$s.dir")" "$H/projects/acme/dir" "slots: and its record"
# A terminal Zed did not start, opened in a slot directory: its project's
# key, no slot, and out of the slot directory.
tab "$SLOTS/$s/dir"
new=$(views_of acme-dir | grep -vxF -e "$v")
assert_eq "$(slot_of "$new")" "" "slots: a terminal Zed did not start owns no slot"
assert_eq "$(client_dir "$new")" "$H/projects/acme/dir" "slots: and is in the project's directory"

# --- A window opened from a Zed tab starts in the project, not in the slot
# tmux starts a view's new windows in the directory of the command that
# created the view, and by then a Zed tab's terminal is in its slot
# directory. The key that opens a window is typed into the tab's client
# (prefix c: the tests' tmux has no bindings of its own), for a new tab and
# for one that returns to its slot.
teardown
rm -rf "$T/state"
start_dir() { tmux display -p -t "=$1:" '#{session_path}'; }
press_new_window() { # view: types prefix c into the view's client
    tmux send-keys -K -c "$(tmux list-clients -F '#{client_name} #{session_name}' | awk -v s="$1" '$2 == s { print $1 }')" C-b c
    sleep 1
}
layout acme-widgets A
ztab "$W"; v=$(views_of acme-widgets); s=$(slot_of "$v")
assert_eq "$(client_dir "$v")" "$SLOTS/$s/widgets" "start: a new Zed tab's client is in its slot directory"
assert_eq "$(start_dir "$v")" "$W" "start: its view starts new windows in the project's directory"
press_new_window "$v"
assert_eq "$(windows_of acme-widgets)" "2" "start: the key opened a window"
assert_eq "$(path_of "$v")" "$W" "start: and the window is in the project's directory"
close_tabs
ztab "$SLOTS/$s/widgets"; v=$(view_of_slot "$s")
assert_eq "$(client_dir "$v")" "$SLOTS/$s/widgets" "start: a returning Zed tab's client is in its slot directory"
assert_eq "$(start_dir "$v")" "$W" "start: its view starts new windows in the project's directory too"
press_new_window "$v"
assert_eq "$(windows_of acme-widgets)" "3" "start: the key opened a window for the returning tab"
assert_eq "$(path_of "$v")" "$W" "start: and that window is in the project's directory"
# A terminal Zed did not start keeps the directory it was opened in.
tab "$W/src"
new=$(views_of acme-widgets | grep -vxF -e "$v")
assert_eq "$(start_dir "$new")" "$W/src" "start: a terminal Zed did not start starts new windows where it was opened"

teardown
finish
