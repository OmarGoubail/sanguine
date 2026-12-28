#!/bin/sh
# Plants bugs in pkg/sanguine/count.blood, one at a time in a scratch copy of the checkout, and
# fails unless the conformance test of tools/countcheck fails on every one.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

survived=0
try() {
    name=$1
    from=$2
    to=$3
    rm -rf "$scratch/copy"
    mkdir "$scratch/copy"
    (cd "$root" && git ls-files -co --exclude-standard -z | xargs -0 cp --parents -t "$scratch/copy")
    file="$scratch/copy/pkg/sanguine/count.blood"
    grep -qF "$from" "$file" || { echo "mutant '$name': pattern not found"; exit 2; }
    sed -i "s/$from/$to/" "$file"
    if (cd "$scratch/copy" && BLOOD_NO_VERDICT_CACHE=1 blood test tools/countcheck -k "real PageCount" >"$scratch/log" 2>&1); then
        echo "SURVIVED $name"
        survived=1
    elif grep -q "${4:-got violated .*conform\.}" "$scratch/log"; then
        echo "caught   $name"
    else
        cat "$scratch/log" >&2
        exit 2
    fi
}

try "stale finish accepted" "if !c.wanted(ticket) || c.known" "if c.known"
try "resize keeps the old count" "    c.known = false" ""
try "older tickets stay wanted" "ticket == c.latest" "ticket <= c.latest"
try "first finish wins" "if !c.wanted(ticket) || c.known" "if ticket == 0 || c.known"
try "duplicate finish" "if !c.wanted(ticket) || c.known" "if !c.wanted(ticket)" "duplicate finish accepted"
exit $survived
