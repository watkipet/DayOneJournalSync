#!/bin/bash
set -euo pipefail

package="${1:?Pass the path to the package to inspect}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
pkgutil --expand-full "$package" "$work/package"
for hook in preinstall postinstall; do
    test -x "$work/package/Scripts/$hook"
    /bin/bash -n "$work/package/Scripts/$hook"
done
/bin/bash -n "$work/package/Scripts/upgrade-common"
app="$work/package/Payload/Applications/Journal Sync.app"
codesign --verify --strict "$app"
plutil -lint "$app/Contents/Info.plist"
tools="$app/Contents/MacOS/journal-sync"
"$tools" --root "$work/service" proposals apple-journal > "$work/proposals.xml"
[[ "$(/usr/bin/xmllint --xpath 'name(/*)' "$work/proposals.xml")" == appleJournal ]]
test -r "$work/service/converters/bundled-v1/day-one-account-v1.xsl"
