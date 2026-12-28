#!/usr/bin/env bash
# Runs the built server against synthetic fixtures in a throwaway directory and checks the HTTP contract.
# Usage: test/e2e.sh [path/to/sanguine-server]
# Needs curl, jq, python3 and unzip. Nothing outside the temporary directory is read or written.
set -euo pipefail
BIN=$(realpath "${1:-build/sanguine-server}")
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
PID=""
cleanup() { [[ -n $PID ]] && kill "$PID" 2>/dev/null; wait 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

python3 -I "$HERE/make_fixtures.py" "$WORK/fixtures" >/dev/null 2>&1 || python3 -I "$HERE/make_fixtures.py" "$WORK/fixtures" >/dev/null
E="$WORK/fixtures/epubs"
export SANGUINE_DATA="$WORK/data"
export SANGUINE_TOKEN=$(head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40)
export READER_USER=reader
READER_PASSWORD=$(head -c 16 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
export READER_KEY=$(printf %s "$READER_PASSWORD" | md5sum | cut -c1-32)
export SANGUINE_PORT=$((20000 + RANDOM % 20000))
B="http://127.0.0.1:$SANGUINE_PORT"
AUTH=(-H "authorization: Bearer $SANGUINE_TOKEN")
KO=(-H "x-auth-user: $READER_USER" -H "x-auth-key: $READER_KEY")
PASS=0

start() {
  "$BIN" serve >>"$WORK/server.log" 2>&1 &
  PID=$!
  for _ in $(seq 50); do curl -sf "$B/healthz" >/dev/null 2>&1 && return; sleep 0.1; done
  cat "$WORK/server.log"; echo "server did not start"; exit 1
}
stop() { kill "$PID"; wait "$PID" 2>/dev/null || true; PID=""; }
check() { # NAME EXPECTED ACTUAL
  if [[ "$2" == "$3" ]]; then PASS=$((PASS + 1)); else echo "FAIL $1: expected [$2] got [$3]"; exit 1; fi
}
code() { curl -s -o "$WORK/body" -w '%{http_code}' "$@"; }
body() { cat "$WORK/body"; }
sha() { sha256sum "$1" | cut -c1-64; }

start

# Authentication
check "no token" 401 "$(code "$B/v1/books")"
check "wrong token" 401 "$(code -H 'authorization: Bearer nope' "$B/v1/books")"
check "error shape" 2001 "$(body | jq .code)"

# Import keeps the exact bytes, refuses non-EPUBs and recognises repeats
check "import" 200 "$(code "${AUTH[@]}" --data-binary @"$E/big-short.epub" -H 'content-type: application/epub+zip' "$B/v1/imports")"
check "import added" added "$(body | jq -r .status)"
BIG=$(body | jq .book.id)
check "import digest" "$(sha "$E/big-short.epub")" "$(body | jq -r .digest)"
check "import again" duplicate "$(curl -s "${AUTH[@]}" --data-binary @"$E/big-short.epub" "$B/v1/imports" | jq -r .status)"
check "not an EPUB" 422 "$(code "${AUTH[@]}" --data-binary @"$E/not-an-epub.epub" "$B/v1/imports")"
check "empty upload" 400 "$(code "${AUTH[@]}" -X POST "$B/v1/imports")"
for f in liars-poker random-walk selfish-gene strategy-of-conflict arabic two-authors untitled; do
  check "import $f" added "$(curl -s "${AUTH[@]}" --data-binary @"$E/$f.epub" "$B/v1/imports" | jq -r .status)"
done
check "import status" added "$(curl -s "${AUTH[@]}" "$B/v1/imports/$(sha "$E/random-walk.epub")" | jq -r .status)"
check "unknown import" 404 "$(code "${AUTH[@]}" "$B/v1/imports/$(printf '0%.0s' {1..64})")"
check "bad digest" 400 "$(code "${AUTH[@]}" "$B/v1/imports/xyz")"

# Listing and search
check "total" 8 "$(curl -s "${AUTH[@]}" "$B/v1/books" | jq .total)"
check "search author" 2 "$(curl -s "${AUTH[@]}" "$B/v1/books?q=lewis" | jq .total)"
check "search two words" '["The Big Short"]' "$(curl -s "${AUTH[@]}" "$B/v1/books?q=big+lewis" | jq -c '[.items[].title]')"
check "search identifier" 1 "$(curl -s "${AUTH[@]}" "$B/v1/books?q=9780393310351" | jq .total)"
check "search Arabic" 1 "$(curl -s "${AUTH[@]}" "$B/v1/books?q=%D8%A7%D9%84%D8%A7%D8%AE%D8%AA%D8%A8%D8%A7%D8%B1" | jq .total)"
check "search wildcard is literal" 0 "$(curl -s "${AUTH[@]}" "$B/v1/books?q=%25" | jq .total)"
check "title sort" '"Big Short, The"' "$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG" | jq .sort)"
check "paging" '[2,8]' "$(curl -s "${AUTH[@]}" "$B/v1/books?limit=2&offset=6" | jq -c '[(.items|length), .total]')"
check "bad limit" 400 "$(code "${AUTH[@]}" "$B/v1/books?limit=0")"
check "two authors" '["Avinash Dixit","Barry Nalebuff"]' "$(curl -s "${AUTH[@]}" "$B/v1/books?q=nalebuff" | jq -c '.items[0].authors')"
check "untitled fallback" Untitled "$(curl -s "${AUTH[@]}" "$B/v1/books?q=untitled" | jq -r '.items[0].title')"
check "unknown book" 404 "$(code "${AUTH[@]}" "$B/v1/books/999")"
check "bad book id" 400 "$(code "${AUTH[@]}" "$B/v1/books/abc")"

# Downloads and covers
curl -s "${AUTH[@]}" "$B/v1/books/$BIG/epub" -o "$WORK/dl.epub"
check "download is the original" "$(sha "$E/big-short.epub")" "$(sha "$WORK/dl.epub")"
curl -s "${AUTH[@]}" "$B/v1/books/$BIG/cover" -o "$WORK/cover.png"
unzip -p "$E/big-short.epub" OEBPS/images/cover.png >"$WORK/cover-original.png"
check "cover is the EPUB's picture" "$(sha "$WORK/cover-original.png")" "$(sha "$WORK/cover.png")"
NOCOVER=$(curl -s "${AUTH[@]}" "$B/v1/books?q=schelling" | jq .items[0].id)
check "no cover" 404 "$(code "${AUTH[@]}" "$B/v1/books/$NOCOVER/cover")"

# Edits need the current revision and keep history; the file never changes
check "edit" 200 "$(code "${AUTH[@]}" -X PATCH -d '{"revision":1,"title":"The Big Short: Inside the Doomsday Machine","series":"Lewis","seriesIndex":3}' "$B/v1/books/$BIG")"
check "edit applied" '["The Big Short: Inside the Doomsday Machine",2,3.0]' "$(body | jq -c '[.title,.revision,.seriesIndex]')"
check "stale edit" 409 "$(code "${AUTH[@]}" -X PATCH -d '{"revision":1,"title":"Lost update"}' "$B/v1/books/$BIG")"
check "empty title" 422 "$(code "${AUTH[@]}" -X PATCH -d '{"revision":2,"title":"  "}' "$B/v1/books/$BIG")"
check "unknown field" 422 "$(code "${AUTH[@]}" -X PATCH -d '{"revision":2,"rating":5}' "$B/v1/books/$BIG")"
check "bad identifier" 422 "$(code "${AUTH[@]}" -X PATCH -d '{"revision":2,"identifiers":["noscheme"]}' "$B/v1/books/$BIG")"
check "edit authors" 200 "$(code "${AUTH[@]}" -X PATCH -d '{"revision":2,"authors":["Michael M. Lewis"],"identifiers":["isbn:9780393072235","goodreads:1"]}' "$B/v1/books/$BIG")"
curl -s "${AUTH[@]}" "$B/v1/books/$BIG/epub" -o "$WORK/dl2.epub"
check "file unchanged by edits" "$(sha "$E/big-short.epub")" "$(sha "$WORK/dl2.epub")"
check "history" '["edit","edit","import"]' "$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG/history" | jq -c '[.[].action]')"
FIRST_EDIT=$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG/history" | jq '.[1].seq')
check "revert" 200 "$(code "${AUTH[@]}" -d "{\"seq\":$FIRST_EDIT,\"revision\":3}" "$B/v1/books/$BIG/revert")"
check "reverted" '["The Big Short","",["Michael Lewis"],4]' "$(body | jq -c '[.title,.series,.authors,.revision]')"
check "stale revert" 409 "$(code "${AUTH[@]}" -d "{\"seq\":$FIRST_EDIT,\"revision\":3}" "$B/v1/books/$BIG/revert")"

# Collections
check "create collection" 200 "$(code "${AUTH[@]}" -d '{"name":"Finance"}' "$B/v1/collections")"
FIN=$(body | jq .id)
check "duplicate name" 409 "$(code "${AUTH[@]}" -d '{"name":"finance"}' "$B/v1/collections")"
check "blank name" 422 "$(code "${AUTH[@]}" -d '{"name":" "}' "$B/v1/collections")"
LIAR=$(curl -s "${AUTH[@]}" "$B/v1/books?q=liar" | jq .items[0].id)
check "add book" 200 "$(code "${AUTH[@]}" -X PUT "$B/v1/collections/$FIN/books/$BIG")"
check "add twice" 200 "$(code "${AUTH[@]}" -X PUT "$B/v1/collections/$FIN/books/$BIG")"
check "add another" "[$BIG,$LIAR]" "$(curl -s "${AUTH[@]}" -X PUT "$B/v1/collections/$FIN/books/$LIAR" | jq -c .books)"
check "book lists collection" "[$FIN]" "$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG" | jq -c .collections)"
check "filter by collection" 2 "$(curl -s "${AUTH[@]}" "$B/v1/books?collection=$FIN" | jq .total)"
REV=$(curl -s "${AUTH[@]}" "$B/v1/collections" | jq ".[] | select(.id == $FIN) | .revision")
check "stale rename" 409 "$(code "${AUTH[@]}" -X PATCH -d '{"name":"Money","revision":1}' "$B/v1/collections/$FIN")"
check "rename" Money "$(curl -s "${AUTH[@]}" -X PATCH -d "{\"name\":\"Money\",\"revision\":$REV}" "$B/v1/collections/$FIN" | jq -r .name)"
check "remove book" "[$BIG]" "$(curl -s "${AUTH[@]}" -X DELETE "$B/v1/collections/$FIN/books/$LIAR" | jq -c .books)"
check "trash collection" true "$(curl -s "${AUTH[@]}" -X DELETE "$B/v1/collections/$FIN" | jq .trashed)"
check "trashed collection hidden" "[]" "$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG" | jq -c .collections)"
check "collection trash list" '["Money"]' "$(curl -s "${AUTH[@]}" "$B/v1/collections?trashed=1" | jq -c '[.[].name]')"
check "restore collection" "[$BIG]" "$(curl -s "${AUTH[@]}" -X POST "$B/v1/collections/$FIN/restore" | jq -c .books)"

# Trash and recovery
check "trash book" true "$(curl -s "${AUTH[@]}" -X DELETE "$B/v1/books/$BIG" | jq .trashed)"
check "trash hides" 7 "$(curl -s "${AUTH[@]}" "$B/v1/books" | jq .total)"
check "trash lists" "[$BIG]" "$(curl -s "${AUTH[@]}" "$B/v1/books?trashed=1" | jq -c '[.items[].id]')"
check "trashed book edit refused" 409 "$(code "${AUTH[@]}" -X PATCH -d '{"revision":5,"title":"x"}' "$B/v1/books/$BIG")"
check "reimport trashed is duplicate" '["duplicate",true]' "$(curl -s "${AUTH[@]}" --data-binary @"$E/big-short.epub" "$B/v1/imports" | jq -c '[.status,.book.trashed]')"
check "restore book" false "$(curl -s "${AUTH[@]}" -X POST "$B/v1/books/$BIG/restore" | jq .trashed)"
check "collections survive trash" "[$FIN]" "$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG" | jq -c .collections)"

# The change log carries edition records with tombstones for trashed books
check "edition changes" "true" "$(curl -s "${AUTH[@]}" "$B/v1/changes?limit=100" | jq '[.items[] | select(.kind == "edition")] | length > 8')"
check "edition tombstone" true "$(curl -s "${AUTH[@]}" "$B/v1/changes?limit=100" | jq '[.items[] | select(.kind == "edition" and .deleted)] | length == 1')"
check "unknown cursor" 410 "$(code "${AUTH[@]}" "$B/v1/changes?after=nope:1")"

# Restart keeps everything, and the integrity check passes
stop
check "check after use" true "$("$BIN" check | jq .ok)"
start
check "survives restart" 8 "$(curl -s "${AUTH[@]}" "$B/v1/books" | jq .total)"
check "second server refused" 2 "$( "$BIN" serve >/dev/null 2>&1; echo $? )"
check "import while serving refused" 2 "$( "$BIN" import "$E/arabic.epub" >/dev/null 2>&1; echo $? )"

# Calibre import reads a copy and leaves it unchanged; a second run adds nothing
if [[ -d "$WORK/fixtures/calibre-library" ]]; then
  cp -a "$WORK/fixtures/calibre-library" "$WORK/calibre-copy"
  before=$(cd "$WORK/calibre-copy" && find . -type f -exec sha256sum {} + | sort | sha256sum)
  report=$(SANGUINE_DATA="$WORK/from-calibre" "$BIN" import-calibre "$WORK/calibre-copy")
  check "calibre books" '[5,5,0,[]]' "$(jq -c '[.calibreBooks,.added,.existing,.skipped]' <<<"$report")"
  check "calibre tags and reading data" '[5,8,3,1,2]' "$(jq -c '[.collections,.memberships,.highlights,.bookmarks,.positions]' <<<"$report")"
  again=$(SANGUINE_DATA="$WORK/from-calibre" "$BIN" import-calibre "$WORK/calibre-copy")
  check "calibre rerun" '[0,5,0,0,0]' "$(jq -c '[.added,.existing,.highlights,.positions,.memberships]' <<<"$again")"
  check "calibre copy untouched" "$before" "$(cd "$WORK/calibre-copy" && find . -type f -exec sha256sum {} + | sort | sha256sum)"
  q() { sqlite3 "$WORK/from-calibre/library.db" "$1"; }
  check "calibre uuid kept" "$(sqlite3 "$WORK/calibre-copy/metadata.db" 'select uuid from books where id=1')" "$(q 'select uuid from books where calibre_id=1')"
  check "calibre description and identifiers" '<p>Edited in Calibre.</p>|["goodreads:123","isbn:9780393072235"]' "$(q 'select description, identifiers from books where calibre_id=1')"
  check "calibre series" 'Investing Classics|2.0' "$(q 'select series, series_index from books where calibre_id=3')"
  for id in 1 2 3 4 5; do
    path=$(sqlite3 "$WORK/calibre-copy/metadata.db" "select b.path || '/' || d.name || '.epub' from books b join data d on d.book=b.id where b.id=$id")
    check "calibre file $id kept exactly" "$(sha "$WORK/calibre-copy/$path")" "$(q "select epub from books where calibre_id=$id")"
  done
  check "calibre cover kept" "$(sha "$WORK/calibre-copy/Michael Lewis/The Big Short (1)/cover.jpg")" "$(q 'select cover from books where calibre_id=1')"
  check "calibre highlight" 'Housing bubble starts here|yellow' "$(q "select json_extract(data,'$.note'), json_extract(data,'$.color') from changes where kind='annotation' and json_extract(data,'$.locator.calibre.annotID')='hl-big-1'")"
  check "calibre progress" '0.42' "$(q "select json_extract(c.data,'$.chosen.percentage') from changes c join heads h on h.revision=c.revision join books b on b.progress_id=h.entity_id where b.calibre_id=1")"
  check "calibre check" true "$(SANGUINE_DATA="$WORK/from-calibre" "$BIN" check | jq .ok)"
fi

if [[ -n "${E2E_EXTRA:-}" ]]; then source "$E2E_EXTRA"; fi
echo "e2e: $PASS checks passed"
