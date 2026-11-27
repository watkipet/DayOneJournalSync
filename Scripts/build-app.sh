#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
version="${JOURNALSYNC_APP_VERSION:-0.2.0}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'JOURNALSYNC_APP_VERSION must contain three numeric components.\n' >&2
    exit 2
fi
output="$PWD/.build/distribution"
mkdir -p "$output"
stage="$(mktemp -d "$output/stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/clang-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/.build/manifest-cache}"
swift build -c release -debug-info-format none "$@"
bin="$(swift build -c release -debug-info-format none --show-bin-path "$@")"
app="$stage/Journal Sync.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 0755 "$bin/journal-sync" "$app/Contents/MacOS/journal-sync"
cp -R "$bin/DayOneJournalSync_JournalSync.bundle" "$app/Contents/Resources/"
install -m 0644 Scripts/JournalSync-Info.plist "$app/Contents/Info.plist"
shortcut='Shortcuts/Journal Sync — Create Entry.shortcut'
if [[ -f "$shortcut" ]]; then install -m 0644 "$shortcut" "$app/Contents/Resources/"; fi
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :JournalSyncDistribution string standalone" "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign "${JOURNALSYNC_APP_SIGN_IDENTITY:--}" "$app"
archive="DayOneJournalSync-$(uname -m).zip"
/usr/bin/ditto -c -k --keepParent "$app" "$stage/$archive"
mv -f "$stage/$archive" "$output/$archive"
printf '%s\n' "$output/$archive"
