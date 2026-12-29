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
# systemd-inhibit starts its command as a child, and only once logind has
# granted the lock. Two marker files make it refuse, at once or after a while.
fake systemd-inhibit inhibit '
if [ -e '"$T"'/inhibit-refuse ]; then
    [ -e '"$T"'/inhibit-slow ] && sleep 0.6
    echo "Failed to inhibit: Access denied" >&2
    exit 1
fi
while [ $# -gt 0 ]; do case $1 in --*) shift ;; *) break ;; esac; done
"$@" & c=$!
# Under the marker this number passes to another program, as a reused PID would look.
if [ -e '"$T"'/inhibit-stranger ]; then echo $$ > '"$T"'/stranger.pid; exec sleep 30; fi
trap "kill $c 2>/dev/null" TERM
wait $c'
# The profile daemon, as far as awake meets it: the active profile is a file,
# a set drops every hold and reaches the firmware's own file, where the
# lowest profile has another name. Holds are files that a test writes for
# another program. Marker files make every question hang, make the list of
# holds fail, or keep a set (any, or the one to balanced) from reaching the
# firmware.
fake powerprofilesctl powerprofilesctl '
P='"$T"'/profile; D='"$T"'/profile-holds; F='"$T"'/root/sys/firmware/acpi/platform_profile
mkdir -p "$D"
if [ -e '"$T"'/pp-hang ]; then exec sleep 30; fi
case $1 in
    get) cat "$P" ;;
    set)
        [ ! -e '"$T"'/pp-slow ] || sleep 0.8
        echo "$2" > "$P"; rm -f "$D"/*
        if [ ! -e '"$T"'/pp-noshow ] && [ -d "${F%/*}" ] && ! { [ -e '"$T"'/pp-noshow-balanced ] && [ "$2" = balanced ]; }; then
            case $2 in power-saver) echo low-power > "$F" ;; *) echo "$2" > "$F" ;; esac
        fi
        ;;
    list-holds) [ ! -e '"$T"'/pp-list-fail ] || exit 1; cat "$D"/* 2>/dev/null; : ;; # an empty list is an answer too: the real one exits 0
esac'
# The compositor remembers the panel's power-save mode; logind reports a dock
# or an external display when the marker file exists. With bus-fail every
# call that changes something fails, as on a session bus that is gone.
# logind says that the session is
# locked when the marker file exists, and the desktop then leaves a lock
# call without an answer, as the real one does: here it fails at once, as
# the call's time limit would make it. With lock-late the lock takes, and
# its answer still never comes.
fake busctl busctl '
case "$*" in
    *set-property*|*" call "*|call*) [ ! -e '"$T"'/bus-fail ] || exit 1 ;;
esac
case "$*" in
    *get-property*Docked*) if [ -e '"$T"'/docked ]; then echo "b true"; else echo "b false"; fi ;;
    *get-property*LockedHint*) if [ -e '"$T"'/locked ]; then echo "b true"; else echo "b false"; fi ;;
    *ScreenSaver*Lock*)
        [ ! -e '"$T"'/locked ] || exit 1
        [ ! -e '"$T"'/lock-late ] || { touch '"$T"'/locked; exit 1; } ;;
    *get-property*PowerSaveMode*) echo "i $(cat '"$T"'/panel 2>/dev/null || echo 0)" ;;
    *set-property*PowerSaveMode*) for a; do last=$a; done; echo "$last" > '"$T"'/panel ;;
    *login1.Manager*Suspend*) [ ! -e '"$T"'/suspend-refuse ] || exit 1; echo suspend >> '"$T"'/suspend.log ;;
esac'
fake paplay paplay '[ ! -e '"$T"'/paplay-slow ] || sleep 0.4'
fake notify-send notify-send ''
# awake asks logind over the bus, never through systemctl, which without a
# terminal would try to override other programs' blocks: this one is a tripwire.
fake systemctl systemctl ''
}
ln -s "$A" "$T/bin/awake"

export PATH="$T/bin:$PATH" XDG_RUNTIME_DIR="$T/run" XDG_STATE_HOME="$T/state" AWAKE_ROOT="$T/root"
export AWAKE_TICK=0.1 AWAKE_SAMPLE_EVERY=1 AWAKE_WATCH=0
# Each stand-in must be the one a call finds: a real one would take a real
# lid lock, blank the real panel, sound a real alarm or suspend the machine.
for f in systemd-inhibit powerprofilesctl busctl paplay notify-send systemctl; do
    if [ "$(command -v "$f")" != "$T/bin/$f" ]; then
        echo "awake.test.sh: $f on PATH is not the stand-in; refusing to run" >&2
        exit 1
    fi
done
# What this run started in a session of its own (every supervisor, guard and
# lock launcher) and that still runs: the processes that carry this run's root
# in their environment and are not of this shell's session. Once finish has
# removed $T the stand-ins are gone with it, and one that outlived them would
# find the real lid lock, panel, alarm and suspend on PATH.
session_of() { local s f; { IFS= read -r s < "/proc/$1/stat"; } 2>/dev/null || return 1; read -r -a f <<< "${s##*) }"; echo "${f[3]}"; }
survivors() {
    local d pid mine
    mine=$(session_of $$)
    for d in /proc/[0-9]*; do
        pid=${d#/proc/}
        grep -qzxF "AWAKE_ROOT=$T/root" "$d/environ" 2>/dev/null || continue
        [ "$(session_of "$pid")" = "$mine" ] || echo "$pid"
    done
}
sweep() { local pid; for pid in $(survivors); do kill -9 "$pid" 2>/dev/null; done; }
# By path: once finish has removed $T, the trap's call fails instead of reaching a real hold.
trap '[ -n "$T" ] && "$T/bin/awake" --release all >/dev/null 2>&1; sweep; kill $(jobs -p) 2>/dev/null' EXIT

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

sleep 30 & p=$!
"$A" --pid "$p" --for 0 >/dev/null; "$A" --pid "$p" --for 0 >/dev/null
first=$(holds | head -n 1)
"$A" --release "$first" >/dev/null
assert_eq "$(holds | wc -l)" "1" "release by id ends one hold"
"$A" --release all >/dev/null
assert_eq "$(holds | wc -l)" "0" "release all ends the rest"
assert_fail "release with nothing held fails" "$A" --release all
kill "$p"

# A plain hold has no owner: a second one is a correction, and takes its place.
"$A" --for 30s >/dev/null; first=$(holds)
out=$("$A" --for 60s)
assert_eq "$(holds | wc -l)" "1" "a second plain hold leaves one hold"
assert_ok "and it is the new one" test "$(holds)" != "$first"
assert_contains "$out" "in place of hold $first" "and says whose place it took"
sleep 30 & p=$!
"$A" --pid "$p" --for 0 >/dev/null; "$A" --for 30s >/dev/null
assert_eq "$(holds | wc -l)" "2" "a hold on a process is not replaced by a plain one"
"$A" -- sleep 5 2>/dev/null & c=$!
held() { [ "$(holds | wc -l)" -eq "$1" ]; }
wait_for 3 held 3
"$A" --for 30s >/dev/null
assert_eq "$(holds | wc -l)" "3" "nor is a hold on a command"
"$A" --release all >/dev/null; kill "$p" "$c" 2>/dev/null

# --until names the end by the clock: the next time it shows that time, which
# for a time that has passed today is tomorrow's. The times wanted come from
# date, by another road than the script's.
endof() { sed -n 's/^ends=//p' "$T/run/awake/$1.hold"; }
near() { [ "$1" -ge "$2" ] && [ "$1" -le $(($2 + 3)) ]; } # the end is the time named, plus the supervisor's setup
ahead() { # sets t to the clock two minutes from now and want to its second
    t=$(printf '%(%H:%M)T' $((EPOCHSECONDS + 120)))
    want=$(date -d "$t" +%s); [ "$want" -gt "$EPOCHSECONDS" ] || want=$(date -d "tomorrow $t" +%s)
}
ahead
out=$("$A" --until "$t"); id=$(holds)
assert_ok "--until ends the hold when the clock shows that time" near "$(endof "$id")" "$want"
assert_contains "$out" "$t" "and announces that time"
assert_contains "$("$A" --list)" "(until $t)" "and the list says what was asked"
now=$(printf '%(%H:%M)T' -1)
want=$(date -d "tomorrow $now" +%s)
out=$("$A" --until "$now"); id2=$(holds)
assert_ok "a time that has passed today is tomorrow's" near "$(endof "$id2")" "$want"
assert_contains "$out" "until tomorrow $now" "and the announcement names the day"
assert_contains "$out" "in place of hold $id" "a plain --until hold takes the place of the plain hold before it"
assert_contains "$("$A" --list)" "until tomorrow $now" "the list names the day too"
"$A" --until "$((10#${now%%:*})):${now#*:}" >/dev/null
assert_ok "an hour without its leading zero is the same time" near "$(endof "$(holds)")" "$want"
assert_contains "$("$A" --for 48h)" "until $(printf '%(%Y-%m-%d)T' $((EPOCHSECONDS + 172800))) " "an end beyond tomorrow is announced with its date"
out=$("$A" --for 2s)
assert_ok "an end today is announced by its time alone" grep -qE 'until [0-9]{2}:[0-9]{2} \(' <<< "$out"
wait_for 4 no_holds
for bad in 7 24:00 12:60 7:5 soon 1h ''; do
    assert_contains "$("$A" --until "$bad" 2>&1)" "not a time of day" "--until refuses '$bad'"
done
ahead
assert_contains "$("$A" --until "$t" --for 1h 2>&1)" "cannot be used together" "--until is refused with --for"
"$A" --until "$t" -- true 2>/dev/null
assert_eq "$?" "125" "--until is refused with a command"
assert_eq "$(holds | wc -l)" "0" "a refused --until starts no hold"
sleep 30 & p=$!
"$A" --pid "$p" --until "$t" >/dev/null; id=$(holds)
assert_ok "--until caps a hold on a process" near "$(endof "$id")" "$want"
kill "$p"
assert_ok "and that hold still ends with its process" wait_for 3 no_holds

"$A" --for 30s >/dev/null; id=$(holds)
assert_ok "precondition: the lock's waiter runs" pgrep -f "^tail --pid=$id "
kill -9 "$id"
# shellcheck disable=SC2016  # $0 is the inner shell's argument
assert_ok "a killed supervisor does not leak the lock" wait_for 3 sh -c '! pgrep -f "^tail --pid=$0 " >/dev/null' "$id"
assert_eq "$(holds | wc -l)" "0" "a killed supervisor's record is dropped from the list"

assert_fail "a release that names no hold is refused" "$A" --release
assert_contains "$("$A" --release 2>&1)" "which hold" "and asks which one"

# --- samples and the log ----------------------------------------------------

zone() { # n type temp [trip_type trip_temp]...
    local d="$T/root/sys/class/thermal/thermal_zone$1" i=0
    mkdir -p "$d"
    echo "$2" > "$d/type"
    echo "$3" > "$d/temp"
    shift 3
    while [ $# -ge 2 ]; do
        echo "$1" > "$d/trip_point_${i}_type"
        echo "$2" > "$d/trip_point_${i}_temp"
        i=$((i + 1))
        shift 2
    done
}
setlid() { printf 'state:      %s\n' "$1" > "$T/root/proc/acpi/button/lid/LID/state"; }
settemp() { echo "$1" > "$T/root/sys/class/thermal/thermal_zone0/temp"; }
mkroot() { # a laptop on the charger at 80%, lid open, SEN1 at 56 C
    local r="$T/root"
    rm -rf "$r" "$T/docked" "$T/profile-holds" "$T/stranger.pid" "$T/locked" "$T/lock-late"
    echo 0 > "$T/panel"
    mkdir -p "$r/proc/acpi/button/lid/LID" "$r/sys/class/power_supply/AC" \
        "$r/sys/class/power_supply/BAT0" "$r/sys/class/hwmon/hwmon0"
    zone 0 SEN1 56000 passive 65000 hot 75000 critical 80000
    zone 1 SEN2 1050 passive 65000 hot 75000 critical 80000
    zone 2 TCPU 54000 critical 110000
    zone 3 iwlwifi_1 0
    # A temp that cannot be read, as the wireless card's is with the radio off.
    rm "$r/sys/class/thermal/thermal_zone3/temp"
    mkdir "$r/sys/class/thermal/thermal_zone3/temp"
    setlid open
    echo 1 > "$r/sys/class/power_supply/AC/online"
    echo 80 > "$r/sys/class/power_supply/BAT0/capacity"
    echo 0 > "$r/sys/class/power_supply/BAT0/power_now"
    echo "0.50 0.40 0.30 1/100 1" > "$r/proc/loadavg"
    echo thinkpad > "$r/sys/class/hwmon/hwmon0/name"
    echo 2400 > "$r/sys/class/hwmon/hwmon0/fan1_input"
    echo 2500 > "$r/sys/class/hwmon/hwmon0/fan2_input"
    mkdir -p "$r/sys/class/leds/tpacpi::kbd_backlight"
    echo 2 > "$r/sys/class/leds/tpacpi::kbd_backlight/brightness"
    # A hold that ended under a closed lid left its guard waiting for this
    # open lid: once its notes are gone, none of its calls can land in the next
    # test. The profile comes after that: the guard finds none to compare with.
    wait_for 3 no_marks
    mkdir -p "$r/sys/firmware/acpi"
    setprofile balanced
    echo 0 > "$T/panel"
}
no_marks() { # no panel mark and no profile note is left
    local f
    for f in "$T"/run/awake/*.panel "$T"/run/awake/*.profile; do [ ! -e "$f" ] || return 1; done
}
setprofile() { # what the owner or the desktop does: the daemon's profile, and the firmware's name for it
    echo "$1" > "$T/profile"
    case $1 in power-saver) echo low-power ;; *) echo "$1" ;; esac > "$T/root/sys/firmware/acpi/platform_profile"
}
# log column: the named column of the log's first sample line
sample_col() { python3 -I -c 'import csv,sys
for r in csv.DictReader(open(sys.argv[1]), delimiter="\t"):
    if r["event"] == "sample": print(r.get(sys.argv[2], "no such column")); break' "$1" "$2"; }
logof() { ls "$T"/state/awake/*-"$1".tsv 2>/dev/null; }
export AWAKE_WATCH=1
mkroot

"$A" --for 1s >/dev/null; id=$(holds); log=$(logof "$id")
assert_contains "$("$A" --list)" "SEN1 56.0" "the list shows the hottest board sensor"
wait_for 3 no_holds
assert_contains "$(head -n 1 "$log")" "$(printf 'time\tevent\tdetail\tlid\tac\tbat_pct\tbat_w\tload1\thottest')" "the header starts with the fixed columns"
assert_eq "$(sed -n 2p "$log" | cut -f2)" "start" "the first line is the start"
assert_contains "$(grep -P '\tsample\t' "$log" | head -n 1)" "SEN1 56.0" "a sample names the hottest board sensor"
assert_contains "$(grep -P '\tsample\t' "$log" | head -n 1)" "$(printf '\tNA\t')" "an unreadable zone reads NA"
assert_contains "$(grep -P '\tsample\t' "$log" | head -n 1)" "$(printf '\t2400\t2500\t0\t')" "a sample has the fans and the display power"
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\ttime')" "the last line is the end with its reason"
assert_eq "$(python3 -I -c 'import csv,sys; print(len({len(r) for r in csv.reader(open(sys.argv[1]), delimiter="\t")}))' "$log")" "1" "every line has the header's column count"
assert_contains "$(head -n 1 "$log")" "$(printf '\tgpu_power\tkbd_light\tprofile')" "the header ends with the keyboard light and the profile"
assert_eq "$(sample_col "$log" kbd_light)" "2" "a sample has the keyboard light's level"
assert_eq "$(sample_col "$log" profile)" "balanced" "a sample has the firmware's power profile"

rm -r "$T/root/sys/class/leds" "$T/root/sys/firmware"
"$A" --for 1s >/dev/null; id=$(holds); log=$(logof "$id"); wait_for 3 no_holds
assert_eq "$(sample_col "$log" kbd_light)" "NA" "a laptop without a keyboard light reads NA"
assert_eq "$(sample_col "$log" profile)" "NA" "a laptop without a firmware profile reads NA"
mkroot

for i in $(seq 10 31); do : > "$T/state/awake/2026-01-$i-0000-1.tsv"; done
"$A" --for 1s >/dev/null; wait_for 3 no_holds
assert_eq "$(find "$T/state/awake" -name '*.tsv' | wc -l)" "20" "the 20 newest logs are kept"
assert_nofile "$T/state/awake/2026-01-10-0000-1.tsv" "the oldest log is removed"

AWAKE_WATCH=0 "$A" --for 1s >/dev/null; id=$(holds)
assert_eq "$(logof "$id" | wc -l)" "0" "a bare lock writes no log"
wait_for 3 no_holds

# --- heat and battery levels, the ladder, sounds and the notice -------------

export AWAKE_WARN_REPEAT=0.3 AWAKE_EASE_AFTER=0.3 AWAKE_WARN_AFTER=0.3 AWAKE_CALM_FOR=0.6
sleeper_hold() { # a hold with no cap on a process that outlives it: sets p, id, log
    sleep 30 & p=$!
    "$A" --pid "$p" --for 0 >/dev/null
    id=$(holds); log=$(logof "$id")
}
events() { grep -cP "\t$1\t" "$log"; }
steps() { grep -P '\tstep\t' "$log" | cut -f3; }
ladder() { sed -n "s/^$1=//p" "$T/run/awake/ladder" 2>/dev/null; } # one field of the ladder's state
ladder_is() { [ "$(ladder "$1")" = "$2" ]; }
ladder_runs() { local v; v=$(ladder "$1"); [ -n "$v" ] && [ "$v" -gt 0 ]; } # a clock of the ladder runs
sets() { grep -c '^set ' "$T/powerprofilesctl.log"; }
closed_hold() { # [profile]: a hold under a closed lid, performance unless named: sets p, id, log
    mkroot; setprofile "${1:-performance}"
    : > "$T/powerprofilesctl.log"; : > "$T/paplay.log"; : > "$T/notify-send.log"; : > "$T/suspend.log"
    sleeper_hold
    setlid closed
    wait_for 2 grep -qP '\tlid-closed\t' "$log"
}

# With the lid open the watcher only writes its log.
mkroot; setprofile performance; : > "$T/powerprofilesctl.log"; : > "$T/paplay.log"; sleeper_hold
settemp 90000; sleep 1
assert_eq "$(holds | wc -l)" "1" "90 C under an open lid does not end the hold"
assert_eq "$(events step)$(events warn)$(events limit)" "000" "and brings no step, no warn and no limit"
assert_eq "$(sets)" "0" "and sets no profile"
assert_eq "$(count dialog-warning "$T/paplay.log")" "0" "and plays no sound"
echo 0 > "$T/root/sys/class/power_supply/AC/online"; echo 5 > "$T/root/sys/class/power_supply/BAT0/capacity"; sleep 0.5
assert_eq "$(holds | wc -l)" "1" "5% on battery under an open lid does not end the hold either"
"$A" --release all >/dev/null; kill "$p"

# One hold down the ladder and up again, then to the limit.
closed_hold
settemp 76000
assert_ok "76 C held for its time sets balanced" wait_for 2 grep -qP '\tstep\tbalanced: SEN1 76' "$log"
assert_eq "$(cat "$T/profile")" "balanced" "the daemon was asked for balanced"
sleep 0.8
assert_eq "$(count dialog-warning "$T/paplay.log")" "0" "the ease level makes no sound"
assert_eq "$(cat "$T/profile")$(events warn)" "balanced0" "76 C goes no further down"
settemp 81000
assert_ok "81 C held for its time logs a warn" wait_for 2 grep -qP '\twarn\tSEN1 81.0\t' "$log"
assert_ok "and sets power-saver" wait_for 2 grep -qx power-saver "$T/profile"
# shellcheck disable=SC2016  # $0 is the inner shell's argument
assert_ok "the warn sound repeats" wait_for 2 sh -c '[ "$(grep -c dialog-warning "$0")" -ge 2 ]' "$T/paplay.log"
settemp 78000; sleep 0.8
assert_eq "$(events warn-clear)" "0" "78 C is inside the hysteresis"
assert_eq "$(cat "$T/profile")" "power-saver" "and the ease level never raises a profile"
settemp 76900
assert_ok "below 77 C the warn clears" wait_for 2 grep -qP '\twarn-clear\t' "$log"
sleep 0.2; n=$(count dialog-warning "$T/paplay.log"); sleep 0.8
assert_eq "$(count dialog-warning "$T/paplay.log")" "$n" "the sound stops after the clear"
settemp 60000
assert_ok "calm for its time goes one rung up" wait_for 3 grep -qP '\tstep\tbalanced: calm' "$log"
assert_ok "and after the same time again, to the top" wait_for 3 grep -qP '\tstep\tperformance: calm' "$log"
sleep 0.3
assert_eq "$(ladder wait)" "600" "the wait is the calm time until a step up is undone"
settemp 82000
assert_ok "82 C from the top goes to power-saver" wait_for 2 grep -qx power-saver "$T/profile"
assert_eq "$(steps | tail -n 2 | cut -d: -f1 | tr '\n' ' ')" "performance power-saver " "in one step, over the rung between"
assert_ok "a step down after a step up doubles the wait" wait_for 2 ladder_is wait 1200
setlid open
assert_ok "at the opening the top rung's profile is set again" wait_for 2 grep -qx performance "$T/profile"
assert_ok "and the ladder's state is gone" wait_for 2 test ! -e "$T/run/awake/ladder"
setlid closed; wait_for 2 test -e "$T/run/awake/ladder"
: > "$T/powerprofilesctl.log"
settemp 86000
assert_ok "86 C ends the hold" wait_for 3 no_holds
assert_contains "$(cat "$log")" "$(printf 'limit\theat SEN1 86.0')" "the limit is logged with its reason"
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\theat')" "the hold ends with the reason heat"
assert_eq "$(count alarm-clock-elapsed "$T/paplay.log")" "3" "the limit sound plays three times"
assert_eq "$(cat "$T/profile")" "power-saver" "the limit sets power-saver and leaves it"
assert_eq "$(awk -F'\t' '$2 == "step" && $3 == "power-saver: the limit" { print $NF }' "$log")" "low-power" "the limit's profile is a line of the log, with the profile as it is from then on"
assert_eq "$(cat "$T/suspend.log")" "suspend" "the limit asks logind to suspend"
assert_ok "and the log says that it was accepted" grep -qP '\tsample\tsuspend asked: accepted\t' "$log"
assert_contains "$(cat "$T/notify-send.log")" "86.0" "the notice names the peak"
assert_contains "$(cat "$T/notify-send.log")" "$log" "the notice names the log"
assert_contains "$(cat "$T/notify-send.log")" "power-saver" "the notice names the profile the laptop was left on"
assert_ok "the target outlives the hold" kill -0 "$p"
# shellcheck disable=SC2016
assert_ok "the lock ends with the hold" wait_for 3 sh -c '! pgrep -f "^tail --pid=$0 -f" >/dev/null' "$id"
kill "$p"

# A level that is not held for its time brings nothing.
AWAKE_EASE_AFTER=1 closed_hold
settemp 76000; sleep 0.3; settemp 70000; sleep 1.3
assert_eq "$(events step)" "0" "a level that is not held for its time sets nothing"
"$A" --release all >/dev/null; kill "$p"

# The top rung is the profile at the closing.
closed_hold balanced
settemp 76000; sleep 0.8
assert_eq "$(events step)" "0" "from balanced the ease level has nothing to set"
settemp 81000
assert_ok "from balanced the warn level sets power-saver" wait_for 2 grep -qx power-saver "$T/profile"
settemp 60000
assert_ok "and calm goes back to balanced" wait_for 3 grep -qP '\tstep\tbalanced: calm' "$log"
sleep 1
assert_eq "$(cat "$T/profile")" "balanced" "and never above the top rung"
"$A" --release all >/dev/null; kill "$p"

closed_hold power-saver
settemp 81000
assert_ok "in power-saver the warn level still warns" wait_for 2 grep -qP '\twarn\t' "$log"
assert_ok "and sounds" wait_for 2 grep -q dialog-warning "$T/paplay.log"
assert_eq "$(sets)" "0" "and sets nothing"
"$A" --release all >/dev/null; kill "$p"

# A profile picked under the closed lid becomes the top rung.
closed_hold
settemp 76000
# The step's own log line, not the daemon's file: the stand-in writes that before the firmware's.
wait_for 2 grep -qP '\tstep\tbalanced: SEN1' "$log"
setprofile power-saver
assert_ok "a profile picked during the hold is seen" wait_for 2 grep -qP '\tstep\tpower-saver: picked' "$log"
assert_ok "and becomes the top rung" wait_for 2 ladder_is top power-saver
settemp 60000; sleep 1.2
assert_eq "$(cat "$T/profile")" "power-saver" "so calm does not go above it"
"$A" --release all >/dev/null
assert_eq "$(cat "$T/profile")" "power-saver" "and the end of the hold leaves it"
kill "$p"

# A state without a living member is not a ladder.
closed_hold
settemp 81000
wait_for 2 grep -qx power-saver "$T/profile"
kill -9 "$id"; settemp 56000
sleeper_hold
assert_ok "a new hold starts a new ladder" wait_for 2 ladder_is top power-saver
assert_eq "$(ladder members | wc -w)" "1" "with itself as the only member"
"$A" --release all >/dev/null; kill "$p"

# A set that does not reach the firmware is no step, and is tried again.
closed_hold
touch "$T/pp-noshow"
settemp 76000
assert_ok "a set that does not show is logged" wait_for 2 grep -qP '\tstep\tbalanced did not show' "$log"
assert_eq "$(ladder rung)" "performance" "and is no step"
rm "$T/pp-noshow"
assert_ok "and is tried again" wait_for 3 grep -qP '\tstep\tbalanced: SEN1 76' "$log"
"$A" --release all >/dev/null; kill "$p"

# Another program's hold with the daemon: a set would end it, so the ladder rests.
closed_hold
mkdir -p "$T/profile-holds"; echo "Reason: a game" > "$T/profile-holds/other"
settemp 76000
assert_ok "another program's hold makes the ladder rest" wait_for 2 grep -qP '\tstep\tnone: another program holds a profile' "$log"
sleep 0.8
assert_eq "$(cat "$T/profile")$(sets)" "performance0" "and nothing is set"
assert_eq "$(events 'step\tnone: another program holds a profile')" "1" "and it is said once"
rm "$T/profile-holds/other"
assert_ok "once that hold is gone the step is made" wait_for 3 grep -qx balanced "$T/profile"
"$A" --release all >/dev/null; kill "$p"

# Another program's hold that moves the profile is not the owner's pick: the top rung stays.
closed_hold balanced
settemp 81000; wait_for 2 grep -qP '\tstep\tpower-saver: SEN1' "$log"
mkdir -p "$T/profile-holds"; echo "Reason: a game" > "$T/profile-holds/other"; setprofile performance
assert_ok "a profile moved by another program's hold makes the ladder rest" wait_for 2 grep -qP '\tstep\tnone: another program holds a profile' "$log"
sleep 0.5
assert_eq "$(events 'step\t[^\t]*picked by the owner')" "0" "and is not read as the owner's pick"
assert_ok "so the top rung stays" ladder_is top balanced
setprofile power-saver; rm "$T/profile-holds/other" # the hold ends: the daemon falls back to the profile last set
settemp 60000
assert_ok "and the ladder goes on from it afterwards" wait_for 3 grep -qP '\tstep\tbalanced: calm' "$log"
"$A" --release all >/dev/null; kill "$p"

# No list of holds, no leave to set a profile.
closed_hold; touch "$T/pp-list-fail"
settemp 76000; sleep 1
assert_eq "$(sets)" "0" "a list of holds that cannot be had is no leave to set a profile"
rm "$T/pp-list-fail"
assert_ok "once it can be had the step is made" wait_for 3 grep -qx balanced "$T/profile"
"$A" --release all >/dev/null; kill "$p"

mkroot; touch "$T/pp-list-fail"; sleeper_hold
assert_contains "$(sed -n 2p "$log" | cut -f3)" "ladder off" "a profile daemon that does not answer at the start means no ladder"
rm "$T/pp-list-fail"; "$A" --release all >/dev/null; kill "$p"

# A step that failed waits for its own retry, and holds up no other.
AWAKE_EASE_AFTER=2 closed_hold
touch "$T/pp-noshow-balanced"
settemp 76000
wait_for 4 grep -qP '\tstep\tbalanced did not show' "$log"
settemp 82000
assert_ok "a step that failed does not hold up a more urgent one" wait_for 1 grep -qx power-saver "$T/profile"
rm "$T/pp-noshow-balanced"; "$A" --release all >/dev/null; kill "$p"

# The owner's pick starts the ladder over: an earlier step up is forgotten with it.
closed_hold
settemp 81000; wait_for 2 grep -qx power-saver "$T/profile"
settemp 60000; wait_for 3 grep -qP '\tstep\tbalanced: calm' "$log"; wait_for 2 ladder_is upped 1
setprofile performance
wait_for 2 grep -qP '\tstep\tperformance: picked' "$log"
assert_ok "a pick forgets the step up before it" wait_for 2 ladder_is upped 0
"$A" --release all >/dev/null; kill "$p"

# A second hold with levels of its own runs on the ladder's, the limit too.
closed_hold
settemp 72000; sleep 0.3
AWAKE_LIMIT_C=70 "$A" --pid "$p" --for 0 >/dev/null
id2=$(holds | grep -vx "$id")
sleep 1
assert_eq "$(holds | wc -l)" "2" "a second hold does not end the holds on a limit of its own"
assert_ok "and its log says whose levels it runs on" grep -qP '\tstep\tnone: this hold runs on the levels' "$(logof "$id2")"
"$A" --release all >/dev/null; kill "$p"

# A state file that is whole but damaged is no ladder, and no reason to die.
closed_hold
wait_for 2 test -e "$T/run/awake/ladder"; sleep 0.3
cp "$T/run/awake/ladder" "$T/ladder.saved"
setlid open; wait_for 2 test ! -e "$T/run/awake/ladder"
sed 's/^ease_mc=.*/ease_mc=broken/' "$T/ladder.saved" > "$T/run/awake/ladder"
setlid closed; sleep 0.8
assert_eq "$(holds)" "$id" "a damaged state does not end the watcher"
assert_ok "and a new ladder takes its place" ladder_is ease_mc 75000
"$A" --release all >/dev/null; kill "$p"

# Without the firmware's profile file there is no ladder; the warn and the limit stay.
mkroot; rm -r "$T/root/sys/firmware"; : > "$T/powerprofilesctl.log"; : > "$T/paplay.log"; sleeper_hold
assert_contains "$(sed -n 2p "$log" | cut -f3)" "ladder off" "without the profile file the start line says the ladder is off"
setlid closed; settemp 81000
assert_ok "the warn still comes" wait_for 2 grep -qP '\twarn\t' "$log"
assert_eq "$(sets)" "0" "and no profile is set"
"$A" --release all >/dev/null; kill "$p"

# A gap between two samples (a suspend, a clock that was set) starts the clocks anew.
AWAKE_EASE_AFTER=30 closed_hold
settemp 76000
wait_for 2 ladder_runs ease_since
since=$(ladder ease_since)
kill -STOP "$id"; sleep 2.5; kill -CONT "$id"; sleep 0.5
assert_ok "a gap between samples starts the clocks anew" test "$(ladder ease_since)" -gt "$since"
"$A" --release all >/dev/null; kill "$p"

# The battery limit.
closed_hold
echo 0 > "$T/root/sys/class/power_supply/AC/online"; echo 10 > "$T/root/sys/class/power_supply/BAT0/capacity"
assert_ok "10% on battery ends the hold" wait_for 3 no_holds
assert_contains "$(cat "$log")" "$(printf 'limit\tbattery 10')" "the battery limit is logged"
assert_eq "$(cat "$T/profile")" "power-saver" "and sets power-saver too"
kill "$p"

# A suspend that is refused: the laptop is still awake under its closed lid,
# so one hold stays, watches on and asks again.
closed_hold
touch "$T/suspend-refuse"
settemp 86000
assert_ok "a suspend that is refused is logged" wait_for 3 grep -qP '\tsample\tsuspend asked: refused' "$log"
sleep 0.3
assert_eq "$(holds)" "$id" "and the hold stays, to watch on"
assert_contains "$(cat "$T/notify-send.log")" "refused" "and the notice says that the suspend was refused"
assert_eq "$(count alarm-clock-elapsed "$T/paplay.log")" "3" "the alarm is not repeated while it waits"
rm "$T/suspend-refuse"
assert_ok "the suspend is asked for again, and the hold ends once it is accepted" wait_for 3 no_holds
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\theat')" "with the limit's reason"
kill "$p"

closed_hold
touch "$T/suspend-refuse"
settemp 86000
wait_for 3 grep -qP '\tsample\tsuspend asked: refused' "$log"
setlid open
assert_ok "a lid that opens ends the waiting for a suspend" wait_for 2 grep -qP '\tsample\tthe lid is open: the limit is over\t' "$log"
rm "$T/suspend-refuse"; n=$(count suspend "$T/suspend.log"); sleep 0.8
assert_eq "$(count suspend "$T/suspend.log")$(holds | wc -l)" "${n}1" "and no suspend is asked for after it, and the hold goes on"
"$A" --release all >/dev/null; kill "$p"

# The alarm is a call for the owner: a lid that is opened while it sounds is no lid to suspend under.
closed_hold; touch "$T/paplay-slow"
settemp 86000
wait_for 2 grep -qP '\tlimit\t' "$log"
setlid open
assert_ok "a lid opened during the alarm is seen" wait_for 4 grep -qP '\tsample\tthe lid is open: no suspend asked\t' "$log"
rm "$T/paplay-slow"; sleep 0.3
assert_eq "$(count suspend "$T/suspend.log")" "0" "and no suspend is asked for"
assert_eq "$(holds)" "$id" "and the hold goes on"
"$A" --release all >/dev/null; kill "$p"

closed_hold
echo 5 > "$T/root/sys/class/power_supply/BAT0/capacity"; sleep 0.5
assert_eq "$(holds | wc -l)" "1" "5% on the charger does not end the hold"
"$A" --release all >/dev/null; kill "$p"

# A limit is the machine's: every hold ends, the bare ones too, and the alarm sounds once.
mkroot; setprofile performance; : > "$T/paplay.log"; : > "$T/suspend.log"
sleep 30 & p=$!
"$A" --pid "$p" --for 0 >/dev/null; "$A" --pid "$p" --for 0 >/dev/null; AWAKE_WATCH=0 "$A" --pid "$p" --for 0 >/dev/null
assert_eq "$(holds | wc -l)" "3" "precondition: two watching holds and a bare one"
setlid closed; sleep 0.5; settemp 86000
assert_ok "a limit ends every hold, the bare one too" wait_for 5 no_holds
assert_eq "$(count alarm-clock-elapsed "$T/paplay.log")" "3" "with two watchers the alarm still sounds once"
assert_eq "$(cat "$T/suspend.log")" "suspend" "and the suspend is asked for once"
kill "$p"

mkroot; settemp 20000
export AWAKE_WARN_C=30 AWAKE_LIMIT_C=35
sleeper_hold; setlid closed
settemp 36000
assert_ok "a limit from the variables ends the hold" wait_for 3 no_holds
assert_contains "$(cat "$log")" "$(printf 'limit\theat SEN1 36.0')" "the variable limit is logged"
unset AWAKE_WARN_C AWAKE_LIMIT_C
kill "$p"

# The levels come from the trips: without any there are none, with one the other is 5 C away.
mkroot; rm -rf "$T/root/sys/class/thermal"; zone 0 SEN1 56000
echo 0 > "$T/root/sys/class/power_supply/AC/online"
sleeper_hold; setlid closed
assert_contains "$(sed -n 2p "$log" | cut -f3)" "heat levels off" "without a trip the start line says the heat levels are off"
settemp 95000; sleep 0.5
assert_eq "$(holds | wc -l)" "1" "without a trip heat does not end the hold"
echo 10 > "$T/root/sys/class/power_supply/BAT0/capacity"
assert_ok "the battery limit still works without a trip" wait_for 3 no_holds
kill "$p"

mkroot; rm -rf "$T/root/sys/class/thermal"; zone 0 SEN1 56000 critical 80000
setprofile performance; sleeper_hold; setlid closed
settemp 76000
assert_ok "with a critical trip only, the ease level sits 5 C under it" wait_for 2 grep -qx balanced "$T/profile"
"$A" --release all >/dev/null; kill "$p"

mkroot; settemp 90000
n=$(count handle-lid-switch "$T/inhibit.log")
"$A" --for 1s >/dev/null
assert_eq "$?" "0" "a hold starts whatever the board sensor reads"
wait_for 3 no_holds
n=$(count handle-lid-switch "$T/inhibit.log")
mkroot; echo 0 > "$T/root/sys/class/power_supply/AC/online"; echo 9 > "$T/root/sys/class/power_supply/BAT0/capacity"
assert_fail "a hold is refused under the battery floor" "$A" --for 30s
assert_contains "$("$A" --for 30s 2>&1)" "battery 9" "the refusal names the charge"
assert_eq "$(count handle-lid-switch "$T/inhibit.log")" "$n" "a refused hold takes no lock"
AWAKE_WATCH=0 "$A" --for 1s >/dev/null
assert_eq "$?" "0" "a bare lock has no levels and starts"
wait_for 3 no_holds

# Off the charger the ladder's top is balanced, until the charger is back.
setac() { echo "$1" > "$T/root/sys/class/power_supply/AC/online"; }
step_count() { grep -cP "\tstep\t$1" "$log"; }
closed_hold
setac 0
assert_ok "the charger going off is a line of the log" wait_for 2 grep -qP '\tcharger\toff\t' "$log"
assert_ok "off the charger performance steps down to balanced" wait_for 2 grep -qP '\tstep\tbalanced: off the charger' "$log"
assert_eq "$(cat "$T/profile")" "balanced" "the daemon was asked for balanced"
sleep 1.5
assert_eq "$(cat "$T/profile")$(events step)" "balanced1" "and calm does not go above balanced there"
settemp 81000
assert_ok "off the charger the warn level still sets power-saver" wait_for 2 grep -qx power-saver "$T/profile"
settemp 60000
assert_ok "and calm goes back to balanced" wait_for 3 grep -qP '\tstep\tbalanced: calm' "$log"
sleep 1.5
assert_eq "$(cat "$T/profile")$(step_count 'performance')" "balanced0" "and no further"
setac 1
assert_ok "the charger coming back is a line of the log" wait_for 2 grep -qP '\tcharger\ton\t' "$log"
assert_ok "back on the charger calm goes to the top" wait_for 3 grep -qP '\tstep\tperformance: calm' "$log"
wait_for 2 ladder_is upped 1
setac 0
# shellcheck disable=SC2016  # $0 is the inner shell's argument
assert_ok "the charger going off again sets balanced again" wait_for 2 sh -c '[ "$(grep -cP "\tstep\tbalanced: off the charger" "$0")" -ge 2 ]' "$log"
sleep 0.3
assert_eq "$(ladder wait)" "600" "a step down for the charger does not double the wait"
setlid open
assert_ok "at the opening the top rung's profile comes back, charger or not" wait_for 2 grep -qx performance "$T/profile"
"$A" --release all >/dev/null; kill "$p"

mkroot; setprofile performance; setac 0; sleeper_hold; setlid closed
assert_ok "a lid that closes off the charger sets balanced" wait_for 2 grep -qx balanced "$T/profile"
assert_eq "$(events charger)" "0" "and a charger that did not change is no line"
"$A" --release all >/dev/null; kill "$p"

closed_hold balanced
setac 0; wait_for 2 grep -qP '\tcharger\toff\t' "$log"; sleep 0.8
assert_eq "$(events step)" "0" "from balanced the charger has nothing to set"
"$A" --release all >/dev/null; kill "$p"

closed_hold
rm "$T/root/sys/class/power_supply/AC/online"; sleep 0.8
assert_eq "$(events step)$(events charger)" "00" "a charger that cannot be read sets nothing and is no line"
"$A" --release all >/dev/null; kill "$p"

AWAKE_BATTERY_TOP=performance closed_hold
setac 0
assert_ok "with the battery top at performance the charger is still a line" wait_for 2 grep -qP '\tcharger\toff\t' "$log"
sleep 0.8
assert_eq "$(events step)" "0" "and sets nothing"
"$A" --release all >/dev/null; kill "$p"

# A second hold with a battery top of its own runs on the ladder's: the two do not pull against each other.
closed_hold
AWAKE_BATTERY_TOP=performance "$A" --pid "$p" --for 0 >/dev/null
id2=$(holds | grep -vx "$id"); wait_for 2 sh -c '[ "$(sed -n "s/^members=//p" "$0" | wc -w)" = 2 ]' "$T/run/awake/ladder"
setac 0
assert_ok "with two holds the charger sets balanced" wait_for 2 grep -qx balanced "$T/profile"
sleep 1.5
assert_eq "$(cat "$log" "$(logof "$id2")" | grep -cP '\tstep\t(balanced|performance)')" "1" "in one step, which the other hold does not undo"
"$A" --release all >/dev/null; kill "$p"

mkroot
assert_fail "a battery top that is no profile of the ladder is refused" env AWAKE_BATTERY_TOP=fast "$A" --for 1s
assert_contains "$(AWAKE_BATTERY_TOP=power-saver "$A" --for 1s 2>&1)" "AWAKE_BATTERY_TOP" "and the refusal names the setting"
"$A" --release all >/dev/null 2>&1; wait_for 3 no_holds

# --- the session lock and the screen ---------------------------------------

screen_calls() { grep -E 'set-property|ScreenSaver' "$T/busctl.log"; }
guard_gone() { ! pgrep -f "awake __guard $1\$" >/dev/null; } # id: the hold's panel guard no longer runs

mkroot; : > "$T/busctl.log"; sleeper_hold
setlid closed
assert_ok "lid closed locks the session" wait_for 2 grep -q 'org.gnome.ScreenSaver Lock' "$T/busctl.log"
assert_ok "lid closed turns the panel off" wait_for 2 grep -q 'PowerSaveMode i 3' "$T/busctl.log"
assert_ok "lid closed is logged" wait_for 2 grep -qP '\tlid-closed\t' "$log"
assert_contains "$(screen_calls | head -n 1)" "ScreenSaver Lock" "the session is locked before the panel goes off"
setlid open
assert_ok "lid open turns the panel on" wait_for 2 grep -q 'PowerSaveMode i 0' "$T/busctl.log"
assert_ok "lid open is logged" wait_for 2 grep -qP '\tlid-open\t' "$log"
sleep 0.3
assert_eq "$(count 'ScreenSaver Lock' "$T/busctl.log")" "1" "one lock per closing"
assert_eq "$(count 'PowerSaveMode i' "$T/busctl.log")" "2" "one panel call per lid change"
"$A" --release all >/dev/null; kill "$p"

mkroot; setlid closed; : > "$T/busctl.log"; sleeper_hold
assert_ok "a hold started under a closed lid turns the panel off" wait_for 2 grep -q 'PowerSaveMode i 3' "$T/busctl.log"
id=$(holds)
"$A" --release all >/dev/null
sleep 1
assert_eq "$(count 'PowerSaveMode i 0' "$T/busctl.log")" "0" "a hold that ends under a closed lid leaves the panel off"
setlid open
assert_ok "and the panel comes back when the lid opens" wait_for 3 grep -qx 0 "$T/panel"
assert_ok "and nothing of the hold is left running" wait_for 3 guard_gone "$id"
kill "$p"

# A supervisor that dies without its end (kill -9, a fault): the panel it
# switched off stays off while the lid is closed and comes back when it opens.
mkroot; : > "$T/busctl.log"; sleeper_hold
setlid closed
wait_for 2 grep -qx 3 "$T/panel"
kill -9 "$id"
sleep 1.5
assert_eq "$(count 'PowerSaveMode i 0' "$T/busctl.log")" "0" "a killed supervisor's panel stays off under the closed lid"
setlid open
assert_ok "and comes back when the lid opens" wait_for 3 grep -qx 0 "$T/panel"
assert_ok "and its guard ends" wait_for 3 guard_gone "$id"
assert_nofile "$T/run/awake/$id.panel" "and its panel mark is gone"
kill "$p"

mkroot; : > "$T/busctl.log"; sleeper_hold
kill -9 "$id"
assert_ok "a supervisor killed with the panel on leaves no guard" wait_for 3 guard_gone "$id"
assert_eq "$(screen_calls | wc -l)" "0" "and its guard makes no panel call"
kill "$p"

mkroot; : > "$T/busctl.log"; sleeper_hold
"$A" --release all >/dev/null
assert_ok "a hold that ends with the panel on leaves no guard" wait_for 3 guard_gone "$id"
kill "$p"

# The mark is the guard's order: without it the guard touches nothing.
mkroot; : > "$T/busctl.log"; sleeper_hold
setlid closed
wait_for 2 grep -qx 3 "$T/panel"
kill -9 "$id"
rm -f "$T/run/awake/$id.panel"
assert_ok "a guard whose mark was removed ends" wait_for 3 guard_gone "$id"
setlid open
sleep 0.5
assert_eq "$(count 'PowerSaveMode i 0' "$T/busctl.log")" "0" "and switches nothing on"
kill "$p"

mkroot; setlid closed; : > "$T/busctl.log"
AWAKE_WATCH=0 "$A" --for 1s >/dev/null; wait_for 3 no_holds
assert_eq "$(screen_calls | wc -l)" "0" "a bare lock makes no lock and no panel call"

# --- more than one hold, a docked laptop, a refused lock --------------------

two_holds() { # two holds with no cap on one sleeper: sets p, id1, id2
    sleep 30 & p=$!
    "$A" --pid "$p" --for 0 >/dev/null; id1=$(holds)
    "$A" --pid "$p" --for 0 >/dev/null; id2=$(holds | grep -vx "$id1")
}

mkroot; : > "$T/busctl.log"; two_holds
setlid closed
# shellcheck disable=SC2016
assert_ok "both holds see the lid close" wait_for 2 sh -c '[ "$(grep -c "PowerSaveMode i 3" "$0")" -ge 2 ]' "$T/busctl.log"
"$A" --release "$id1" >/dev/null
assert_eq "$(cat "$T/panel")" "3" "a hold that ends under a closed lid leaves the panel off for the other"
echo 0 > "$T/panel"
assert_ok "a panel that came back on under the closed lid is switched off again" wait_for 2 grep -qx 3 "$T/panel"
"$A" --release "$id2" >/dev/null
sleep 1
assert_eq "$(cat "$T/panel")" "3" "the last hold to end under a closed lid leaves the panel off too"
setlid open
assert_ok "and the panel comes back when the lid opens" wait_for 3 grep -qx 0 "$T/panel"
kill "$p"

mkroot; setprofile performance; two_holds; setlid closed
settemp 76000
wait_for 3 grep -qx balanced "$T/profile"; sleep 0.5
assert_eq "$(cat "$(logof "$id1")" "$(logof "$id2")" | grep -cP '\tstep\tbalanced: ')" "1" "two holds make one step between them"
assert_eq "$(cat "$(logof "$id1")" "$(logof "$id2")" | grep -cP '\tstep\t[^\t]*picked')" "0" "and neither reads the other's step as a pick"
assert_eq "$(ladder members | wc -w)" "2" "both are members of the one ladder"
"$A" --release "$id1" >/dev/null
assert_eq "$(cat "$T/profile")" "balanced" "the end of one hold leaves the rung in place"
"$A" --release "$id2" >/dev/null; sleep 0.8
assert_eq "$(cat "$T/profile")" "balanced" "the last hold to end under a closed lid leaves the rung too"
assert_nofile "$T/run/awake/ladder" "and the ladder's state is gone"
setlid open
assert_ok "the top rung's profile comes back when the lid opens" wait_for 3 grep -qx performance "$T/profile"
assert_ok "and the note of it is gone" wait_for 2 test ! -e "$T/run/awake/$id2.profile"
kill "$p"

mkroot; setprofile performance; two_holds; setlid closed
settemp 76000
assert_ok "precondition: two holds stepped down" wait_for 3 grep -qx balanced "$T/profile"
"$A" --release all >/dev/null
setlid open
assert_ok "two holds that end together still bring the top rung's profile back at the opening" wait_for 3 grep -qx performance "$T/profile"
kill "$p"

mkroot; touch "$T/docked"; : > "$T/busctl.log"; sleeper_hold
setlid closed
assert_ok "a docked lid close is logged" wait_for 2 grep -qP '\tlid-closed\tdocked' "$log"
assert_eq "$(screen_calls | wc -l)" "0" "a docked laptop is neither locked nor blanked"
"$A" --release all >/dev/null; kill "$p"

mkroot; touch "$T/inhibit-refuse"
assert_fail "a refused lock fails the hold" "$A" --for 30s
assert_contains "$("$A" --for 30s 2>&1)" "Access denied" "the refusal passes logind's reason on"
touch "$T/inhibit-slow"
out=$("$A" --for 30s 2>/dev/null)
assert_eq "$?" "1" "a lock refused after a while fails the hold"
assert_eq "$out" "" "and no hold is announced for it"
assert_eq "$(holds | wc -l)" "0" "a refused lock leaves no hold"
rm -f "$T/inhibit-refuse" "$T/inhibit-slow"

# --- the smaller findings of the review -------------------------------------

some_holds() { [ -n "$(holds)" ]; }
unreadable() { rm -f "$T/root/sys/class/thermal/thermal_zone$1/temp"; mkdir "$T/root/sys/class/thermal/thermal_zone$1/temp"; }
# A session that is locked already is not asked to lock: the desktop answers
# that call only when its lock screen comes up, so on a locked session the
# call would wait out its time limit, at the closing and at every sample after.
mkroot; : > "$T/busctl.log"; touch "$T/locked"; sleeper_hold
setlid closed
assert_ok "a lid that closes on a locked session is logged" wait_for 2 grep -qP '\tlid-closed\t' "$log"
sleep 0.5
assert_eq "$(count 'ScreenSaver Lock' "$T/busctl.log")" "0" "a locked session is not asked to lock again"
assert_eq "$(events 'lid-closed\tthe session lock failed')" "0" "and its closing is not logged as a lock that failed"
"$A" --release all >/dev/null; kill "$p"

# A lock call without an answer on a session that is locked after it: the lock took.
mkroot; : > "$T/busctl.log"; touch "$T/lock-late"; sleeper_hold
setlid closed
assert_ok "a lid that closes is logged when the lock call gets no answer" wait_for 2 grep -qP '\tlid-closed\t' "$log"
sleep 0.5
assert_eq "$(events 'lid-closed\tthe session lock failed')" "0" "a lock call without an answer is no failure once the session is locked"
assert_eq "$(count 'ScreenSaver Lock' "$T/busctl.log")" "1" "and it is not made again"
"$A" --release all >/dev/null; kill "$p"

readable() { rmdir "$T/root/sys/class/thermal/thermal_zone$1/temp"; echo "$2" > "$T/root/sys/class/thermal/thermal_zone$1/temp"; }

# A bus that fails: the log says the session is not locked, the hold goes on,
# and the lock is tried again until it works.
mkroot; : > "$T/busctl.log"; touch "$T/bus-fail"; sleeper_hold
setlid closed
assert_ok "a failed session lock is logged" wait_for 2 grep -qP '\tlid-closed\tthe session lock failed\t' "$log"
assert_ok "a failed panel call is logged" wait_for 2 grep -qP '\tsample\tthe panel call failed\t' "$log"
sleep 0.5
assert_eq "$(events 'sample\tthe panel call failed')" "1" "the failed panel call is logged once"
assert_eq "$(holds | wc -l)" "1" "a failing bus does not end the hold"
rm "$T/bus-fail"
assert_ok "a session lock that failed is tried again" wait_for 2 grep -qP '\tsample\tthe session is locked\t' "$log"
assert_ok "and the panel goes off once the bus answers" wait_for 2 grep -qx 3 "$T/panel"
"$A" --release all >/dev/null; kill "$p"

# A release that lands during the alarm does not turn a heat end into a release.
closed_hold; touch "$T/paplay-slow"
settemp 86000
wait_for 2 grep -qP '\tlimit\t' "$log"
"$A" --release all >/dev/null
rm "$T/paplay-slow"
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\theat')" "a release during the limit sound does not relabel the end"
assert_eq "$(count alarm-clock-elapsed "$T/paplay.log")" "3" "and the alarm still plays three times"
assert_contains "$(cat "$T/notify-send.log")" "heat SEN1 86.0" "and the notice is still sent"
kill "$p"

# A name with a newline in it cannot write lines of its own into the record.
mkroot
nl=$'odd\nends=1\nname'
printf '#!/bin/sh\nexec sleep 30\n' > "$T/bin/$nl"; chmod +x "$T/bin/$nl"
"$A" -- "$nl" 2>/dev/null & c=$!
wait_for 3 some_holds
list=$("$A" --list)
assert_eq "$(printf '%s\n' "$list" | wc -l)" "1" "a newline in a command's name leaves one list line"
assert_contains "$list" "until -" "and forges no field of the record"
"$A" --release all >/dev/null; kill "$c"

# Settings the loop cannot run on are refused by name, before any lock.
mkroot
n=$(count handle-lid-switch "$T/inhibit.log")
assert_contains "$(AWAKE_TICK=2sec "$A" --for 1s 2>&1)" "AWAKE_TICK" "a tick that is no number is refused by name"
assert_fail "a sample interval of 0 is refused" env AWAKE_SAMPLE_EVERY=0 "$A" --for 1s
assert_fail "a battery floor that is no number is refused" env AWAKE_BATTERY_FLOOR=10% "$A" --for 1s
assert_fail "a heat limit that is no number is refused" env AWAKE_LIMIT_C=95C "$A" --for 1s
assert_fail "a warn level at or above the limit is refused" env AWAKE_WARN_C=80 AWAKE_LIMIT_C=80 "$A" --for 1s
assert_fail "an ease level at or above the warn level is refused" env AWAKE_EASE_C=80 AWAKE_WARN_C=80 "$A" --for 1s
assert_fail "a time that is no number is refused" env AWAKE_WARN_AFTER=soon "$A" --for 1s
assert_contains "$(AWAKE_TICK=10 AWAKE_SAMPLE_EVERY=7 "$A" --for 1s 2>&1)" "60 seconds" "a sample interval above 60 seconds is refused"
assert_fail "a duration too long to count is refused" "$A" --for 99999999999999999999d
wait_for 4 no_holds
assert_eq "$(count handle-lid-switch "$T/inhibit.log")" "$n" "none of them takes a lock"
AWAKE_SAMPLE_EVERY=08 AWAKE_BATTERY_FLOOR=08 "$A" --for 1s >/dev/null; id=$(holds); log=$(logof "$id")
wait_for 4 no_holds
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\ttime')" "a leading zero is read as decimal and the hold runs to its end"

mkroot; settemp 25000
export AWAKE_LIMIT_C=40
sleeper_hold; setlid closed
settemp 36000
assert_ok "a limit from the variable alone puts the warn level 5 C below it" wait_for 2 grep -qP '\twarn\tSEN1 36.0\t' "$log"
unset AWAKE_LIMIT_C
"$A" --release all >/dev/null; kill "$p"

# A reused process number. One cannot be staged, so the supervisor is handed
# a start time that is not the target's, which is how reuse looks to it; and
# the lock's launcher turns into another program under its number, which
# must then be left alone.
mkroot; sleep 30 & p=$!
AWAKE_WATCH=0 setsid "$A" __supervise pid "$p" 0 "process $p" "t.$$" 1 </dev/null >/dev/null 2>&1 &
sleep 0.5
assert_ok "a target whose number went to another process ends the hold" wait_for 2 no_holds
"$A" --release all >/dev/null 2>&1; kill "$p"

mkroot; touch "$T/inhibit-stranger"
sleep 30 & p=$!
out=$("$A" --pid "$p" --for 0); rm "$T/inhibit-stranger"
id=${out##*hold }; log=$(logof "${id%)}") # from the answer: this hold may be over before it can be listed
s=$(cat "$T/stranger.pid")
assert_ok "a lock launcher that is another program by now ends the hold" wait_for 3 no_holds
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\tlock-lost')" "as a lost lock"
assert_ok "and that program is left alone" kill -0 "$s"
kill "$s" "$p"

# A target that has exited but was not collected by its parent no longer runs.
mkroot
( sleep 1 & echo $! > "$T/zombie.pid"; exec sleep 30 ) & holder=$!
wait_for 2 test -s "$T/zombie.pid"
"$A" --pid "$(cat "$T/zombie.pid")" --for 0 >/dev/null
assert_eq "$(holds | wc -l)" "1" "precondition: a hold on a process that will not be collected"
assert_ok "a target that exited ends the hold, collected or not" wait_for 4 no_holds
kill "$holder" 2>/dev/null

# A second charger that is not plugged in does not put the laptop on battery.
closed_hold
mkdir "$T/root/sys/class/power_supply/ADP1"; echo 0 > "$T/root/sys/class/power_supply/ADP1/online"
echo 5 > "$T/root/sys/class/power_supply/BAT0/capacity"; sleep 0.6
assert_eq "$(holds | wc -l)" "1" "one charger that is plugged in is enough"
"$A" --release all >/dev/null; kill "$p"

# The 20 newest logs are kept, but never at the cost of a hold that still writes its own.
mkroot; sleeper_hold
assert_ok "a log's name carries the second of its start" test -n "$(basename "$log" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}-[0-9]+\.tsv$')"
for i in $(seq 10 34); do : > "$T/state/awake/2099-01-$i-000000-1.tsv"; done
sleep 30 & q=$!
"$A" --pid "$q" --for 0 >/dev/null
assert_ok "a live hold's log outlives the pruning" test -s "$log"
"$A" --release all >/dev/null; kill "$p" "$q"
rm -f "$T"/state/awake/2099-*

# Readings that vanish during a hold: the log says which level is blind, a
# warn is not cleared by a sensor that stopped answering, and nothing steps up.
closed_hold
unreadable 0
assert_ok "an unreadable board sensor reads NA, and a reading under 10 C is none" wait_for 2 grep -qP '\t-\tNA\t1\.0\t' "$log"
assert_ok "board sensors that give no reading are logged" wait_for 2 grep -qP '\tsample\theat levels blind' "$log"
assert_ok "silent sensors for the ease time set power-saver" wait_for 2 grep -qP '\tstep\tpower-saver: no board sensor' "$log"
assert_eq "$(events warn)$(count dialog-warning "$T/paplay.log")" "00" "without a warn and without a sound"
readable 0 81000
assert_ok "their return is logged" wait_for 2 grep -qP '\tsample\theat levels back\t' "$log"
wait_for 2 grep -qP '\twarn\t' "$log"; wait_for 2 grep -qx power-saver "$T/profile"
unreadable 0
sleep 1.2
assert_eq "$(events warn-clear)" "0" "sensors that stop answering do not clear a warn"
assert_eq "$(cat "$T/profile")" "power-saver" "and bring no step up"
assert_eq "$(events 'sample\theat levels blind[^\t]*')" "2" "each blindness is logged once"
readable 0 60000
mv "$T/root/sys/class/power_supply/AC/online" "$T/ac-online"
assert_ok "a charger state that cannot be read is logged" wait_for 2 grep -qP '\tsample\tbattery level blind' "$log"
mv "$T/ac-online" "$T/root/sys/class/power_supply/AC/online"
assert_ok "its return is logged" wait_for 2 grep -qP '\tsample\tbattery level back\t' "$log"
"$A" --release all >/dev/null; kill "$p"

# The command form: a failure of awake itself is told apart from the command's.
"$A" --for 1h -- true 2>/dev/null
assert_eq "$?" "125" "a refused command form exits 125"
touch "$T/inhibit-refuse"
"$A" -- touch "$T/ran" 2>/dev/null
assert_eq "$?" "125" "a command form without its lock exits 125"
assert_nofile "$T/ran" "and does not run the command"
rm -f "$T/inhibit-refuse"

# The lock's launcher dies: the hold ends and says why.
mkroot; sleeper_hold
kill "$(pgrep -f "systemd-inhibit .*--who=awake $id ")"
assert_ok "a lost lock ends the hold" wait_for 2 no_holds
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\tlock-lost')" "and the log names the reason"
kill "$p"

# A profile daemon that hangs costs seconds, not minutes, at the warn and at the limit.
closed_hold
touch "$T/pp-hang"
settemp 81000
wait_for 8 grep -qP '\twarn\t' "$log"
settemp 86000
assert_ok "a hung profile daemon delays the end of the hold by seconds only" wait_for 25 no_holds
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\theat')" "and the hold still ends on the heat"
assert_ok "and the log says the daemon did not answer" grep -qP '\tsample\tthe profile daemon did not answer\t' "$log"
assert_eq "$(cat "$T/suspend.log")" "suspend" "and the suspend is still asked for"
rm -f "$T/pp-hang"; kill "$p"

# --- findings of the design review that were in the built script ------------

# A lid that cannot be read is not an open lid: the panel stays off until it reads open.
mkroot; : > "$T/busctl.log"; sleeper_hold
setlid closed
wait_for 2 grep -qx 3 "$T/panel"
rm "$T/root/proc/acpi/button/lid/LID/state"
"$A" --release all >/dev/null
sleep 1
assert_eq "$(count 'PowerSaveMode i 0' "$T/busctl.log")" "0" "a hold that ends with an unreadable lid leaves the panel off"
setlid open
assert_ok "and the panel comes back once the lid reads open" wait_for 3 grep -qx 0 "$T/panel"
kill "$p"

mkroot; : > "$T/busctl.log"; sleeper_hold
setlid closed
wait_for 2 grep -qx 3 "$T/panel"
kill -9 "$id"
rm "$T/root/proc/acpi/button/lid/LID/state"
sleep 1.5
assert_eq "$(count 'PowerSaveMode i 0' "$T/busctl.log")" "0" "a guard that cannot read the lid leaves the panel off"
setlid open
assert_ok "and switches it on once the lid reads open" wait_for 3 grep -qx 0 "$T/panel"
kill "$p"

# A panel call that fails at the opening is tried again while the hold lives.
mkroot; : > "$T/busctl.log"; sleeper_hold
setlid closed
wait_for 2 grep -qx 3 "$T/panel"
touch "$T/bus-fail"
setlid open
wait_for 2 grep -qP '\tlid-open\t' "$log"
rm "$T/bus-fail"
assert_ok "a panel call that failed at the opening is tried again" wait_for 3 grep -qx 0 "$T/panel"
"$A" --release all >/dev/null; kill "$p"

# A hold that was replaced says so in its log.
mkroot
"$A" --for 30s >/dev/null; id=$(holds); log=$(logof "$id")
"$A" --for 30s >/dev/null
ends_with() { [ "$(tail -n 1 "$log" | cut -f2,3)" = "$(printf 'end\t%s' "$1")" ]; } # the log's last line is the end, with that reason
assert_ok "a replaced hold ends with that reason" wait_for 3 ends_with replaced
"$A" --release all >/dev/null

# At the opening the picture comes first: a slow profile daemon must not keep the panel dark.
closed_hold
settemp 81000; wait_for 2 grep -qx power-saver "$T/profile"
touch "$T/pp-slow"
setlid open
assert_ok "at the opening the panel comes on" wait_for 1 grep -qx 0 "$T/panel"
assert_eq "$(cat "$T/profile")" "power-saver" "before the profile daemon has answered"
assert_ok "and the profile follows" wait_for 3 grep -qx performance "$T/profile"
rm "$T/pp-slow"; "$A" --release all >/dev/null; kill "$p"

# Off is mode 3: a panel in any other mode under the closed lid is switched off again.
closed_hold
echo 1 > "$T/panel"
assert_ok "a panel in standby under the closed lid is switched off" wait_for 2 grep -qx 3 "$T/panel"
"$A" --release all >/dev/null; kill "$p"

# The closing is a sample of its own: the levels do not wait for the next one.
mkroot; setprofile performance; : > "$T/suspend.log"
AWAKE_SAMPLE_EVERY=80 sleeper_hold
settemp 86000; sleep 0.5; setlid closed
assert_ok "a limit is seen at the closing, not a sample interval later" wait_for 3 no_holds
kill "$p"

mkroot; sleeper_hold
rm "$T/root/proc/acpi/button/lid/LID/state"
assert_ok "a lid that cannot be read is logged" wait_for 2 grep -qP '\tsample\tthe lid cannot be read\t' "$log"
sleep 0.4
assert_eq "$(events 'sample\tthe lid cannot be read')" "1" "once"
"$A" --release all >/dev/null; kill "$p"

# --- the keyboard light -----------------------------------------------------

# Its level is logged and never set: under a lid that is really closed the
# firmware does not let the level change, so a call there does nothing, and
# one that lands as the lid opens darkens the keys in front of the owner.
mkroot; : > "$T/busctl.log"; sleeper_hold
setlid closed; wait_for 2 grep -qP '\tlid-closed\t' "$log"; sleep 0.5
setlid open; wait_for 2 grep -qP '\tlid-open\t' "$log"; sleep 0.3
assert_eq "$(count KbdBacklight "$T/busctl.log")" "0" "the keyboard light is never set, at the closing, under the lid or at the opening"
assert_eq "$(find "$T/run/awake" -name '*.kbd' | wc -l)" "0" "and no note of its level is written"
"$A" --release all >/dev/null; kill "$p"

# --- the report ------------------------------------------------------------

rm -rf "$T/state/awake"
assert_fail "a report without any log fails" "$A" --report
assert_contains "$("$A" --report 2>&1)" "no log" "and says that there is none"
mkdir -p "$T/state/awake"
row() { local IFS=$'\t'; printf '%s\n' "$*"; }
{
    row time event detail lid ac bat_pct bat_w load1 hottest SEN1 TCPU fan1_rpm fan2_rpm display gpu_power kbd_light profile
    row 2099-01-01T10:00:00 start time open 0 90 0.0 1.00 'SEN1 50.0' 50.0 60.0 2000 2000 0 suspended 2 performance
    row 2099-01-01T10:00:05 lid-closed '' closed 0 90 0.0 1.00 'SEN1 50.0' 50.0 60.0 2000 2000 0 suspended 2 performance
    row 2099-01-01T10:00:10 sample '' closed 0 90 10.0 2.00 'SEN1 60.0' 60.0 80.0 3000 3000 3 suspended 0 performance
    row 2099-01-01T10:00:20 sample '' closed 0 88 10.0 4.00 'SEN1 70.0' 70.0 100.0 4000 4000 3 suspended 0 balanced
    row 2099-01-01T10:00:30 sample '' closed 0 86 10.0 3.00 'SEN1 62.0' 62.0 90.0 4000 4000 3 suspended 0 balanced
    row 2099-01-01T10:00:35 lid-open '' open 0 86 10.0 3.00 'SEN1 62.0' 62.0 90.0 4000 4000 0 suspended 2 balanced
    row 2099-01-01T10:00:40 sample '' open 0 85 10.0 1.00 'SEN1 52.0' 52.0 70.0 2000 2000 0 suspended 2 performance
    row 2099-01-01T10:00:40 end time open 0 85 10.0 1.00 'SEN1 52.0' 52.0 70.0 2000 2000 0 suspended 2 performance
} > "$T/state/awake/2099-01-01-1000-1.tsv"
{
    row time event detail lid ac bat_pct bat_w load1 hottest SEN1 TCPU fan1_rpm fan2_rpm display gpu_power kbd_light profile
    row 2098-01-01T10:00:00 start time open 1 90 0.0 1.00 'SEN1 50.0' 50.0 60.0 2000 2000 0 suspended 2 performance
    row 2098-01-01T10:00:10 sample '' open 1 90 0.0 1.00 'SEN1 50.0' 50.0 60.0 2000 2000 0 suspended 2 performance
} > "$T/state/awake/2098-01-01-1000-2.tsv"
out=$("$A" --report)
assert_contains "$out" "hold 1: 2099-01-01 10:00:00 to 10:00:40, 40s, ended: time" "the report names the newest hold, its span and its end"
assert_contains "$out" "lid closed 75% (30s)" "the report gives the share of the time under a closed lid"
assert_contains "$out" "battery 90% to 85%" "and the charge at both ends"
assert_contains "$out" "board sensor  min 52  mean 61  max 70" "the report gives the board sensor's range"
assert_contains "$out" "CPU           min 70  mean 85  max 100" "and the CPU's"
assert_contains "$out" "load          min 1.00  mean 2.50  max 4.00" "and the load's"
assert_contains "$out" "balanced 50%" "the report gives the share of each profile"
assert_contains "$out" "10:00:05 lid-closed" "the report lists the events"
assert_contains "$out" "$T/state/awake/2099-01-01-1000-1.tsv" "and names the log"
{
    row time event detail lid ac bat_pct bat_w load1 hottest SEN1 TCPU fan1_rpm fan2_rpm display gpu_power kbd_light profile
    row 2099-01-01T10:00:00 start 'time; ladder off' open 0 90 0.0 1.00 'SEN1 50.0' 50.0 60.0 2000 2000 0 suspended 2 performance
    row 2099-01-01T10:00:10 sample '' closed 0 90 10.0 2.00 'SEN1 60.0' 60.0 80.0 3000 3000 3 suspended 0 performance
    row 2099-01-01T10:00:11 sample 'the panel call failed' closed 0 90 10.0 9.00 'SEN1 99.0' 99.0 99.0 9000 9000 0 suspended 2 balanced
    row 2099-01-01T10:00:20 sample '' closed 0 88 10.0 4.00 'SEN1 70.0' 70.0 100.0 4000 4000 3 suspended 0 performance
    row 2099-01-01T10:00:20 end time closed 0 88 10.0 4.00 'SEN1 70.0' 70.0 100.0 4000 4000 3 suspended 0 performance
} > "$T/state/awake/2099-01-02-100000-3.tsv"
out=$("$A" --report)
assert_contains "$out" "board sensor  min 60  mean 65  max 70" "a line that says something is not counted as a measurement"
assert_contains "$out" "10:00:11 sample the panel call failed" "and is listed with the events"
assert_contains "$out" "10:00:00 start time; ladder off" "the start line is listed with what it says"
{
    row time event detail lid ac bat_pct bat_w load1 hottest SEN1 TCPU fan1_rpm fan2_rpm display gpu_power kbd_light profile
    row 2099-01-03T10:00:00 start time open 0 90 0.0 1.00 'SEN1 50.0' 50.0 60.0 2000 2000 0 suspended 2 performance
    row 2099-01-03T10:00:02 lid-closed '' closed 0 90 0.0 1.00 'SEN1 50.0' 50.0 60.0 2000 2000 0 suspended 2 performance
    row 2099-01-03T10:00:03 end released closed 0 90 0.0 1.00 'SEN1 50.0' 50.0 60.0 2000 2000 0 suspended 2 performance
} > "$T/state/awake/2099-01-03-100000-4.tsv"
out=$("$A" --report)
assert_contains "$out" "10:00:02 lid-closed" "a hold without a sample still shows its events"
{
    row time event detail lid ac bat_pct bat_w load1 hottest SEN1 TCPU fan1_rpm fan2_rpm display gpu_power kbd_light profile
    row 2099-01-04T10:00:00 start time open 1 100 0.0 0.50 'SEN1 48.0' 48.0 49.0 3000 3000 0 suspended 2 performance
    row 2099-01-04T10:00:00 sample '' open 1 100 0.0 0.50 'SEN1 48.0' 48.0 49.0 3000 3000 0 suspended 2 performance
    row 2099-01-04T10:00:04 lid-closed '' closed 1 100 0.0 0.50 'SEN1 48.0' 48.0 49.0 3000 3000 0 suspended 2 performance
    row 2099-01-04T10:00:04 limit 'heat SEN1 86.0' closed 1 100 0.0 0.50 'SEN1 86.0' 86.0 99.0 5000 5000 3 suspended 0 performance
    row 2099-01-04T10:00:05 step 'power-saver: the limit' closed 1 100 0.0 0.50 'SEN1 86.0' 86.0 99.0 5000 5000 3 suspended 0 low-power
    row 2099-01-04T10:00:24 sample 'suspend asked: accepted' closed 1 100 0.0 0.50 'SEN1 86.0' 86.0 99.0 5000 5000 3 suspended 0 low-power
    row 2099-01-04T10:00:24 end heat closed 1 100 0.0 0.50 'SEN1 86.0' 86.0 99.0 5000 5000 3 suspended 0 low-power
} > "$T/state/awake/2099-01-04-100000-5.tsv"
out=$("$A" --report)
assert_contains "$out" "lid closed 83% (20s)" "the shares are of the time: a line holds until the next one, however far that is"
assert_contains "$out" "panel off 83%" "the panel's too"
assert_eq "$(printf '%s\n' "$out" | grep -c 'keyboard light')" "0" "the report says nothing of the keyboard light: under a closed lid its level is the one the firmware remembers"
assert_contains "$out" "performance 21% (5s), power-saver 79% (19s)" "and each profile's, from the line that names it"
assert_contains "$out" "board sensor  min 48  mean 67  max 86" "the limit's line is the sample that reached it, and counts as a measurement"
assert_contains "$out" "10:00:04 limit heat SEN1 86.0" "and is still listed with the events"
assert_contains "$("$A" --report all 2>&1)" "number" "a report asked for by a word is refused with the reason"
assert_contains "$("$A" --report 09 2>&1)" "no number 9" "a number with a leading zero is read as decimal"
rm "$T/state/awake/2099-01-02-100000-3.tsv" "$T/state/awake/2099-01-03-100000-4.tsv" "$T/state/awake/2099-01-04-100000-5.tsv"
out=$("$A" --report 2)
assert_contains "$out" "hold 2: 2098-01-01 10:00:00" "report 2 is the hold before the newest"
assert_contains "$out" "still running or cut off" "a log without an end says so"
assert_fail "a report further back than the logs fails" "$A" --report 3

"$A" --release all >/dev/null 2>&1
assert_eq "$(cat "$T/systemctl.log")" "" "systemctl was never called"

# Nothing of the run may outlive its stand-ins: a hold that is still up is
# swept away before the temporary folder goes.
mkroot; sleeper_hold; setlid closed; wait_for 2 grep -qx 3 "$T/panel"
assert_ok "precondition: a supervisor and its guard run" test "$(survivors | wc -l)" -ge 2
sweep; sleep 0.3
assert_eq "$(survivors | wc -l)" "0" "the sweep leaves nothing of the run behind"
finish
