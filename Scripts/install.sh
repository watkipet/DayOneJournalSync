#!/bin/bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
dry_run=false
if [[ "${1:-}" == --dry-run ]]; then dry_run=true; shift; fi
if [[ "$#" -gt 1 ]]; then
    printf 'Usage: Scripts/install.sh [--dry-run] [ZIP]\n' >&2
    exit 2
fi
archive="${1:-$repo/.build/distribution/DayOneJournalSync-$(uname -m).zip}"
applications='/Applications'
destination="$applications/Journal Sync.app"
work="$(mktemp -d)"
trap '/bin/rm -rf "$work"' EXIT

/usr/bin/ditto -x -k "$archive" "$work"
app="$work/Journal Sync.app"
is_standalone() {
    local plist="$1/Contents/Info.plist"
    [[ ! -L "$1" && -f "$plist" ]] &&
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null)" == com.dayonejournalsync.app ]] &&
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :JournalSyncDistribution' "$plist" 2>/dev/null)" == standalone ]]
}
if ! is_standalone "$app"; then
    printf 'The ZIP does not contain a standalone Journal Sync app.\n' >&2
    exit 1
fi
/usr/bin/codesign --verify --strict "$app"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
if [[ -e "$destination" || -L "$destination" ]] && ! is_standalone "$destination"; then
    printf 'Cannot replace the existing app. If it is the legacy package, run Scripts/uninstall-legacy.sh first.\n' >&2
    exit 1
fi
printf 'Install %s\n' "$destination"
if "$dry_run"; then
    printf 'Would reset Accessibility authorization for %s after installation.\n' "$bundle_id"
    exit 0
fi

if [[ -e "$destination" ]]; then
    if ! processes="$(/bin/ps -axww -o comm=)"; then
        printf 'Could not check whether Journal Sync is running.\n' >&2
        exit 1
    fi
    if /usr/bin/grep -Fxq "$destination/Contents/MacOS/journal-sync" <<< "$processes"; then
        printf 'Quit Journal Sync before installing the new version.\n' >&2
        exit 1
    fi
fi
needs_admin=false
if [[ ! -w "$applications" ]]; then
    /usr/bin/sudo -v
    needs_admin=true
fi
run_install() {
    if "$needs_admin"; then
        /usr/bin/sudo "$@"
    else
        "$@"
    fi
}
stage="$(run_install /usr/bin/mktemp -d "$applications/.journal-sync-install.XXXXXX")"

cleanup() {
    if [[ -e "$stage/previous.app" && ! -e "$destination" ]] &&
       ! run_install /bin/mv "$stage/previous.app" "$destination"; then
        printf 'The previous app is available at %s/previous.app\n' "$stage" >&2
    else
        run_install /bin/rm -rf "$stage"
    fi
    /bin/rm -rf "$work"
}
trap cleanup EXIT
run_install /usr/bin/ditto "$app" "$stage/Journal Sync.app"
if [[ -e "$destination" ]]; then
    run_install /bin/mv "$destination" "$stage/previous.app"
fi
run_install /bin/mv "$stage/Journal Sync.app" "$destination"
/usr/bin/tccutil reset Accessibility "$bundle_id"
printf 'Journal Sync Accessibility authorization was reset. Launch %s through Finder or `open -a`, then click Sync to request access and approve it in System Settings > Privacy & Security > Accessibility.\n' "$destination"
