#!/bin/bash
set -euo pipefail

binary="${1:?Pass the debug journal-sync executable}"
case "$binary" in
    /*) ;;
    *) binary="$PWD/$binary" ;;
esac
[[ -x "$binary" ]]
cd "$(dirname "$0")/.."
umask 077
results="$PWD/.build/test-results"
mkdir -p "$results"
fixtures="$(mktemp -d)"
trap 'rm -rf "$fixtures"' EXIT

fixture_app() {
    local app="$1" bundle="$2" version="$3" build="$4"
    mkdir -p "$fixtures/$app/Contents"
    cat > "$fixtures/$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
</dict>
</plist>
PLIST
}
fixture_app 'Day One.app' com.bloombuilt.dayone-mac 2026.24 1796
fixture_app 'Journal.app' com.apple.journal 2.0 49.120.2
export JOURNALSYNC_FIXTURE_APPS="$fixtures"

started="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
SECONDS=0
: > "$results/synthetic.txt"
{
    printf 'started_utc=%s\nexecutable=%s\narchitecture=%s\n' "$started" "$binary" "$(uname -m)"
    printf 'host_macos=%s\n' "$(sw_vers -productVersion)"
} > "$results/metadata.txt"

failed=0
for name in integration day-one-account; do
    log="$results/$name.log"
    if "Tests/$name.sh" "$binary" > "$log" 2>&1; then
        code=0
    else
        code=$?
        failed=1
        cat "$log" >&2
    fi
    sed -n 's/^RESULT //p' "$log" >> "$results/synthetic.txt"
    printf '%s_exit=%s\n' "$name" "$code" >> "$results/metadata.txt"
done
if ! diff -u Tests/Golden/synthetic.txt "$results/synthetic.txt"; then
    failed=1
fi
printf 'duration_seconds=%s\n' "$SECONDS" >> "$results/metadata.txt"
if [[ "$failed" == 0 ]]; then
    printf 'Synthetic outcomes match the golden report.\n'
fi
exit "$failed"
