#!/bin/bash
set -euo pipefail

if [[ -z "${JOURNALSYNC_APP_SIGN_IDENTITY:-}" ]]; then
    printf 'Set JOURNALSYNC_APP_SIGN_IDENTITY to a Developer ID Application identity, or to - for an ad hoc draft.\n' >&2
    exit 2
fi

export JOURNALSYNC_RELEASE_BUILD=1
exec "$(dirname "$0")/build-app.sh" "$@"
