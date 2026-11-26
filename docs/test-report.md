# Test report

| Check | Result | Evidence or remaining condition |
| --- | --- | --- |
| Swift debug and release builds | Passed | Executables built for Apple silicon. |
| Synthetic export and reconciliation suite | Passed | Both directions, archiving, replay, timestamp handling, concurrent edits, stale merge rejection, merge acknowledgement and converter updates were exercised. |
| Day One setup credential transport | Passed | A fake helper checked that password and key bytes arrive on stdin, a private pseudo-terminal is available for Keychain operations, and no credential files are created by the bridge. A real sign-in and Keychain dialog still need an interactive pilot. |
| Shortcut source and signing | Partially verified | The generated property list passed validation. Apple signed a Text-only control, then rejected the Journal workflow and a minimal Journal variant as unsupported. Signed import and entry creation are pending. |
| Synthetic Day One account suite | Passed | A fake official CLI was used for paging, edit-time precedence, body updates, creation, duplicate prevention and sign-out fallback. |
| Golden report comparison | Passed | Normalized outcomes matched the checked-in [golden report](../Tests/Golden/synthetic.txt). |
| Installer payload | Passed | Package expansion, signature verification, property-list validation and a CLI invocation from the extracted app all passed. The CLI loaded bundled converters. |
| Journal Accessibility surface | Passed | Created a disposable entry, found its entry-specific Delete action, confirmed the recoverable deletion, and checked that it left the active journal. This exercised Journal’s UI, independently of the packaged cleanup helper. |
| GitHub Actions | Local checks passed | Workflow YAML parsed locally. Hosted build, test and draft-release runs are pending repository publication. |
| Full live two-way suite | Pending | Requires the separate Day One account CLI signed in to a test journal and a working Apple Journal creation Shortcut. The bundled Day One CLI was present. The account CLI was absent from the searched paths, and Shortcuts could not contact its helper from the development shell. |
| Installed LaunchAgents and GUI | Pending | Registration, Notification Center delivery, menu-bar display, the three-pane layout and app body writes require a packaged run in the intended login session. The export script compiled, and the real export dialog still needs an invocation check. |

Per-run time, duration and diagnostics are kept in the generated metadata and logs. The checked-in report tracks stable verification status.
