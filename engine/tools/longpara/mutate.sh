#!/bin/sh
# Plants bugs in the long-paragraph code, one at a time in a scratch copy of the checkout, and fails unless
# pkg/sanguine/long_tests.blood fails on every one. About a minute.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

survived=0
try() {
    name=$1 file=$2 from=$3 to=$4
    rm -rf "$scratch/copy"
    mkdir "$scratch/copy"
    (cd "$root" && git ls-files -co --exclude-standard -z | xargs -0 cp --parents -t "$scratch/copy")
    grep -qF "$from" "$scratch/copy/$file" || { echo "mutant '$name': pattern not found"; exit 2; }
    from_re=$(printf '%s' "$from" | sed 's/[]\/$*.^[]/\\&/g')
    to_re=$(printf '%s' "$to" | sed 's/[\/&]/\\&/g')
    sed -i "s/$from_re/$to_re/" "$scratch/copy/$file"
    if (cd "$scratch/copy" && BLOOD_NO_VERDICT_CACHE=1 blood test pkg/sanguine/long_tests.blood >"$scratch/log" 2>&1); then
        echo "SURVIVED $name"
        survived=1
    elif grep -q 'failed=[1-9]' "$scratch/log"; then
        echo "caught   $name: $(grep -B1 '^  fail' "$scratch/log" | grep -o '^sanguine\.[^(]*' | head -1)"
    else
        cat "$scratch/log" >&2
        exit 2
    fi
}

try "a seam drops a byte" pkg/sanguine/pieces.blood "start = cut.at + cut.skip" "start = cut.at + cut.skip + 1"
try "a seam keeps its space" pkg/sanguine/pieces.blood "start = cut.at + cut.skip" "start = cut.at"
try "a seam takes a mark off its space" pkg/sanguine/pieces.blood "unicode.grapheme_end(text, p) == p + 1" "true"
try "a cut splits graphemes" pkg/sanguine/pieces.blood "q = unicode.grapheme_end(text, q)" "q = q + std.text.decode_char(text, q).len"
try "the reader indents a continued piece" pkg/sanguine/reader.blood "r.chapter.continues(i)" "false"
try "counting indents a continued piece" pkg/sanguine/count_job.blood "r.chapter.continues(i)" "false"
try "a seam line ends ragged" pkg/sanguine/lines.blood "let fills = para.seam.fills()" "let fills = false"
try "a seam keeps the widow rule" pkg/sanguine/pages.blood "take > 0 && !rows.joins" "take > 0"
try "a seam keeps the orphan rule" pkg/sanguine/pages.blood "left > 1 && !rows.cont" "left > 1"
exit $survived
