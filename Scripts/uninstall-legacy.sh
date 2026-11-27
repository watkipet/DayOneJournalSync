#!/bin/bash
set -euo pipefail

usage() {
    printf '%s\n' 'Run as the user who installed Journal Sync. Use --dry-run to inspect or --yes to uninstall the legacy package.'
}
case "${1:-}" in
    --dry-run) dry=true ;;
    --yes) dry=false ;;
    *) usage; exit 2 ;;
esac
uid="$(id -u)"
[[ "$uid" != 0 ]] || { usage >&2; exit 2; }
app='/Applications/Journal Sync.app'
receipt='com.dayonejournalsync.installer'
wrapper='/usr/local/bin/journal-sync'
remove_app=false
remove_wrapper=false
forget=false
if [[ -f "$app/Contents/Info.plist" ]] &&
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)" == com.dayonejournalsync.app ]] &&
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :JournalSyncDistribution' "$app/Contents/Info.plist" 2>/dev/null || true)" != standalone ]]; then
    remove_app=true
fi
if [[ -f "$wrapper" && ! -L "$wrapper" ]] &&
    cmp -s "$wrapper" <(printf '%s\n' '#!/bin/sh' 'exec "/Applications/Journal Sync.app/Contents/MacOS/journal-sync" "$@"'); then
    remove_wrapper=true
fi
if /usr/sbin/pkgutil --pkg-info "$receipt" >/dev/null 2>&1; then forget=true; fi

printf '%s\n' 'Remove this user’s legacy Journal Sync login jobs.'
if "$remove_app"; then printf 'Remove %s\n' "$app"; fi
if "$remove_wrapper"; then printf 'Remove %s\n' "$wrapper"; fi
if "$forget"; then printf 'Forget receipt %s\n' "$receipt"; fi
printf '%s\n' 'Keep the journal database, settings, archives, and installed Shortcut.'
if "$dry"; then exit 0; fi

if "$remove_app" || "$remove_wrapper" || "$forget"; then /usr/bin/sudo -v; fi
for job in com.dayonejournalsync.menu com.dayonejournalsync.agent; do
    if /bin/launchctl print "gui/$uid/$job" >/dev/null 2>&1; then
        /bin/launchctl bootout "gui/$uid/$job"
    fi
    /bin/rm -f "$HOME/Library/LaunchAgents/$job.plist"
done
if "$remove_app"; then
    executable="$app/Contents/MacOS/journal-sync"
    listing="$(/bin/ps -axww -o uid=,pid=,comm=)"
    pids="$(printf '%s\n' "$listing" | /usr/bin/awk -v uid="$uid" -v exe="$executable" '
        $1 == uid {pid=$2; sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, ""); if ($0 == exe) print pid}
    ')"
    for pid in $pids; do
        running="$(/bin/ps -p "$pid" -ww -o comm=)" || continue
        [[ "$running" == "$executable" ]] && /bin/kill -TERM "$pid" || true
    done
    for pid in $pids; do
        for ((attempt=0; attempt<10; attempt++)); do
            /bin/kill -0 "$pid" 2>/dev/null || break
            /bin/sleep 1
        done
        if /bin/kill -0 "$pid" 2>/dev/null; then
            printf '%s\n' 'Journal Sync is still open. Quit it and retry the uninstall.' >&2
            exit 1
        fi
    done
    /usr/bin/sudo /bin/rm -rf "$app"
fi
if "$remove_wrapper"; then /usr/bin/sudo /bin/rm -f "$wrapper"; fi
if "$forget"; then /usr/bin/sudo /usr/sbin/pkgutil --forget "$receipt"; fi
