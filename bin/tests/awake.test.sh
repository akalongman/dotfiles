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
trap "kill $c 2>/dev/null" TERM
wait $c'
# The profile daemon, as far as awake meets it: the active profile is a file,
# every hold is a file, a set drops all holds, and the end of the last hold
# falls back to balanced, which is what the real daemon does when no profile
# was set through it since it started.
fake powerprofilesctl powerprofilesctl '
P='"$T"'/profile; D='"$T"'/profile-holds; H=$D/$$
mkdir -p "$D"
case $1 in
    get) cat "$P" ;;
    set) echo "$2" > "$P"; rm -f "$D"/* ;;
    list-holds) cat "$D"/* 2>/dev/null ;;
    launch)
        shift
        while [ $# -gt 0 ]; do
            case $1 in
                --profile) echo "$2" > "$P"; shift 2 ;;
                --reason) echo "Reason: $2" > "$H"; shift 2 ;;
                *) break ;;
            esac
        done
        trap "kill \$c 2>/dev/null" TERM
        "$@" & c=$!
        wait $c; wait $c
        if [ -e "$H" ]; then
            rm -f "$H"
            [ -n "$(ls "$D")" ] || echo balanced > "$P"
        fi
        ;;
esac'
# The compositor remembers the panel's power-save mode; logind reports a dock
# or an external display when the marker file exists.
fake busctl busctl '
case "$*" in
    *get-property*Docked*) if [ -e '"$T"'/docked ]; then echo "b true"; else echo "b false"; fi ;;
    *get-property*PowerSaveMode*) echo "i $(cat '"$T"'/panel 2>/dev/null || echo 0)" ;;
    *set-property*PowerSaveMode*) for a; do last=$a; done; echo "$last" > '"$T"'/panel ;;
esac'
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
    rm -rf "$r" "$T/docked"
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
}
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

for i in $(seq 10 31); do : > "$T/state/awake/2026-01-$i-0000-1.tsv"; done
"$A" --for 1s >/dev/null; wait_for 3 no_holds
assert_eq "$(find "$T/state/awake" -name '*.tsv' | wc -l)" "20" "the 20 newest logs are kept"
assert_nofile "$T/state/awake/2026-01-10-0000-1.tsv" "the oldest log is removed"

AWAKE_WATCH=0 "$A" --for 1s >/dev/null; id=$(holds)
assert_eq "$(logof "$id" | wc -l)" "0" "a bare lock writes no log"
wait_for 3 no_holds

# --- heat and battery levels, sounds, the profile and the notice ------------

export AWAKE_WARN_REPEAT=0.3
sleeper_hold() { # a hold with no cap on a process that outlives it: sets p, id, log
    sleep 30 & p=$!
    "$A" --pid "$p" --for 0 >/dev/null
    id=$(holds); log=$(logof "$id")
}
events() { grep -cP "\t$1\t" "$log"; }

mkroot; echo performance > "$T/profile"; sleeper_hold
settemp 70000
assert_ok "70 C logs a warn" wait_for 2 grep -qP '\twarn\tSEN1 70.0\t' "$log"
assert_ok "the warn level switches the profile" wait_for 2 grep -qx power-saver "$T/profile"
# shellcheck disable=SC2016  # $0 is the inner shell's argument
assert_ok "the warn sound repeats" wait_for 2 sh -c '[ "$(grep -c dialog-warning "$0")" -ge 2 ]' "$T/paplay.log"
assert_contains "$(cat "$T/powerprofilesctl.log")" "launch --profile power-saver" "the warn level takes the power-saver profile"
settemp 68000; sleep 0.5
assert_eq "$(events warn-clear)" "0" "68 C is inside the hysteresis"
settemp 66900
assert_ok "below 67 C the warn clears" wait_for 2 grep -qP '\twarn-clear\t' "$log"
sleep 0.2; n=$(count dialog-warning "$T/paplay.log"); sleep 0.8
assert_eq "$(count dialog-warning "$T/paplay.log")" "$n" "the sound stops after the clear"
settemp 70000
# shellcheck disable=SC2016
assert_ok "a second warn is logged" wait_for 2 sh -c '[ "$(grep -cP "\twarn\t" "$0")" -eq 2 ]' "$log"
settemp 75000
assert_ok "75 C ends the hold" wait_for 2 no_holds
assert_contains "$(tail -n 2 "$log")" "$(printf 'limit\theat SEN1 75.0')" "the limit is logged with its reason"
assert_eq "$(tail -n 1 "$log" | cut -f2,3)" "$(printf 'end\theat')" "the hold ends with the reason heat"
assert_eq "$(count alarm-clock-elapsed "$T/paplay.log")" "3" "the limit sound plays three times"
assert_contains "$(cat "$T/notify-send.log")" "75.0" "the notice names the peak"
assert_contains "$(cat "$T/notify-send.log")" "$log" "the notice names the log"
assert_ok "the target outlives the hold" kill -0 "$p"
assert_eq "$(count launch "$T/powerprofilesctl.log")" "1" "the profile is taken once per hold"
# shellcheck disable=SC2016
assert_ok "the lock and the profile holder end with the hold" wait_for 3 sh -c '! pgrep -f "^tail --pid=$0 " >/dev/null' "$id"
assert_eq "$(cat "$T/profile")" "performance" "the profile from before the hold is back, not the daemon's fallback"
kill "$p"

# The owner picks a profile during the hold: the daemon drops the hold, and awake leaves the choice alone.
mkroot; echo performance > "$T/profile"; sleeper_hold
settemp 70000
wait_for 2 grep -qx power-saver "$T/profile"
powerprofilesctl set balanced
"$A" --release all >/dev/null
assert_eq "$(cat "$T/profile")" "balanced" "a profile chosen during the hold is kept"
kill "$p"

mkroot; echo 0 > "$T/root/sys/class/power_supply/AC/online"; sleeper_hold
echo 10 > "$T/root/sys/class/power_supply/BAT0/capacity"
assert_ok "10% on battery ends the hold" wait_for 2 no_holds
assert_contains "$(tail -n 2 "$log")" "$(printf 'limit\tbattery 10')" "the battery limit is logged"
kill "$p"

mkroot; echo 5 > "$T/root/sys/class/power_supply/BAT0/capacity"; sleeper_hold
sleep 0.5
assert_eq "$(holds | wc -l)" "1" "5% on the charger does not end the hold"
"$A" --release all >/dev/null; kill "$p"

mkroot; settemp 25000
export AWAKE_WARN_C=30 AWAKE_LIMIT_C=35
sleeper_hold
settemp 36000
assert_ok "a limit from the variables ends the hold" wait_for 2 no_holds
assert_contains "$(tail -n 2 "$log")" "$(printf 'limit\theat SEN1 36.0')" "the variable limit is logged"
unset AWAKE_WARN_C AWAKE_LIMIT_C
kill "$p"

mkroot; rm -rf "$T/root/sys/class/thermal"; zone 0 SEN1 56000 critical 80000
echo 0 > "$T/root/sys/class/power_supply/AC/online"
sleeper_hold
assert_contains "$(sed -n 2p "$log" | cut -f3)" "heat levels off" "without a hot trip the start line says the heat levels are off"
settemp 79000; sleep 0.5
assert_eq "$(holds | wc -l)" "1" "without a hot trip heat does not end the hold"
echo 10 > "$T/root/sys/class/power_supply/BAT0/capacity"
assert_ok "the battery level still works without a hot trip" wait_for 2 no_holds
kill "$p"

mkroot; settemp 76000
n=$(count handle-lid-switch "$T/inhibit.log")
assert_fail "a hold is refused at the heat limit" "$A" --for 30s
assert_contains "$("$A" --for 30s 2>&1)" "heat SEN1 76.0" "the refusal names the sensor"
mkroot; echo 0 > "$T/root/sys/class/power_supply/AC/online"; echo 9 > "$T/root/sys/class/power_supply/BAT0/capacity"
assert_fail "a hold is refused under the battery floor" "$A" --for 30s
assert_contains "$("$A" --for 30s 2>&1)" "battery 9" "the refusal names the charge"
assert_eq "$(count handle-lid-switch "$T/inhibit.log")" "$n" "a refused hold takes no lock"
AWAKE_WATCH=0 "$A" --for 1s >/dev/null
assert_eq "$?" "0" "a bare lock has no levels and starts"
wait_for 3 no_holds

# --- the session lock and the screen ---------------------------------------

screen_calls() { grep -E 'set-property|ScreenSaver' "$T/busctl.log"; }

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
"$A" --release all >/dev/null
assert_contains "$(screen_calls | tail -n 1)" "PowerSaveMode i 0" "a hold that ends under a closed lid turns the panel on last"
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
assert_eq "$(cat "$T/panel")" "0" "the last hold to end switches the panel on"
kill "$p"

mkroot; echo performance > "$T/profile"; two_holds
settemp 70000
# shellcheck disable=SC2016
assert_ok "both holds take the profile" wait_for 3 sh -c '[ "$(ls "$0" | wc -l)" -eq 2 ]' "$T/profile-holds"
"$A" --release "$id1" >/dev/null
assert_eq "$(cat "$T/profile")" "power-saver" "the end of one hold leaves the other's power-saver in place"
assert_eq "$(find "$T/profile-holds" -type f | wc -l)" "1" "and leaves the other's hold with the daemon"
"$A" --release "$id2" >/dev/null
assert_eq "$(cat "$T/profile")" "performance" "the last hold to end puts the first profile back"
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

"$A" --release all >/dev/null 2>&1
finish
