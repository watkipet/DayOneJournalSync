#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p .build/installer
pack="$PWD/.build/installer/converters.json"
/usr/bin/python3 - Sources/JournalSync/Formats "$pack" <<'PY'
import json
import sys
from pathlib import Path

source, target = map(Path, sys.argv[1:])
files = {path.name: path.read_text() for path in source.iterdir() if path.suffix in (".xsl", ".xsd", ".json")}
target.write_text(json.dumps(files, sort_keys=True, separators=(",", ":")), encoding="utf-8")
PY
/usr/bin/shasum -a 256 "$pack"
