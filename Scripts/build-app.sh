#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
version="${JOURNALSYNC_APP_VERSION:-0.2.0}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'JOURNALSYNC_APP_VERSION must contain three numeric components.\n' >&2
    exit 2
fi

signing_identity="${JOURNALSYNC_APP_SIGN_IDENTITY:-}"
signing_mode='configured identity'
if [[ -z "$signing_identity" ]]; then
    signing_identity='-'
    signing_mode='ad hoc'
    if [[ "${CI:-}" != true ]]; then
        if ! keychain_identities="$(/usr/bin/security find-identity -v -p codesigning)"; then
            printf 'Could not list Keychain signing identities. Set JOURNALSYNC_APP_SIGN_IDENTITY explicitly.\n' >&2
            exit 1
        fi
        development_identities="$(awk '/"Apple Development:/ {print $2}' <<< "$keychain_identities" | sort -u)"
        if [[ "$development_identities" == *$'\n'* ]]; then
            printf 'Multiple Apple Development identities found. Set JOURNALSYNC_APP_SIGN_IDENTITY to the fingerprint to use.\n' >&2
            exit 2
        elif [[ -n "$development_identities" ]]; then
            signing_identity="$development_identities"
            signing_mode='Apple Development'
        else
            printf 'No Apple Development identity found in Keychain. Ad hoc signatures can require a new Accessibility grant after rebuilding.\n' >&2
        fi
    fi
elif [[ "$signing_identity" == '-' ]]; then
    signing_mode='ad hoc'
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
printf 'Signing Journal Sync with %s.\n' "$signing_mode" >&2
/usr/bin/codesign --force --sign "$signing_identity" "$app"
if [[ "${JOURNALSYNC_RELEASE_BUILD:-}" == 1 && "$signing_identity" != '-' ]]; then
    signing_details="$(/usr/bin/codesign --display --verbose=2 "$app" 2>&1)"
    if [[ "$signing_details" != *$'\nAuthority=Developer ID Application: '* ]]; then
        printf 'Direct distribution requires a Developer ID Application signature.\n' >&2
        exit 2
    fi
fi
archive="DayOneJournalSync-$(uname -m).zip"
/usr/bin/ditto -c -k --keepParent "$app" "$stage/$archive"
mv -f "$stage/$archive" "$output/$archive"
printf '%s\n' "$output/$archive"
