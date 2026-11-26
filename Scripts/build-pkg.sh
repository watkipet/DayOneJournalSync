#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
version="${JOURNALSYNC_PACKAGE_VERSION:-0.1.0}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'JOURNALSYNC_PACKAGE_VERSION must contain three numeric components.\n' >&2
    exit 2
fi
output_dir="$PWD/.build/installer"
mkdir -p "$output_dir"
stage="$(mktemp -d "$output_dir/stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/clang-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/.build/manifest-cache}"
swift build -c release -debug-info-format none "$@"
bin_dir="$(swift build -c release -debug-info-format none --show-bin-path "$@")"
prefix="$stage/usr/local"
app="$stage/Applications/Journal Sync.app"

mkdir -p "$prefix/bin" "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 0755 "$bin_dir/journal-sync" "$app/Contents/MacOS/journal-sync"
cp -R "$bin_dir/DayOneJournalSync_JournalSync.bundle" "$app/Contents/Resources/"
install -m 0644 Scripts/JournalSync-Info.plist "$app/Contents/Info.plist"
shortcut='Shortcuts/Journal Sync — Create Entry.shortcut'
if [[ -f "$shortcut" ]]; then
    install -m 0644 "$shortcut" "$app/Contents/Resources/"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
cat > "$prefix/bin/journal-sync" <<'WRAPPER'
#!/bin/sh
exec "/Applications/Journal Sync.app/Contents/MacOS/journal-sync" "$@"
WRAPPER
chmod 0755 "$prefix/bin/journal-sync"

package="$output_dir/DayOneJournalSync-$(uname -m).pkg"
/usr/bin/pkgbuild --root "$stage" --install-location / --ownership recommended \
    --scripts Scripts/pkg-hooks \
    --identifier com.dayonejournalsync.installer --version "$version" "$package"
printf '%s\n' "$package"
