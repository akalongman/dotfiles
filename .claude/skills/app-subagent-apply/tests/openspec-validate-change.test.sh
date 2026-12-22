#!/usr/bin/env bash
# Tests for scripts/openspec-validate-change.
#
# Every case runs the script as a subprocess with a fake `openspec` first on
# PATH. The fake appends its arguments to a log, prints the file FAKE_OUT
# names and exits with FAKE_EXIT, so no case needs an OpenSpec install or a
# project. The result fixtures use the message texts OpenSpec 2.4.1 prints.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/../../../scripts/tests/assert.sh"
VC="$HERE/../scripts/openspec-validate-change"

ROOT="$(mktemp -d)"
trap 'rm -rf -- "$ROOT"' EXIT
mkdir -p "$ROOT/bin" "$ROOT/project"
cat > "$ROOT/bin/openspec" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
if [ -n "${FAKE_OUT:-}" ]; then cat "$FAKE_OUT"; fi
exit "${FAKE_EXIT:-0}"
EOF
chmod +x "$ROOT/bin/openspec"
PATH="$ROOT/bin:$PATH"
export PATH FAKE_LOG="$ROOT/log"
# Without the fake first on PATH the cases would run a real CLI.
[ "$(command -v openspec)" = "$ROOT/bin/openspec" ] || { echo "the fake openspec is not first on PATH" >&2; exit 1; }

TOO_LONG='Requirement text is very long (>500 characters). Move examples and edge cases into scenarios, or split it into separate requirements that each state one behavior.'

# result NAME VALID [LEVEL PATH MESSAGE]...: write a validation result of one
# change item to $ROOT/NAME.json.
result() {
    local name="$1" valid="$2" issues='[]'
    shift 2
    while [ $# -ge 3 ]; do
        issues=$(jq -c --arg l "$1" --arg p "$2" --arg m "$3" '. + [{level: $l, path: $p, message: $m}]' <<<"$issues")
        shift 3
    done
    jq -n --argjson valid "$valid" --argjson issues "$issues" \
        '{items: [{id: "demo", type: "change", valid: $valid, issues: $issues, durationMs: 1}], version: "1.0"}' > "$ROOT/$name.json"
}

# run NAME EXIT: run the script on the result NAME as the fake's output.
# Sets OUT (stdout and stderr together) and RC.
run() {
    : > "$FAKE_LOG"
    OUT=$(cd "$ROOT/project" && FAKE_OUT="$ROOT/$1.json" FAKE_EXIT="$2" bash "$VC" demo 2>&1)
    RC=$?
}

result valid true
run valid 0
assert_eq "$RC" 0 "a valid change passes"
assert_eq "$(cat "$FAKE_LOG")" "validate demo --type change --strict --json" "the change check runs strictly, as JSON"

result modified-only false \
    WARNING acl/spec.md "MODIFIED \"Missing authentication SHALL NOT confer authority\": $TOO_LONG" \
    WARNING billing/spec.md "MODIFIED \"Ledger rows SHALL be readable\": $TOO_LONG"
run modified-only 1
assert_eq "$RC" 0 "length warnings on MODIFIED requirements alone do not fail"
assert_contains "$OUT" "2 length warning" "the summary counts the warnings left out"
assert_contains "$OUT" "acl/spec.md: MODIFIED \"Missing authentication SHALL NOT confer authority\"" "each warning left out is listed for the follow-ups"

result quoted-title false \
    WARNING acl/spec.md "MODIFIED \"A \"quoted\" word: and a colon\": $TOO_LONG"
run quoted-title 1
assert_eq "$RC" 0 "a title holding quotes and a colon is still recognised"

result added-long false \
    WARNING acl/spec.md "MODIFIED \"Missing authentication SHALL NOT confer authority\": $TOO_LONG" \
    WARNING news/spec.md "ADDED \"News files\": $TOO_LONG"
run added-long 1
assert_eq "$RC" 1 "a long ADDED requirement fails"
assert_contains "$OUT" "WARNING news/spec.md: ADDED \"News files\"" "the issue that fails is printed"

result modified-other false \
    WARNING acl/spec.md "MODIFIED \"Missing authentication SHALL NOT confer authority\" is missing scenarios the main spec holds"
run modified-other 1
assert_eq "$RC" 1 "another warning on a MODIFIED requirement fails"

result error false \
    WARNING acl/spec.md "MODIFIED \"Missing authentication SHALL NOT confer authority\": $TOO_LONG" \
    ERROR file "Change must have at least one delta. No deltas found."
run error 1
assert_eq "$RC" 1 "an error fails beside a length warning that is left out"
assert_contains "$OUT" "ERROR file: Change must have at least one delta" "the error is printed"

result main-spec-wording false \
    WARNING "requirements[3]" "$TOO_LONG"
run main-spec-wording 1
assert_eq "$RC" 1 "a length warning without the MODIFIED prefix fails"

printf 'Error: no OpenSpec root found\n' > "$ROOT/not-json.json"
run not-json 1
assert_eq "$RC" 3 "a result that is not JSON is a tool failure"

result unexplained false
run unexplained 1
assert_eq "$RC" 3 "an invalid result with no issue is a tool failure"

: > "$FAKE_LOG"
OUT=$(bash "$VC" 2>&1); RC=$?
assert_eq "$RC" 2 "no argument is a usage error"
assert_eq "$(cat "$FAKE_LOG")" "" "a usage error runs no CLI"

: > "$FAKE_LOG"
mkdir -p "$ROOT/other"
: > "$ROOT/other/marker"
cat > "$ROOT/bin/openspec" <<'EOF'
#!/usr/bin/env bash
[ -e marker ] && printf 'in other\n' >> "$FAKE_LOG"
cat "$FAKE_OUT"
EOF
OUT=$(cd "$ROOT/project" && FAKE_OUT="$ROOT/valid.json" bash "$VC" demo "$ROOT/other" 2>&1); RC=$?
assert_eq "$RC" 0 "a root argument is accepted"
assert_eq "$(cat "$FAKE_LOG")" "in other" "the CLI runs in the root given"

finish
