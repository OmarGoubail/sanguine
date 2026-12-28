#!/usr/bin/env bash
# Copies bloodbuzz's shaping library from a fixed upstream commit into this package and applies patches/.
# Run it again to show that the copy is unchanged: `git diff --exit-code pkg/bloodbuzz` stays clean.
# BLOODBUZZ_REPO may name a local clone that has the commit.
set -euo pipefail

COMMIT=bf2143180f71536411a51d145e4830d004233c14
REPO="${BLOODBUZZ_REPO:-https://github.com/jpowersdev/bloodbuzz}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

git init -q "$TMP/bb"
git -C "$TMP/bb" fetch -q --depth 1 "$REPO" "$COMMIT"
git -C "$TMP/bb" checkout -q --detach FETCH_HEAD
test "$(git -C "$TMP/bb" rev-parse HEAD)" = "$COMMIT"

rm -rf "$HERE/src"
mkdir -p "$HERE/src"
# The command line program and the WebAssembly exports need host access, so they stay out.
for f in "$TMP"/bb/src/*.blood; do
    case "$(basename "$f")" in cli.blood|wasm.blood) continue ;; esac
    cp "$f" "$HERE/src/"
done
cp "$TMP/bb/LICENSE" "$HERE/LICENSE"
# Our changes, each a patch that opens with what it fixes.
for p in "$HERE"/patches/*.patch; do patch -s -p1 -d "$HERE" < "$p"; done
(cd "$HERE" && sha256sum LICENSE src/*.blood) > "$HERE/SHA256SUMS"
