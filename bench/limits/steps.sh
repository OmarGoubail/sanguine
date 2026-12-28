#!/usr/bin/env bash
# Finds the lowest `max_steps` that a budgeted test wrapper passes with. Native tests have no step counter
# (`std.perf.steps()` is 0 outside the VM) but do trap on `max_steps`, so this bisects the budget itself.
#
# usage: bench/limits/steps.sh FILE FN TEST [HIGH]
#   FILE  the test file, such as pkg/sanguine/budget_tests.blood
#   FN    the wrapper; its `@budget(...)` line must be right above `priv fn FN(` and name `max_steps`
#   TEST  a test name filter (-k) that runs the wrapper and passes when the budget is high enough
#   HIGH  a budget that passes (default: the one in the file)
#
# It edits FILE while it runs and always puts it back. Run it with no control file in build/.
set -euo pipefail
file=$1 fn=$2 test=$3
backup=$(mktemp)
cp "$file" "$backup"
trap 'cp "$backup" "$file"; rm -f "$backup"' EXIT

line=$(grep -n "^priv fn $fn(" "$file" | cut -d: -f1)
[ -n "$line" ] || { echo "no priv fn $fn in $file" >&2; exit 2; }
at=$((line - 1))
sed -n "${at}p" "$file" | grep -q 'max_steps: [0-9]*' || { echo "line $at has no max_steps" >&2; exit 2; }
high=${4:-$(sed -n "${at}p" "$file" | grep -o 'max_steps: [0-9]*' | grep -o '[0-9]*')}

passes() {
    cp "$backup" "$file"
    sed -i "${at}s/max_steps: [0-9]*/max_steps: $1/" "$file"
    local out
    out=$(BLOOD_NO_VERDICT_CACHE=1 blood test "$file" -k "$test" 2>&1 || true)
    if grep -q 'passed=1 failed=0' <<<"$out"; then return 0; fi
    grep -q 'step_budget_exceeded' <<<"$out" || { echo "budget $1 failed without step_budget_exceeded:" >&2; echo "$out" | tail -20 >&2; exit 3; }
    return 1
}

passes "$high" || { echo "$fn fails even at $high" >&2; exit 3; }
low=0
while [ $((high - low)) -gt 1 ]; do
    mid=$(((low + high) / 2))
    if passes "$mid"; then high=$mid; else low=$mid; fi
done
echo "$fn: passes at max_steps $high, traps at $low"
