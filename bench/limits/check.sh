#!/usr/bin/env bash
# Checks Sanguine's memory and work limits, and that each check can fail.
#
# usage: bench/limits/check.sh [budgets|bytes|calibrate]...   (default: budgets bytes)
#   budgets    the budget tests pass, and each control dies with its own trap
#   bytes      the render tool reads a whole book under a hard address-space limit and a resident ceiling
#   calibrate  prints the lowest address-space limit that the book passes with, and the resident peak
#
# env: AS_LIMIT_KIB (default 16384), RSS_LIMIT_KIB (default 10240), AS_CONTROL_KIB (default 8192)
# It changes no system setting: `prlimit` limits only the process it starts.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
fail=0
say() { printf '%-44s %s\n' "$1" "$2"; }
bad() { say "$1" "FAIL: $2"; fail=1; }

budgets() {
    local tests=pkg/sanguine/budget_tests.blood out
    rm -f build/budget-control
    out=$(BLOOD_NO_VERDICT_CACHE=1 blood test "$tests" 2>&1 || true)
    if grep -q 'passed=3 failed=0' <<<"$out"; then say "budget tests" "pass"; else bad "budget tests" "$(tail -5 <<<"$out")"; fi
    local control want
    for pair in layout-heap:heap_budget_exceeded turn-heap:heap_budget_exceeded turn-copy:buffer_copy_budget_exceeded \
        layout-steps:step_budget_exceeded turn-steps:step_budget_exceeded; do
        control=${pair%%:*} want=${pair#*:}
        echo "$control" >build/budget-control
        out=$(BLOOD_NO_VERDICT_CACHE=1 blood test "$tests" -k "stay inside their budgets" 2>&1 || true)
        rm -f build/budget-control
        local got
        got=$(grep -o 'blood trap: [a-z_]* in [^ ]*' <<<"$out" | head -1 || true)
        if grep -q "blood trap: $want" <<<"$out"; then say "control $control" "trapped: ${got#blood trap: }"; else bad "control $control" "wanted $want, got ${got:-no trap}"; fi
    done
}

render_ready() {
    say "memory profile" "render.main --opt s"
    blood build render.main --opt s -o build/render-compact >/dev/null
    python3 -I bench/limits/make_epub.py build/limits.epub
}

# Runs the render tool on one thread, with the address-space limit in KiB given (0 for none) and the rest as its arguments.
render() {
    local as=$1
    shift
    if [ "$as" -gt 0 ]; then
        BLOOD_THREADS=1 prlimit --as=$((as * 1024)) ./build/render-compact "$@" 2>&1
    else
        BLOOD_THREADS=1 ./build/render-compact "$@" 2>&1
    fi
}

book() { render "$1" build/limits.epub assets/fonts/Literata 1236 1648 44 96 -; }
peak() { sed -n 's/^peak \([0-9]*\) kB$/\1/p' <<<"$1" | tail -1; }

bytes() {
    render_ready
    local as=${AS_LIMIT_KIB:-16384} rss=${RSS_LIMIT_KIB:-10240} low=${AS_CONTROL_KIB:-8192} out code p
    out=$(book "$as") && code=0 || code=$?
    p=$(peak "$out")
    if [ "$code" = 0 ] && [ -n "$p" ]; then say "whole book under ${as} KiB address space" "pass"; else bad "whole book under ${as} KiB address space" "exit $code: $(grep -o 'blood trap: [a-z_]*' <<<"$out" | head -1)"; fi
    if [ -z "$p" ]; then bad "resident peak <= ${rss} KiB" "no peak: the run failed";
    elif [ "$p" -le "$rss" ]; then say "resident peak ${p} KiB <= ${rss} KiB" "pass"; else bad "resident peak ${p} KiB <= ${rss} KiB" "over"; fi
    # Controls: the same book in too little address space must die, and a page buffer of 16 MB must show in the peak.
    out=$(book "$low") && code=0 || code=$?
    if [ "$code" = 101 ] && grep -q 'arena_out_of_memory' <<<"$out"; then say "control: whole book under ${low} KiB" "trapped: arena_out_of_memory"; else bad "control: whole book under ${low} KiB" "exit $code, wanted 101 and arena_out_of_memory"; fi
    out=$(render 0 build/limits.epub assets/fonts/Literata 4000 4000 44 96 - first) && code=0 || code=$?
    p=$(peak "$out")
    if [ "$code" = 0 ] && [ -n "$p" ] && [ "$p" -gt "$rss" ]; then say "control: 4000x4000 page peaks over ${rss} KiB" "caught: ${p} KiB"; else bad "control: 4000x4000 page peaks over ${rss} KiB" "exit $code, peak ${p:-?} KiB"; fi
}

calibrate() {
    render_ready
    local low=1024 high=262144 mid out p
    book "$high" >/dev/null || { echo "the book fails even with $high KiB" >&2; exit 1; }
    while [ $((high - low)) -gt 64 ]; do
        mid=$(((low + high) / 2))
        if book "$mid" >/dev/null; then high=$mid; else low=$mid; fi
    done
    out=$(book 0)
    p=$(peak "$out")
    say "lowest address space that passes" "${high} KiB (fails at ${low} KiB)"
    say "resident peak (VmHWM)" "${p} KiB"
}

for part in "${@:-budgets bytes}"; do
    for p in $part; do "$p"; done
done
exit $fail
