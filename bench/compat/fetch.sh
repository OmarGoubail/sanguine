#!/bin/sh
# Downloads the real books that books.tsv pins into build/compat/books, and checks each one's sha256.
# The checks also look in $COMPAT_BOOKS (colon-separated).
# usage: bench/compat/fetch.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
dir="$here/../../build/compat/books"
mkdir -p "$dir"
grep -v '^#' "$here/books.tsv" | while IFS="$(printf '\t')" read -r name sha url license; do
    [ -n "$name" ] || continue
    out="$dir/$name"
    if [ ! -f "$out" ]; then curl -fsSL -o "$out.part" "$url" && mv "$out.part" "$out"; fi
    got=$(sha256sum "$out" | cut -c1-64)
    if [ "$got" = "$sha" ]; then echo "ok $name"; else echo "sha256 mismatch for $name: $got" >&2; exit 1; fi
done
