#!/bin/sh
# Builds the probe, runs every case against Sanguine and the committed references, then the self-test.
# Offline once the real books are cached (see fetch.sh). Exit 1 on a regression against baseline.tsv,
# a broken check, a missing book, a probe crash or a self-test survivor.
# usage: bench/compat/run.sh [check.py options, such as --only ID or --write-baseline]
set -eu
cd "$(dirname "$0")/../.."
blood build compatprobe.main -o build/compatprobe >/dev/null
status=0
python3 -I bench/compat/check.py "$@" >/dev/null || status=1
sed -n '1,/^## Every check/p' build/compat/report.md
python3 -I bench/compat/tools/selftest.py || status=1
echo "report: build/compat/report.md, pages: build/compat/pages, side by side: build/compat/side"
exit $status
