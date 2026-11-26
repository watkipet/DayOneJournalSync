#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
output="$PWD/.build/shortcuts"
mkdir -p "$output"
unsigned="$output/Journal Sync — Create Entry.unsigned.shortcut"
/usr/bin/python3 Shortcuts/create-journal-entry.py "$unsigned"
/usr/bin/plutil -lint "$unsigned"

if [[ "${1:-}" == "--unsigned" ]]; then
    printf '%s\n' "$unsigned"
    exit 0
fi

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
name='Journal Sync — Create Entry.shortcut'
/usr/bin/shortcuts sign --mode anyone --input "$unsigned" --output "$scratch/$name"
test -s "$scratch/$name"
mv "$scratch/$name" "$output/$name"
printf '%s\n' "$output/$name"
