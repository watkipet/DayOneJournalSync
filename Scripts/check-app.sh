#!/bin/bash
set -euo pipefail

archive="${1:?Pass the path to the Journal Sync ZIP}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
/usr/bin/ditto -x -k "$archive" "$work"
app="$work/Journal Sync.app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :JournalSyncDistribution' "$app/Contents/Info.plist")" = standalone
"$app/Contents/MacOS/journal-sync" --root "$work/store" proposals apple-journal > "$work/proposals.xml"
test "$(/usr/bin/xmllint --xpath 'name(/*)' "$work/proposals.xml")" = appleJournal
test -r "$work/store/converters/bundled-v1/apple-journal-rich-body.xsl"
