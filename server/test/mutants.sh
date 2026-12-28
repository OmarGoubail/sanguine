#!/usr/bin/env bash
# Plants one known bug at a time in the sync code and checks that the two-device model test fails for each.
# The working tree is restored afterwards. Usage: test/mutants.sh
set -uo pipefail
cd "$(dirname "$0")/.."
cp sync.blood /tmp/sync.blood.orig
trap 'cp /tmp/sync.blood.orig sync.blood' EXIT

mutate() { # NAME PYTHON-REPLACEMENT-OLD PYTHON-REPLACEMENT-NEW
  cp /tmp/sync.blood.orig sync.blood
  python3 -I - "$2" "$3" <<'EOF'
import sys
old, new = sys.argv[1], sys.argv[2]
s = open("sync.blood").read()
assert s.count(old) == 1, old
open("sync.blood", "w").write(s.replace(old, new))
EOF
  if blood test -k "two devices" --seeds 0:16 >/tmp/mutant.log 2>&1; then
    echo "SURVIVED $1"; return 1
  fi
  echo "caught $1: $(grep -m1 -oE 'assertion_failed[^#]*|returned error [^ ]+|step_budget[^ ]*' /tmp/mutant.log)"
}

survived=0
mutate "stale edit overwrites" 'if base_revision == cur.revision { return true }' 'if base_revision <= cur.revision { return true }' || survived=1
mutate "retry applies twice" 'if old.len() > 0 {' 'if old.len() > 1000000 {' || survived=1
mutate "pull skips a change" 'WHERE revision > ? ORDER BY revision LIMIT ?' 'WHERE revision > ? + 1 ORDER BY revision LIMIT ?' || survived=1
mutate "write commits before the response" '    let save: Vec<bsqlite.OwnedVal> = [txt(operation_id), txt(request), int(result.revision)]' '    let _ = db.exec("COMMIT")?
    let _ = db.exec("BEGIN IMMEDIATE")?
    let save: Vec<bsqlite.OwnedVal> = [txt(operation_id), txt(request), int(result.revision)]' || survived=1
mutate "delete ignores a newer edit" 'if action == "delete" { return base.data == cur.data }' 'if action == "delete" { return true }' || survived=1
exit $survived
