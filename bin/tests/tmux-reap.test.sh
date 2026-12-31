#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$HOME/.claude/scripts/tests/assert.sh"
REAPER="$HERE/../tmux-reap"

# Every tmux call, the reaper's own included, goes to a private server: a
# shim first on PATH pins the socket and skips ~/.tmux.conf (plugins, the
# continuum restore). TMUX_TMPDIR is not enough: tmux 3.4 falls back to
# /tmp when that directory is missing.
# Guard mktemp: with an empty $T the shim never exists, PATH gains /bin and
# every tmux call (the kill-server included) would reach the live server.
if ! T="$(mktemp -d)" || [ -z "$T" ] || [ ! -d "$T" ]; then
    echo "tmux-reap.test.sh: mktemp -d failed; refusing to run against the live tmux server" >&2
    exit 1
fi
TMPDIRS+=("$T")
mkdir "$T/bin"
printf '#!/bin/sh\nexec /usr/bin/tmux -f /dev/null -S "%s/sock" "$@"\n' "$T" > "$T/bin/tmux"
chmod +x "$T/bin/tmux"
# A second barrier beside the shim: a tmux that was started without it would
# look for its default socket under $T, not for the live server's. It holds
# only while $T is there: tmux falls back to /tmp for a missing directory.
export PATH="$T/bin:$PATH" SHELL=/bin/sh XDG_RUNTIME_DIR="$T" TMUX_TMPDIR="$T"
unset TMUX TMUX_PANE
# script(1) copies its stdin into the pty and types the EOF character
# when stdin ends, which would close the shell a tab lands on; a FIFO
# opened read-write never ends.
mkfifo "$T/keep"
# The shim by path: once finish has removed $T, the trap's call fails instead of reaching the real tmux.
trap '[ -n "$T" ] && "$T/bin/tmux" kill-server 2>/dev/null' EXIT

# A client that stays attached: script(1) gives tmux a pty and keeps it
# until the server goes away.
attach() { script -q -f -c "tmux $1" /dev/null <> "$T/keep" >/dev/null 2>&1 & }
names() { tmux list-sessions -F '#{session_name}' 2>/dev/null | sort | tr '\n' ' '; }
# Milliseconds since a value of EPOCHREALTIME.
ms_since() { local now=$EPOCHREALTIME; echo $(( (${now/[.,]/} - ${1/[.,]/}) / 1000 )); }
attached() { tmux list-sessions -F '#{session_name} #{session_attached}' | awk -v n="$1" '$1 == n { print $2 }'; }
would() { "$@" | awk '/would kill/ { print $3 }' | sort | tr '\n' ' '; }

# hold: a holder with two windows, two restored views (detached, without
# destroy-unattached, exactly what tmux-resurrect recreates) and one live view.
tmux new-session -d -s hold
tmux new-window -t =hold
tmux new-session -d -t =hold -s hold_40
tmux new-session -d -t =hold -s hold_41
attach 'new-session -t =hold -s hold_99 \; set-option destroy-unattached on'
# orphan: a group whose holder is gone; both members are views.
tmux new-session -d -s orphan_1
tmux new-window -t =orphan_1
tmux new-session -d -t =orphan_1 -s orphan_2
# nested: a view whose parent is itself a view (the focus script used to
# name views after whichever member tmux resolved).
tmux new-session -d -s nest
tmux new-window -t =nest
tmux new-session -d -t =nest -s nest_7
tmux new-session -d -t =nest_7 -s nest_7_8
# idle: unattached, one idle shell. busy: the same, but something is running.
tmux new-session -d -s idle
tmux new-session -d -s busy
tmux send-keys -t busy 'sleep 300' Enter
sleep 1
assert_eq "$(attached hold_99)" "1" "precondition: the live view is attached"

# Everything above is seconds old: under the default grace nothing goes.
assert_eq "$(would "$REAPER")" "" "default grace: fresh views and holders are kept"

export TMUX_REAP_GRACE=0
assert_eq "$(would "$REAPER")" "hold_40 hold_41 idle nest_7 nest_7_8 orphan_1 " "no grace: dry run names the restored views, the nested views, one orphan and the idle shell"

"$REAPER" --apply >/dev/null
assert_eq "$(names)" "busy hold hold_99 nest orphan_2 " "apply keeps the holder, the live view, the surviving orphan, nest and the busy shell"
assert_eq "$(tmux list-windows -t =hold -F '#{window_id}' | wc -l)" "2" "killing views leaves the shared windows"
assert_eq "$(tmux list-windows -t =orphan_2 -F '#{window_id}' | wc -l)" "2" "the surviving orphan keeps both windows"
assert_eq "$(tmux list-windows -t =nest -F '#{window_id}' | wc -l)" "2" "nest keeps both windows"

# A holder older than the grace and a view between its claim and its
# attach: idle, unattached, but the view is younger than the grace, which
# protects both. Grace 3 keeps the test short.
export TMUX_REAP_GRACE=3
tmux new-session -d -s fresh
sleep 4
tmux new-session -d -t =fresh -s fresh_5
assert_eq "$(would "$REAPER")" "" "grace: an old holder is kept while its view is younger than the grace"
sleep 4
assert_eq "$(would "$REAPER")" "fresh fresh_5 " "grace passed: the idle pair goes"
unset TMUX_REAP_GRACE
assert_eq "$(would "$REAPER")" "" "default grace: a pair seconds old is kept"
TMUX_REAP_GRACE=0 "$REAPER" --apply >/dev/null
assert_eq "$(names)" "busy hold hold_99 nest orphan_2 " "no grace: the fresh pair is idle and goes"

# The reaper defers to tmux-attach: while a terminal holds a key's lock
# (holder check, pick, claim), nothing of that key is killed.
tmux new-session -d -s locked
tmux new-session -d -t =locked -s locked_3
flock -o "$XDG_RUNTIME_DIR/tmux-attach-locked.lock" sleep 8 &
lock_pid=$!
sleep 0.5
TMUX_REAP_GRACE=0 "$REAPER" --apply >/dev/null
assert_eq "$(names)" "busy hold hold_99 locked locked_3 nest orphan_2 " "lock held: the key's sessions are kept"
kill "$lock_pid"; wait "$lock_pid" 2>/dev/null
TMUX_REAP_GRACE=0 "$REAPER" --apply >/dev/null
assert_eq "$(names)" "busy hold hold_99 nest orphan_2 " "lock free: the idle pair goes"

# A group without a holder whose other member goes while the reaper waits
# on the key's lock: the view is now the group's last member, so it is
# kept with its windows and its work. The lock is held on a test-shell fd
# that the reaper does not inherit, and released well inside the reaper's
# lock wait, so the view is kept by the re-read, not by a busy lock.
tmux new-session -d -s lone_1
tmux new-window -t =lone_1
tmux send-keys -t =lone_1: 'sleep 300' Enter
tmux new-session -d -t =lone_1 -s lone_2
exec 8>"$XDG_RUNTIME_DIR/tmux-attach-lone.lock"
flock 8
TMUX_REAP_GRACE=0 "$REAPER" --apply >/dev/null 8>&- &
reaper_pid=$!
sleep 0.5
assert_ok "precondition: the reaper waits on the lock" kill -0 "$reaper_pid"
tmux kill-session -t =lone_2
exec 8>&-
wait "$reaper_pid"
assert_eq "$(names)" "busy hold hold_99 lone_1 nest orphan_2 " "member gone under the lock: the last view is kept"
assert_eq "$(tmux list-windows -t =lone_1 -F '#{window_id}' 2>/dev/null | wc -l)" "2" "the last view keeps both windows"
tmux kill-session -t =lone_1 2>/dev/null

# A pane whose own process is a program is work, child or no child: a
# window started as a program, and a shell that replaced itself with one.
# Neither has a child process, which is all the idle rule used to ask.
pane_comm() { ps -o comm= -p "$(tmux list-panes -t "=$1:" -F '#{pane_pid}')"; }
pane_kids() { pgrep -P "$(tmux list-panes -t "=$1:" -F '#{pane_pid}')" | wc -l; }
tmux new-session -d -s prog 'exec sleep 300'
# A shell's file under another path is not one of the system's shells: a
# copy named bash, here waiting at its own prompt with no child.
cp /usr/bin/dash "$T/bash"
tmux new-session -d -s copy "exec $T/bash"
tmux new-session -d -s execd
tmux send-keys -t =execd: 'exec sleep 301' Enter
sleep 1
assert_eq "$(pane_comm prog) $(pane_kids prog)" "sleep 0" "precondition: the pane's own process is the program, with no child"
assert_eq "$(pane_comm execd) $(pane_kids execd)" "sleep 0" "precondition: the shell replaced itself with the program, with no child"
assert_eq "$(readlink "/proc/$(tmux list-panes -t =copy: -F '#{pane_pid}')/exe") $(pane_kids copy)" "$T/bash 0" "precondition: the pane's own process is the copy named bash, with no child"
assert_eq "$(TMUX_REAP_GRACE=0 would "$REAPER")" "" "no grace: a pane whose own process is a program, or a shell from another directory, is not named"
TMUX_REAP_GRACE=0 "$REAPER" --apply >/dev/null
assert_eq "$(names)" "busy copy execd hold hold_99 nest orphan_2 prog " "a pane whose own process is a program, or a shell from another directory, is kept"
tmux kill-session -t =copy 2>/dev/null
tmux kill-session -t =prog 2>/dev/null
tmux kill-session -t =execd 2>/dev/null

# A program that starts in an idle shell while the reaper waits on the
# key's lock: the snapshot said idle, the re-read under the lock sees the
# child. The lock is held and released as in the case of the last view.
tmux new-session -d -s late
sleep 0.5
exec 8>"$XDG_RUNTIME_DIR/tmux-attach-late.lock"
flock 8
started=$EPOCHREALTIME
TMUX_REAP_GRACE=0 "$REAPER" --apply >/dev/null 8>&- &
reaper_pid=$!
sleep 0.5
assert_ok "precondition: the reaper has read the session as idle and waits on its lock" pgrep -P "$reaper_pid" -x flock
tmux send-keys -t =late: 'sleep 300' Enter
sleep 0.5
assert_eq "$(pane_kids late)" "1" "precondition: the program runs before the lock is released"
exec 8>&-
assert_ok "precondition: the lock was released well inside the reaper's two seconds, so a busy lock did not keep the session" test "$(ms_since "$started")" -lt 1700
wait "$reaper_pid"
assert_eq "$(names)" "busy hold hold_99 late nest orphan_2 " "program started under the lock: the session is kept"
tmux kill-session -t =late 2>/dev/null

# A member of an idle holder's group gets a client while the reaper waits
# on the key's lock: the holder keeps the windows alive for that terminal,
# so it stays. The view is as old as the holder, so the grace does not
# protect the pair.
tmux new-session -d -s grp
tmux new-session -d -t =grp -s grp_7
sleep 0.5
exec 8>"$XDG_RUNTIME_DIR/tmux-attach-grp.lock"
flock 8
started=$EPOCHREALTIME
TMUX_REAP_GRACE=0 "$REAPER" --apply >/dev/null 8>&- &
reaper_pid=$!
sleep 0.5
assert_ok "precondition: the reaper has read the holder as idle and waits on its lock" pgrep -P "$reaper_pid" -x flock
# The client must not inherit the lock's descriptor, or the lock would stay
# busy after the release below and the holder would be kept for that.
attach 'attach -t =grp_7' 8>&-
sleep 0.7
assert_eq "$(attached grp_7)" "1" "precondition: the view has a client before the lock is released"
exec 8>&-
assert_ok "precondition: the lock was released well inside the reaper's two seconds, so a busy lock did not keep the holder" test "$(ms_since "$started")" -lt 1700
wait "$reaper_pid"
assert_eq "$(names)" "busy grp grp_7 hold hold_99 nest orphan_2 " "client on a group member under the lock: the holder is kept"
tmux kill-session -t =grp_7 2>/dev/null
tmux kill-session -t =grp 2>/dev/null

# Two panes in one window are not one idle shell.
tmux new-session -d -s split
tmux split-window -d -t =split:
# A child listing that fails is not "no child": with a pgrep that cannot
# run, nothing is idle. The control without it names the idle shell.
tmux new-session -d -s blind
sleep 0.5
printf '#!/bin/sh\nexit 3\n' > "$T/bin/pgrep"
chmod +x "$T/bin/pgrep"
assert_eq "$(TMUX_REAP_GRACE=0 would "$REAPER")" "" "a failing child listing keeps every session"
rm -f "$T/bin/pgrep"
assert_eq "$(TMUX_REAP_GRACE=0 would "$REAPER")" "blind " "control: the idle shell is named, the split window is not"
tmux kill-session -t =blind 2>/dev/null
tmux kill-session -t =split 2>/dev/null

"$T/bin/tmux" kill-server 2>/dev/null; wait
finish
