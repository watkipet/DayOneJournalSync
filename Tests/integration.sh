#!/bin/bash
set -euo pipefail

binary="${1:?Pass the built journal-sync executable}"
state="$(mktemp -d)"
fixtures="$(mktemp -d)"
trap 'rm -rf "$state" "$fixtures"' EXIT
sync() { "$binary" --root "$state" "$@"; }
xpath() { /usr/bin/xmllint --xpath "$1" "$2"; }
assert() {
    if [[ "$1" != "$2" ]]; then
        printf 'Expected %s, got %s\n' "$2" "$1" >&2
        exit 1
    fi
}

mkdir -p "$fixtures/day-one/photos" "$fixtures/apple-journal/Entries" "$fixtures/apple-journal/Resources"
cat > "$state/master.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<database version="1"><archives/><entries/><watch platform="day-one" fingerprint="0000000000000000000000000000000000000000000000000000000000000000"/></database>
XML
cat > "$fixtures/day-one/Journal.json" <<'JSON'
{"entries": [
  {"uuid":"day-1","title":"Trail","text":"First draft & map","creationDate":"2025-11-03T08:00:00Z","modifiedDate":"2025-11-05T09:00:00Z","starred":true,"tags":["hike"]},
  {"uuid":"day-2","title":"Garden","text":"Unpaired","creationDate":"2025-11-01T08:00:00Z","modifiedDate":"2025-11-05T09:00:00Z"}
]}
JSON
printf '%s' "photo content" > "$fixtures/day-one/photos/photo.jpg"
cat > "$fixtures/apple-journal/Entries/2025-11-03.html" <<'HTML'
<!doctype html>
<html><head><meta charset="utf-8"><title>Apple Journal Export</title></head>
<body><div class="pageHeader">Monday, November 3, 2025</div><div class="title">Trail</div><div class="bodyText"><p>Apple draft &amp; map</p><p>Another line</p></div></body></html>
HTML
printf '%s' '{"location":"Forest"}' > "$fixtures/apple-journal/Resources/resource.json"
sync compatibility
sync import-pair "$fixtures/day-one" "$fixtures/apple-journal"

master="$state/master.xml"
assert "$(xpath 'count(/database/entries/entry)' "$master")" 3
assert "$(xpath 'count(/database/archives/archive/file)' "$master")" 4
assert "$(xpath 'count(/database/watch)' "$master")" 0
assert "$(xpath 'string(//record[@platform="apple-journal"]/@date)' "$master")" 2025-11-03
assert "$(xpath 'string(//record[@platform="apple-journal"]/body)' "$master")" $'Apple draft & map\nAnother line'
assert "$(xpath 'string(//record[@id="day-1"]/bookmark)' "$master")" true
cmp "$fixtures/apple-journal/Resources/resource.json" "$state/blobs/$(xpath 'string(//file[@path="Resources/resource.json"]/@sha256)' "$master")"
cp "$master" "$fixtures/checkpoint.xml"
sync import-pair "$fixtures/day-one" "$fixtures/apple-journal"
cmp "$master" "$fixtures/checkpoint.xml"
printf 'RESULT PASS exports archive resources and replay unchanged\n'

pair="$fixtures/paired-store"
/usr/bin/ditto -c -k --keepParent "$fixtures/day-one" "$fixtures/Day One.zip"
/usr/bin/ditto -c -k --keepParent "$fixtures/apple-journal" "$fixtures/Apple Journal.zip"
if "$binary" --root "$pair" import-pair "$fixtures/Day One.zip" "$fixtures/missing-apple.zip"; then
    printf 'Expected the incomplete export pair to fail.\n' >&2
    exit 1
fi
[[ ! -e "$pair/master.xml" ]]
"$binary" --root "$pair" import-pair "$fixtures/Day One.zip" "$fixtures/Apple Journal.zip"
assert "$(xpath 'count(/database/entries/entry/record)' "$pair/master.xml")" 3
printf 'RESULT PASS export ZIP pairs import together after both snapshots validate\n'

sync proposals apple-journal > "$fixtures/proposals.xml"
create=$(xpath 'string(//entry[title="Garden"]/@syncID)' "$fixtures/proposals.xml")
sync apple-create-input "$create" > "$fixtures/shortcut.json"
assert "$(plutil -extract message raw "$fixtures/shortcut.json")" Unpaired
sync link day-1 export:2025-11-03.html
assert "$(xpath 'count(//entry[@conflict="true"])' "$master")" 1

cat > "$fixtures/apple.xml" <<'XML'
<appleJournal>
  <entry id="export:2025-11-03.html" date="2025-11-03" modified="2025-11-06T09:00:00.125Z">
    <title>Trail</title><message>Apple update</message><bookmarked>true</bookmarked>
    <native format="test">Apple-only details</native>
  </entry>
</appleJournal>
XML
sync ingest apple-journal "$fixtures/apple.xml"
sync proposals day-one > "$fixtures/proposals.xml"
assert "$(xpath 'string(//entry[@id="day-1"]/text)' "$fixtures/proposals.xml")" 'Apple update'
assert "$(xpath 'string-length(//entry[@id="day-1"]/@expectedRevision)' "$fixtures/proposals.xml")" 64
assert "$(xpath 'count(//entry/native)' "$fixtures/proposals.xml")" 0
assert "$(xpath 'count(//record/native)' "$master")" 3

cat > "$fixtures/dayone.xml" <<'XML'
<dayOne>
  <entry id="day-1" date="2025-11-03T08:00:00Z" modified="2025-11-06T11:00:00.500+01:00">
    <title>Trail</title><text>Day One update</text><starred>true</starred>
  </entry>
</dayOne>
XML
sync ingest day-one "$fixtures/dayone.xml"
sync proposals apple-journal > "$fixtures/proposals.xml"
assert "$(xpath 'string(//entry[@id="export:2025-11-03.html"]/message)' "$fixtures/proposals.xml")" 'Day One update'
assert "$(xpath 'count(//record[@id="day-2"])' "$master")" 1
printf 'RESULT PASS two-way timestamp proposals and no deletion on omission\n'
id=$(xpath 'string(//entry[record/@id="day-1"]/@id)' "$master")
if sync apple-create-input "$id"; then
    printf 'A linked Apple entry must not be treated as a new entry.\n' >&2
    exit 1
fi

sync ingest day-one "$fixtures/dayone.xml"
assert "$(xpath 'count(//record)' "$master")" 3
cp "$master" "$fixtures/checkpoint.xml"
printf '<dayOne><entry id="bad" modified="2025-11-07T08:00:00"><text>unsafe date</text></entry></dayOne>' > "$fixtures/bad.xml"
if sync ingest day-one "$fixtures/bad.xml"; then
    printf 'Expected a timezone-free edit timestamp to be rejected.\n' >&2
    exit 1
fi
cmp "$master" "$fixtures/checkpoint.xml"
printf 'RESULT PASS invalid edit timestamp leaves master unchanged\n'

# Establish a common base, then independently modify both copies.
cat > "$fixtures/base-day.xml" <<'XML'
<dayOne><entry id="common-day" modified="2025-12-01T00:00:00Z"><text>Base version</text></entry></dayOne>
XML
cat > "$fixtures/base-apple.xml" <<'XML'
<appleJournal><entry id="common-apple" modified="2025-12-01T00:00:00Z"><message>Base version</message></entry></appleJournal>
XML
sync ingest day-one "$fixtures/base-day.xml"
sync ingest apple-journal "$fixtures/base-apple.xml"
sync link common-day common-apple
common_id=$(xpath 'string(//entry[record/@id="common-day"]/@id)' "$master")
assert "$(xpath 'string(//entry[record/@id="common-day"]/base/body)' "$master")" 'Base version'
sed -i '' 's/12-01/12-04/g; s/Base version/Day One addition/g' "$fixtures/base-day.xml"
sync ingest day-one "$fixtures/base-day.xml"
sync proposals apple-journal > "$fixtures/proposals.xml"
assert "$(xpath 'string(//entry[@id="common-apple"]/message)' "$fixtures/proposals.xml")" 'Day One addition'
sed -i '' 's/12-01/12-05/g; s/Base version/Apple addition/g' "$fixtures/base-apple.xml"
sync ingest apple-journal "$fixtures/base-apple.xml"
assert "$(xpath 'string(//entry[record/@id="common-day"]/@conflict)' "$master")" true
sync proposals apple-journal > "$fixtures/proposals.xml"
assert "$(xpath 'count(//entry[@id="common-apple"])' "$fixtures/proposals.xml")" 0

sync review > "$fixtures/review.json"
python3 - "$fixtures/review.json" "$common_id" <<'PYTEST'
import json
import pathlib
import sys
review = json.loads(pathlib.Path(sys.argv[1]).read_text())
assert any(row["id"] == sys.argv[2] and row["kind"] == "conflict" for row in review["items"])
PYTEST

sync conflict "$common_id" > "$fixtures/conflict.json"
assert "$(plutil -extract base raw "$fixtures/conflict.json")" 'Base version'
assert "$(plutil -extract dayOne raw "$fixtures/conflict.json")" 'Day One addition'
assert "$(plutil -extract apple raw "$fixtures/conflict.json")" 'Apple addition'
revision="$(plutil -extract revision raw "$fixtures/conflict.json")"
sed -i '' 's/12-05/12-06/g; s/Apple addition/Apple replacement/g' "$fixtures/base-apple.xml"
sync ingest apple-journal "$fixtures/base-apple.xml"
printf 'Merged body
' > "$fixtures/merged.txt"
if sync merge-body "$common_id" "$revision" "$fixtures/merged.txt"; then
    printf 'Expected a stale merge to be rejected.
' >&2
    exit 1
fi
sync conflict "$common_id" > "$fixtures/conflict.json"
revision="$(plutil -extract revision raw "$fixtures/conflict.json")"
sync merge-body "$common_id" "$revision" "$fixtures/merged.txt"
sync proposals apple-journal > "$fixtures/proposals.xml"
assert "$(xpath 'string(//entry[@id="common-apple"]/message)' "$fixtures/proposals.xml")" 'Merged body'
sync proposals day-one > "$fixtures/proposals.xml"
assert "$(xpath 'string(//entry[@id="common-day"]/text)' "$fixtures/proposals.xml")" 'Merged body'

sed -i '' 's/12-04/12-07/g; s/Day One addition/Merged body/' "$fixtures/base-day.xml"
sed -i '' 's/12-06/12-08/g; s/Apple replacement/Merged body/' "$fixtures/base-apple.xml"
# Submit the exact staged text including its final newline.
sed -i '' 's/Merged body<\//Merged body\&#10;<\//' "$fixtures/base-day.xml" "$fixtures/base-apple.xml"
sync ingest day-one "$fixtures/base-day.xml"
sync ingest apple-journal "$fixtures/base-apple.xml"
assert "$(xpath 'count(//entry[record/@id="common-day"]/mergedBody)' "$master")" 0
assert "$(xpath 'string(//entry[record/@id="common-day"]/base/body)' "$master")" 'Merged body'
printf 'RESULT PASS concurrent edits preserve both versions and merge acknowledges both copies\n'

sed -i '' 's/"1796"/"0"/' "$state/converters/bundled-v1/manifest.json"
if sync compatibility; then
    printf 'Expected an unsupported build.\n' >&2
    exit 1
else
    assert "$?" 2
fi
if sync import-pair "$fixtures/Day One.zip" "$fixtures/Apple Journal.zip" 2>"$fixtures/warning.log"; then
    printf 'Expected the unsupported Day One export to be rejected.\n' >&2
    exit 1
fi
assert "$(grep -ci unsupported "$fixtures/warning.log")" 1
printf 'RESULT PASS unsupported app build pauses its export adapter\n'

pack="$(cd "$(dirname "$0")/.." && Scripts/build-converter-pack.sh)"
hash="${pack%% *}"
pack_path="${pack#*  }"
bad_hash="$(printf 'bad pack' | /usr/bin/shasum -a 256 | cut -d ' ' -f 1)"
if sync update-converters "$pack_path" "$bad_hash"; then
    printf 'Expected converter digest mismatch.\n' >&2
    exit 1
fi
assert "$(cat "$state/converters/active")" bundled-v1
sync update-converters "$pack_path" "$hash"
assert "$(cat "$state/converters/active")" "$hash"
sync compatibility
printf 'RESULT PASS converter pack integrity and activation\n'
printf 'Integration checks passed.\n'
