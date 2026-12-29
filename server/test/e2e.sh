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
check "kosync wrong key" 401 "$(code -H "x-auth-user: $READER_USER" -H 'x-auth-key: 00000000000000000000000000000000' "$B/users/auth")"
check "kosync auth" 200 "$(code "${KO[@]}" "$B/users/auth")"
check "app token is not a reader key" 401 "$(code "${AUTH[@]}" "$B/users/auth")"
check "kosync registration closed" 403 "$(code "${KO[@]}" -X POST "$B/users/create")"

# Import keeps the exact bytes, refuses non-EPUBs and recognises repeats
check "import" 200 "$(code "${AUTH[@]}" --data-binary @"$E/big-short.epub" -H 'content-type: application/epub+zip' "$B/v1/imports")"
check "import added" added "$(body | jq -r .status)"
BIG=$(body | jq .book.id)
check "import digest" "$(sha "$E/big-short.epub")" "$(body | jq -r .digest)"
check "import again" duplicate "$(curl -s "${AUTH[@]}" --data-binary @"$E/big-short.epub" "$B/v1/imports" | jq -r .status)"
check "not an EPUB" 422 "$(code "${AUTH[@]}" --data-binary @"$E/not-an-epub.epub" "$B/v1/imports")"
head -c 1100000 /dev/zero | tr '\0' ' ' >"$WORK/big.json"
check "large JSON refused" 413 "$(code "${AUTH[@]}" -X POST --data-binary @"$WORK/big.json" "$B/v1/collections")"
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
check "edition tombstone" 1 "$(curl -s "${AUTH[@]}" "$B/v1/changes?limit=100" | jq '[.items[] | select(.kind == "edition" and .deleted)] | length')"
check "unknown cursor" 410 "$(code "${AUTH[@]}" "$B/v1/changes?after=nope:1")"

# KOSync: positions by KOReader's document ID; a push behind the chosen one stays an alternative
uuid() { cat /proc/sys/kernel/random/uuid; }
DOC=$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG" | jq -r .document)
ED=$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG" | jq -r .edition)
PROG=$(curl -s "${AUTH[@]}" "$B/v1/books/$BIG" | jq -r .progressID)
ko_put() { code "${KO[@]}" -X PUT -H 'content-type: application/json' -d "{\"document\":\"$1\",\"progress\":\"$2\",\"percentage\":$3,\"device\":\"$4\",\"device_id\":\"$4-id\"}" "$B/syncs/progress"; }
check "kosync empty" '{}' "$(curl -s "${KO[@]}" "$B/syncs/progress/$DOC")"
check "kosync put" 200 "$(ko_put "$DOC" "/body/DocFragment[2]/body/p[3]/text().0" 0.3 kobo)"
check "kosync get" '["/body/DocFragment[2]/body/p[3]/text().0",0.3,"kobo"]' "$(curl -s "${KO[@]}" "$B/syncs/progress/$DOC" | jq -c '[.progress,.percentage,.device]')"
check "kosync behind" 200 "$(ko_put "$DOC" "/body/DocFragment[1]/body/p[1]/text().0" 0.1 phone)"
check "kosync keeps furthest" 0.3 "$(curl -s "${KO[@]}" "$B/syncs/progress/$DOC" | jq .percentage)"
check "kosync ahead" 200 "$(ko_put "$DOC" "/body/DocFragment[4]/body/p[1]/text().0" 0.6 phone)"
check "kosync moves on" '[0.6,"phone"]' "$(curl -s "${KO[@]}" "$B/syncs/progress/$DOC" | jq -c '[.percentage,.device]')"
check "kosync bad body" 422 "$(code "${KO[@]}" -X PUT -d '{"document":"x"}' "$B/syncs/progress")"
check "kosync bad percentage" 422 "$(ko_put "$DOC" "/body/x" 1.5 phone)"
OTHER=0123456789abcdef0123456789abcdef
check "kosync unknown document waits" 200 "$(ko_put "$OTHER" "/body/DocFragment[3]/body/p[2]/text().0" 0.5 kobo)"
check "unknown document has no position" '{}' "$(curl -s "${KO[@]}" "$B/syncs/progress/$OTHER")"
check "unmatched listed" "[\"$OTHER\"]" "$(curl -s "${AUTH[@]}" "$B/v1/unmatched" | jq -c '[.[].document]')"
check "link document" 1 "$(curl -s "${AUTH[@]}" -X PUT "$B/v1/documents/$OTHER?book=$LIAR" | jq .replayed)"
check "linked position" 0.5 "$(curl -s "${KO[@]}" "$B/syncs/progress/$OTHER" | jq .percentage)"
check "relink same" 200 "$(code "${AUTH[@]}" -X PUT "$B/v1/documents/$OTHER?book=$LIAR")"
check "link elsewhere refused" 409 "$(code "${AUTH[@]}" -X PUT "$B/v1/documents/$OTHER?book=$BIG")"
check "own hash elsewhere refused" 409 "$(code "${AUTH[@]}" -X PUT "$B/v1/documents/$DOC?book=$LIAR")"
check "unmatched drained" '[]' "$(curl -s "${AUTH[@]}" "$B/v1/unmatched" | jq -c .)"

# Operations: idempotent receipts, revisions, field-level merges and preserved conflicts
op() { code "${AUTH[@]}" -H 'content-type: application/json' -d "$1" "$B/v1/operations"; }
A1=$(uuid); OP1=$(uuid)
OP1BODY="{\"operationID\":\"$OP1\",\"deviceID\":\"phone\",\"entityID\":\"$A1\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"quote\":\"bubble\",\"spine\":2,\"color\":\"yellow\"}}"
check "annotation" 200 "$(op "$OP1BODY")"
R1=$(body | jq .revision)
check "annotation confirmed" '["confirmed",false,"phone"]' "$(body | jq -c '[.status,.deleted,.device]')"
check "retry returns receipt" "$R1" "$(curl -s "${AUTH[@]}" -d "$OP1BODY" "$B/v1/operations" | jq .revision)"
check "reused operation ID" 409 "$(op "${OP1BODY/bubble/other}")"
check "note edit" 200 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"phone\",\"entityID\":\"$A1\",\"baseRevision\":$R1,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"note\":\"phone note\"}}")"
R2=$(body | jq .revision)
check "merged" '{"quote":"bubble","spine":2,"color":"yellow","note":"phone note"}' "$(body | jq -c .data)"
check "stale note edit is a conflict" '["needsReview",true]' "$(curl -s "${AUTH[@]}" -d "{\"operationID\":\"$(uuid)\",\"deviceID\":\"kobo\",\"entityID\":\"$A1\",\"baseRevision\":$R1,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"note\":\"kobo note\"}}" "$B/v1/operations" | jq -c '[.status,.conflictOnly]')"
check "stale colour edit merges" '["confirmed","red","phone note"]' "$(curl -s "${AUTH[@]}" -d "{\"operationID\":\"$(uuid)\",\"deviceID\":\"kobo\",\"entityID\":\"$A1\",\"baseRevision\":$R1,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"color\":\"red\"}}" "$B/v1/operations" | jq -c '[.status,.data.color,.data.note]')"
R3=$(curl -s "${AUTH[@]}" "$B/v1/changes?limit=100" | jq "[.items[] | select(.entityID == \"$A1\" and (.conflictOnly | not))] | last | .revision")
check "delete" true "$(curl -s "${AUTH[@]}" -d "{\"operationID\":\"$(uuid)\",\"deviceID\":\"phone\",\"entityID\":\"$A1\",\"baseRevision\":$R3,\"kind\":\"annotation\",\"action\":\"delete\",\"edition\":\"$ED\"}" "$B/v1/operations" | jq .deleted)"
check "edit after delete is a conflict" true "$(curl -s "${AUTH[@]}" -d "{\"operationID\":\"$(uuid)\",\"deviceID\":\"kobo\",\"entityID\":\"$A1\",\"baseRevision\":$R3,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"note\":\"late\"}}" "$B/v1/operations" | jq .conflictOnly)"
check "no edition" 422 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"upsert\",\"patch\":{\"quote\":\"q\",\"spine\":0}}")"
check "unknown edition" 409 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"nope\",\"patch\":{\"quote\":\"q\",\"spine\":0}}")"
check "bad colour" 422 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"quote\":\"q\",\"spine\":0,\"color\":\"pink\"}}")"
check "extra field" 422 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"quote\":\"q\",\"spine\":0},\"x\":1}")"
check "bad UUID" 422 "$(op "{\"operationID\":\"x\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"quote\":\"q\",\"spine\":0}}")"
check "delete of nothing" 409 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"delete\",\"edition\":\"$ED\"}")"
PREV=$(curl -s "${AUTH[@]}" "$B/v1/changes?limit=100" | jq "[.items[] | select(.entityID == \"$PROG\")] | last | .revision")
check "app progress may rewind" '["confirmed",0.05,0.6]' "$(curl -s "${AUTH[@]}" -d "{\"operationID\":\"$(uuid)\",\"deviceID\":\"phone\",\"entityID\":\"$PROG\",\"baseRevision\":$PREV,\"kind\":\"progress\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"percentage\":0.05,\"progress\":\"epubcfi(/6/4!/4/2:0)\"}}" "$B/v1/operations" | jq -c '[.status,.data.chosen.percentage,.data.furthest]')"
check "CFI choice hides from KOSync" '{}' "$(curl -s "${KO[@]}" "$B/syncs/progress/$DOC")"
# The offline device read further, but did not see the phone's deliberate rewind.
STALE=$(jq -cn --arg id "$(uuid)" --arg book "$ED" --arg entity "$PROG" --argjson base "$PREV" \
  '{operationID:$id,deviceID:"tablet",entityID:$entity,baseRevision:$base,kind:"progress",action:"upsert",edition:$book,patch:{percentage:0.9,progress:"epubcfi(/6/8!/4/2:0)"}}')
RECEIPT=$(curl -fsS "${AUTH[@]}" -d "$STALE" "$B/v1/operations")
check "late position is saved for review" '["needsReview",true,0.9]' "$(jq -c '[.status,.conflictOnly,.data.candidate.patch.percentage]' <<<"$RECEIPT")"
HEAD_REV=$(jq .data.currentRevision <<<"$RECEIPT")
RESOLVE=$(jq -c --arg id "$(uuid)" --argjson base "$HEAD_REV" '.operationID=$id | .baseRevision=$base | .patch={percentage:0.2,progress:"epubcfi(/6/6!/4/2:0)"}' <<<"$STALE")
check "review leaves confirmed revision and furthest intact" '["confirmed",0.2,0.6]' "$(curl -fsS "${AUTH[@]}" -d "$RESOLVE" "$B/v1/operations" | jq -c '[.status,.data.chosen.percentage,.data.furthest]')"
check "retry after resolution returns original conflict" "$RECEIPT" "$(curl -fsS "${AUTH[@]}" -d "$STALE" "$B/v1/operations")"
check "progress needs the edition's ID" 422 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"progress\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"percentage\":0.1,\"progress\":\"x\"}}")"
W=$(uuid)
check "vocabulary" confirmed "$(curl -s "${AUTH[@]}" -d "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$W\",\"baseRevision\":0,\"kind\":\"vocabulary\",\"action\":\"upsert\",\"patch\":{\"word\":\"tranche\",\"sourceLanguage\":\"en\",\"sentence\":\"A tranche of bonds.\",\"locator\":{\"spine\":2},\"definition\":\"a portion\"}}" "$B/v1/operations" | jq -r .status)"
REVIEW="{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"review\",\"action\":\"upsert\",\"patch\":{\"entryID\":\"$W\",\"time\":\"2026-12-28T10:00:00Z\",\"grade\":4}}"
check "review" 200 "$(op "$REVIEW")"
check "review of unknown word" 409 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"review\",\"action\":\"upsert\",\"patch\":{\"entryID\":\"$(uuid)\",\"time\":\"t\",\"grade\":4}}")"

# Paging returns every change once, in order
all=$(curl -s "${AUTH[@]}" "$B/v1/changes?limit=100" | jq -c '[.items[].revision]')
paged="[]"; cursor=""
while :; do
  page=$(curl -s "${AUTH[@]}" "$B/v1/changes?limit=3${cursor:+&after=$cursor}")
  paged=$(jq -c --argjson p "$paged" '$p + [.items[].revision]' <<<"$page")
  cursor=$(jq -r .cursor <<<"$page")
  [[ $(jq .more <<<"$page") == true ]] || break
done
check "paging covers the log" "$all" "$paged"
check "cursor past the end" 410 "$(code "${AUTH[@]}" "$B/v1/changes?after=${cursor%%:*}:999999")"
check "trashed edition refuses writes" 409 "$(curl -s -o /dev/null "${AUTH[@]}" -X DELETE "$B/v1/books/$BIG"; op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"quote\":\"q\",\"spine\":0}}")"
check "trashed document hidden from KOSync" '{}' "$(curl -s "${KO[@]}" "$B/syncs/progress/$DOC")"
curl -s -o /dev/null "${AUTH[@]}" -X POST "$B/v1/books/$BIG/restore"
check "restored edition accepts writes" 200 "$(op "{\"operationID\":\"$(uuid)\",\"deviceID\":\"p\",\"entityID\":\"$(uuid)\",\"baseRevision\":0,\"kind\":\"annotation\",\"action\":\"upsert\",\"edition\":\"$ED\",\"patch\":{\"quote\":\"q\",\"spine\":0}}")"

# Restart keeps everything, and the integrity check passes
stop
check "check after use" true "$("$BIN" check | jq .ok)"
start
check "survives restart" 8 "$(curl -s "${AUTH[@]}" "$B/v1/books" | jq .total)"
check "second server refused" 2 "$( "$BIN" serve >/dev/null 2>&1; echo $? )"
check "import while serving refused" 2 "$( "$BIN" import "$E/arabic.epub" >/dev/null 2>&1; echo $? )"

# Backup while serving, then a fresh restore served on another port
books_then=$(curl -s "${AUTH[@]}" "$B/v1/books?limit=500&order=added")
changes_then=$(curl -s "${AUTH[@]}" "$B/v1/changes?limit=100")
collections_then=$(curl -s "${AUTH[@]}" "$B/v1/collections")
check "online backup" '[true,[]]' "$("$BIN" backup "$WORK/backup" | jq -c '[.ok,.problems]')"
check "backup is owner-only" 700 "$(stat -c %a "$WORK/backup")"
check "backup refuses an existing directory" 1 "$("$BIN" backup "$WORK/backup" >/dev/null 2>&1; echo $?)"
curl -s -o /dev/null "${AUTH[@]}" -X PATCH -d '{"revision":1,"title":"After the backup"}' "$B/v1/books/$NOCOVER"
check "verify backup" true "$("$BIN" verify-backup "$WORK/backup" | jq .ok)"
check "restore" '[true,[]]' "$("$BIN" restore "$WORK/backup" "$WORK/restored" | jq -c '[.ok,.problems]')"
check "restored dir owner-only" 700 "$(stat -c %a "$WORK/restored")"
check "restore refuses an existing directory" 1 "$("$BIN" restore "$WORK/backup" "$WORK/restored" >/dev/null 2>&1; echo $?)"
for t in books collections memberships changes heads receipts history aliases unmatched blobs; do
  check "restored table $t" "$(sqlite3 "$WORK/restored/library.db" "select * from $t order by rowid" | sha256sum)" "$(sqlite3 "$WORK/backup/library.db" "select * from $t order by rowid" | sha256sum)"
done
check "restored metadata except cursor generation" \
  "$(sqlite3 "$WORK/backup/library.db" "select key,value from meta where key!='generation' order by 1")" \
  "$(sqlite3 "$WORK/restored/library.db" "select key,value from meta where key!='generation' order by 1")"
R_PORT=$((SANGUINE_PORT + 1))
SANGUINE_DATA="$WORK/restored" SANGUINE_PORT=$R_PORT "$BIN" serve >>"$WORK/restored.log" 2>&1 &
RPID=$!
for _ in $(seq 50); do curl -sf "http://127.0.0.1:$R_PORT/healthz" >/dev/null 2>&1 && break; sleep 0.1; done
RB="http://127.0.0.1:$R_PORT"
check "restored needs the token" 401 "$(code "$RB/v1/books")"
check "restored books as at backup" "$books_then" "$(curl -s "${AUTH[@]}" "$RB/v1/books?limit=500&order=added")"
changes_restored=$(curl -s "${AUTH[@]}" "$RB/v1/changes?limit=100")
check "restored change log as at backup" "$(jq -c '.cursor |= split(":")[1]' <<<"$changes_then")" "$(jq -c '.cursor |= split(":")[1]' <<<"$changes_restored")"
check "snapshot cursor invalid after restore" 410 "$(code "${AUTH[@]}" "$RB/v1/changes?after=$(jq -r .cursor <<<"$changes_then")")"
check "restored collections" "$collections_then" "$(curl -s "${AUTH[@]}" "$RB/v1/collections")"
curl -s "${AUTH[@]}" "$RB/v1/books/$BIG/epub" -o "$WORK/restored.epub"
check "restored EPUB is the original" "$(sha "$E/big-short.epub")" "$(sha "$WORK/restored.epub")"
check "restored KOSync" "$(curl -s "${KO[@]}" "$B/syncs/progress/$OTHER")" "$(curl -s "${KO[@]}" "$RB/syncs/progress/$OTHER")"
kill $RPID; wait $RPID 2>/dev/null || true
cp -a "$WORK/backup" "$WORK/tampered"
f=$(find "$WORK/tampered/blobs" -type f | head -1); printf X | dd of="$f" bs=1 seek=40 conv=notrunc 2>/dev/null
check "tampered file caught" false "$("$BIN" verify-backup "$WORK/tampered" | jq .ok)"
check "tampered restore refused" "1 no" "$("$BIN" restore "$WORK/tampered" "$WORK/r2" >/dev/null 2>&1; echo "$? $([[ -e $WORK/r2 ]] && echo yes || echo no)")"
cp -a "$WORK/backup" "$WORK/tampered2"
sqlite3 "$WORK/tampered2/library.db" "update changes set data=replace(data,'yellow','green') where kind='annotation'"
check "tampered row caught" false "$("$BIN" verify-backup "$WORK/tampered2" | jq .ok)"
chmod 755 "$WORK/restored"
check "open permissions reported" '"data directory is open to other users"' "$(SANGUINE_DATA="$WORK/restored" "$BIN" check | jq '.problems[0]')"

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
