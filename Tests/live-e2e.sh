#!/bin/bash
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: Tests/live-e2e.sh --live /absolute/path/to/journal-sync /absolute/path/to/account-dayone DAY_ONE_TEST_JOURNAL_ID APPLE_TEST_SHORTCUT [DAY_ONE_PROFILE]
The Day One test journal must be empty. The Journal shortcut must create an entry from the JSON input described in the README.
The live test requires a macOS login session and prompts before making changes.
USAGE
}

if [[ "${1:-}" == "--help" ]]; then usage; exit 0; fi
if [[ "${1:-}" != "--live" || $# -lt 5 || $# -gt 6 ]]; then usage >&2; exit 2; fi
shift
binary="$1"
dayone="$2"
journal="$3"
shortcut="$4"
profile="${5:-}"
[[ "$binary" == /* && "$dayone" == /* && -x "$binary" && -x "$dayone" && "$journal" != -* ]]
[[ -t 0 ]] || { printf 'The live test needs an interactive Terminal.\n' >&2; exit 2; }

work="$(mktemp -d)"
state="$work/state"
runid=$(/usr/bin/uuidgen)
from_day="JournalSync E2E $runid DAY-ONE"
from_apple="JournalSync E2E $runid APPLE"
apple_needed=false
started=false
export DAYONE_TELEMETRY=0 DAYONE_NO_UPDATE_NOTIFIER=1
sync() { "$binary" --root "$state" "$@"; }
cli() {
    if [[ -n "$profile" ]]; then "$dayone" --profile "$profile" "$@"; else "$dayone" "$@"; fi
}
assert_ok() { [[ "$(/usr/bin/plutil -extract ok raw "$1")" == true ]]; }
list_day_one() { cli list entries --journal-id "$journal" --limit 5 > "$work/dayone.json" && assert_ok "$work/dayone.json"; }
day_ids() {
    /usr/bin/python3 - "$work/dayone.json" "$@" <<'PY'
import json
import sys
from pathlib import Path
data = json.loads(Path(sys.argv[1]).read_text())
assert data["ok"] and not data["has_more"]
for entry in data["items"]:
    body = entry.get("body")
    if isinstance(body, str) and any(marker in body.splitlines() for marker in sys.argv[2:]):
        print(entry["id"])
PY
}

cleanup_day_one() {
    local id live cleaned=0
    list_day_one || return 1
    day_ids "$from_day" "$from_apple" > "$work/dayone-test-ids" || return 1
    while IFS= read -r id; do
        [[ -n "$id" && "$id" != -* ]] || return 1
        live="$work/delete-check.json"
        cli entry read --journal-id "$journal" --entry-id "$id" > "$live" || return 1
        /usr/bin/python3 - "$live" "$id" "$journal" "$from_day" "$from_apple" <<'PY' || return 1
import json
import sys
from pathlib import Path
record = json.loads(Path(sys.argv[1]).read_text())
assert record["ok"] and record["entry_id"] == sys.argv[2] and record["journal_id"] == sys.argv[3]
assert any(marker in record["entry"]["body"].splitlines() for marker in sys.argv[4:])
PY
        cli entry delete --journal-id "$journal" --entry-id "$id" > "$work/deleted.json" || return 1
        assert_ok "$work/deleted.json" || return 1
        cleaned=$((cleaned + 1))
    done < "$work/dayone-test-ids"
    if (( cleaned > 0 )); then
        cli sync > "$work/cleanup-sync.json" || return 1
        assert_ok "$work/cleanup-sync.json" || return 1
    fi
    list_day_one && day_ids "$from_day" "$from_apple" > "$work/dayone-test-ids" && [[ ! -s "$work/dayone-test-ids" ]]
}

finish() {
    local result=$?
    trap - EXIT
    if $started && ! cleanup_day_one; then
        printf 'Day One cleanup could not be confirmed. Check the test journal for %s.\n' "$runid" >&2
        result=1
    fi
    if $apple_needed; then
        printf 'Check Apple Journal for these exact test entries and remove any that remain:\n%s\n%s\n' "$from_day" "$from_apple" >&2
        result=1
    fi
    rm -rf "$work"
    exit "$result"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sync settings apple-shortcut "$shortcut"
sync settings day-one-account-cli "$dayone"
sync settings day-one-account-journal "$journal"
if [[ -n "$profile" ]]; then sync settings day-one-account-profile "$profile"; fi
sync day-one-account-status
sync compatibility
printf 'Use a disposable journal in Apple Journal. This will create two marked test entries in each platform and clean them up. Type RUN to continue: '
IFS= read -r approve
[[ "$approve" == RUN ]] || exit 2
cli sync > "$work/boot-sync.json"
assert_ok "$work/boot-sync.json"
list_day_one
[[ "$(/usr/bin/plutil -extract count raw "$work/dayone.json")" == 0 ]] || {
    printf 'The selected Day One test journal must be empty.\n' >&2
    exit 1
}

started=true
printf '%s' "$from_day" | cli entry write --journal-id "$journal" --body-stdin > "$work/created.json"
assert_ok "$work/created.json"
day_id=$(/usr/bin/plutil -extract entry_id raw "$work/created.json")
sync sync
sync proposals apple-journal > "$work/proposals.xml"
master_id=$(/usr/bin/xmllint --xpath "string(//entry[message='$from_day']/@syncID)" "$work/proposals.xml")
[[ -n "$master_id" ]]
apple_needed=true
sync create-apple "$master_id"

printf '{"message":"%s","html":"<p>%s</p>","title":"","date":"%s","bookmarked":false}\n' \
    "$from_apple" "$from_apple" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" > "$work/apple-source.json"
if ! /usr/bin/shortcuts run "$shortcut" --input-path "$work/apple-source.json" 2>"$work/apple-source.stderr"; then
    if ! grep -Eq "Could(n't|n’t) communicate with a helper application" "$work/apple-source.stderr"; then
        cat "$work/apple-source.stderr" >&2
        exit 1
    fi
    printf 'Check Apple Journal. The export will verify whether the test entry was saved.\n'
fi
printf 'Export the Apple test journal as a folder. Enter its absolute path: '
IFS= read -r exported
mkdir -p "$work/apple/Entries"
/usr/bin/python3 - "$exported" "$work/apple/Entries" "$from_day" "$from_apple" <<'PY'
import shutil
import sys
from pathlib import Path
source, target = map(Path, sys.argv[1:3])
counts = {marker: 0 for marker in sys.argv[3:]}
for item in (source / "Entries").glob("*.html"):
    data = item.read_text(encoding="utf-8")
    matches = [marker for marker in counts if marker in data]
    if matches:
        shutil.copyfile(item, target / item.name)
        for marker in matches:
            counts[marker] += 1
assert all(count == 1 for count in counts.values()), "The Apple export must contain exactly one copy of each test entry."
PY
sync import-export apple-journal "$work/apple"
apple_id=$(/usr/bin/xmllint --xpath "string(//record[@platform='apple-journal'][body='$from_day']/@id)" "$state/master.xml")
[[ -n "$apple_id" ]]
sync link "$day_id" "$apple_id"

sync proposals day-one > "$work/proposals.xml"
master_id=$(/usr/bin/xmllint --xpath "string(//entry[text='$from_apple']/@syncID)" "$work/proposals.xml")
[[ -n "$master_id" ]]
sync create-day-one "$master_id"
sync sync
list_day_one
day_ids "$from_apple" > "$work/dayone-test-ids"
[[ $(wc -l < "$work/dayone-test-ids") -eq 1 ]]
printf 'Verified both directions. Starting live-data cleanup.\n'

for marker in "$from_day" "$from_apple"; do
    printf 'Press Return to try Accessibility cleanup for %s.\n' "$marker"
    IFS= read -r _
    if ! sync cleanup-apple-test-entry "$marker"; then
        printf 'In Journal, use More → Delete only on this entry: %s\n' "$marker"
    fi
    printf 'Confirm deletion in Journal if prompted, then press Return.\n'
    IFS= read -r _
done
printf 'Export the same Apple journal again after cleanup. Enter the fresh export folder: '
IFS= read -r clean_export
/usr/bin/python3 - "$exported" "$clean_export" "$runid" <<'PY'
import sys
from pathlib import Path
original, cleaned = map(Path, sys.argv[1:3])
assert original.resolve() != cleaned.resolve(), "Use a new export folder for cleanup verification."
assert (cleaned / "Entries").is_dir() or (cleaned / "index.html").is_file(), "Provide a fresh Journal export folder."
for entry in (cleaned / "Entries").glob("*.html"):
    assert sys.argv[3] not in entry.read_text(encoding="utf-8"), "A test entry is still in Apple Journal."
PY
apple_needed=false
cleanup_day_one
started=false
printf 'Live two-way creation and cleanup checks passed.\n'
