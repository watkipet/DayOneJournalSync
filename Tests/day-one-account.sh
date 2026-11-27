#!/bin/bash
set -euo pipefail

binary="${1:?Pass the built journal-sync executable}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export JOURNALSYNC_FAKE_DAYONE="$work/account.json"
sync() { "$binary" --root "$work/store" "$@"; }
xpath() { /usr/bin/xmllint --xpath "$1" "$2"; }

cat > "$work/dayone" <<'PY'
#!/usr/bin/python3
import json
import os
import sys
from pathlib import Path

path = Path(os.environ["JOURNALSYNC_FAKE_DAYONE"])
state = json.loads(path.read_text())
args = sys.argv[1:]
assert args[:2] == ["--profile", "test-profile"], args
args = args[2:]
if args == ["doctor"]:
    result = {"checks": [{"check": "session_encryption", "details": {"session": state["session"]}}]}
elif args == ["sync"]:
    result = {"ok": True}
elif args[:2] == ["list", "entries"]:
    assert args[2:4] == ["--journal-id", "mock-journal"]
    if "--cursor" in args:
        assert args[-1] == "next"
        result = {"ok": True, "items": [state["items"][1]], "has_more": False}
    else:
        result = {"ok": True, "items": [state["items"][0]], "has_more": True, "next_cursor": "next"}
elif args[:2] == ["entry", "read"]:
    assert args[2:4] == ["--journal-id", "mock-journal"]
    entry = next(entry for entry in state["items"] if entry["id"] == args[-1])
    result = {"ok": True, "entry": entry, "user_edit_date": entry["user_edit_date"]}
elif args[:2] == ["entry", "write"]:
    assert args[2:5] == ["--journal-id", "mock-journal", "--body-stdin"]
    body = sys.stdin.read()
    if "--entry-id" in args:
        entry = next(entry for entry in state["items"] if entry["id"] == args[-1])
        entry.update(body=body, user_edit_date="2025-12-11T00:00:00Z")
        state["updated"] = entry["id"]
    else:
        state["created"] = body
    path.write_text(json.dumps(state))
    result = {"ok": True, "outbox_id": "mock-op"}
elif args == ["outbox", "list"]:
    result = {"ok": True, "items": []}
else:
    raise AssertionError(args)
print(json.dumps(result))
PY
chmod +x "$work/dayone"
cat > "$JOURNALSYNC_FAKE_DAYONE" <<'JSON'
{"session":"present","items":[
  {"id":"account-entry","title":"Account fixture","date":1764547200000,"body":"Before","user_edit_date":"1764720000000","updated_at":"2025-12-20T00:00:00Z","tags":["archive"]},
  {"id":"second-page","body":"Other","user_edit_date":"2025-12-04T00:00:00Z"}
]}
JSON

sync settings day-one-account-cli "$work/dayone"
sync settings day-one-account-profile test-profile
sync settings day-one-account-journal mock-journal
sync day-one-account-status
sync pull-day-one-account
master="$work/store/master.xml"
[[ "$(xpath 'count(//record[@platform="day-one"])' "$master")" == 2 ]]
[[ "$(xpath 'string(//record[@id="account-entry"]/@modified)' "$master")" == 2025-12-03T00:00:00.000Z ]]
[[ "$(xpath 'string(//record[@id="account-entry"]/native/@format)' "$master")" == day-one-account-json ]]
printf 'RESULT PASS account pagination and user edit timestamp\n'
cat > "$work/apple.xml" <<'XML'
<appleJournal>
  <entry id="linked-apple" modified="2025-12-07T00:00:00Z"><title>Account fixture</title><message>After</message></entry>
  <entry id="new-apple"><message>New Apple entry</message></entry>
</appleJournal>
XML
sync ingest apple-journal "$work/apple.xml"
sync link account-entry linked-apple
linked="$(xpath 'string(//entry[record/@id="account-entry"]/@id)' "$master")"
sync apply-body day-one "$linked"
[[ "$(xpath 'string(//record[@id="account-entry"]/body)' "$master")" == After ]]
[[ "$(plutil -extract updated raw "$JOURNALSYNC_FAKE_DAYONE")" == account-entry ]]
printf 'RESULT PASS account update by ID with current body and stamp\n'
new="$(xpath 'string(//entry[record/@id="new-apple"]/@id)' "$master")"
sync create-day-one "$new"
[[ "$(plutil -extract created raw "$JOURNALSYNC_FAKE_DAYONE")" == 'New Apple entry' ]]
if sync create-day-one "$new"; then
    printf 'Expected a repeated creation to be rejected.\n' >&2
    exit 1
fi
sed -i '' 's/"present"/"missing"/' "$JOURNALSYNC_FAKE_DAYONE"
printf 'RESULT PASS account creation and duplicate retry guard\n'
if sync day-one-account-status; then
    printf 'Expected signed-out account detection.\n' >&2
    exit 1
fi
mkdir -p "$work/local-export"
printf '%s\n' '{"entries":[{"uuid":"local-fallback","text":"From the desktop export"}]}' > "$work/local-export/Journal.json"
sync import-export day-one "$work/local-export/Journal.json"
[[ "$(xpath 'string(//record[@id="local-fallback"]/body)' "$master")" == 'From the desktop export' ]]
printf 'RESULT PASS account sign-out falls back to desktop exports\n'
printf 'Account adapter checks passed.\n'
