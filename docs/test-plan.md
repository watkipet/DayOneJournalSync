# Test plan

The synthetic suites exercise the Swift app engine with isolated stores and fixture data. The live suite exercises real app creation and recoverable cleanup only when explicitly launched.

## Synthetic regression

```sh
swift test
Scripts/build-shortcut.sh --unsigned
swift build
Tests/run-synthetic.sh "$(swift build --show-bin-path)/journal-sync"
```

Run against a debug executable on macOS. The runner supplies fixture app metadata and a fake account CLI. Both suites create temporary data directories and require no app installations or account login.

| Area | Checks |
| --- | --- |
| Export and archive | Decode Day One JSON and Apple HTML, validate native data and media hashes, and replay without changing the master. |
| Two-way core | Link copies, generate both directions, compare trusted timestamps, and reject timestamps without offsets. |
| Conflict resolution | Keep both edited copies and the base, reject a stale merge, stage valid text in both directions and confirm the new base after both copies match. |
| Apple Journal creation | Check native Day One rich-text runs, Markdown fallback, separate titles, title precedence, formatting, and readback ambiguity. |
| Review state | Publish a conflict and verify it appears in the review window. |
| Converter management | Pause an unknown build, reject an invalid digest, and activate a valid converter pack. |
| Day One account | Page through entries, prefer the user-edit timestamp, apply a verified update by ID, create once, and fall back after sign-out. |

The runner writes stable outcomes to `.build/test-results/synthetic.txt` and compares them with the checked-in [golden report](../Tests/Golden/synthetic.txt). It fails on a test or comparison mismatch. On an intentional behavioral change, inspect the diff and update the golden file in the same change as the corresponding assertions. The runner never rewrites the golden file. Start time, duration, tool paths, and exit statuses go into `.build/test-results/metadata.txt`. Full process logs stay alongside it.

## On-demand live end-to-end

Prepare an empty Day One test journal, an official account CLI authenticated to that journal, and a Journal creation Shortcut using the [Apple Shortcuts setup guide](shortcuts.md). Use a disposable Apple Journal and grant the packaged app Accessibility permission for on-screen cleanup. Run the following from an interactive macOS login session.

```sh
Tests/live-e2e.sh --live /usr/local/bin/journal-sync /path/to/account/dayone DAY_ONE_TEST_JOURNAL_ID "Journal Sync — Create Entry"
```

1. Confirm the run. The suite generates a unique marker, checks the Day One test journal is empty and isolates the bridge state.
2. Create a Day One test entry. Observe an Apple proposal, approve its creation, and verify the result from an Apple export.
3. Create an Apple test entry, ingest its export, approve its Day One proposal, and verify its presence through the account CLI.
4. Remove only entries containing the exact test markers. The suite checks native IDs and text before deleting Day One entries. It tries the Apple entry’s attached Accessibility Delete action and leaves any native confirmation to the operator. Use the same entry’s More menu if Accessibility cannot safely target it.
5. Verify account cleanup and inspect a fresh Apple export for remaining test markers. The recoverable Apple copies can remain in Recently Deleted.

The suite reports whether creation and cleanup completed. Cancellation triggers best-effort Day One cleanup and prints the exact markers if Apple cleanup still needs attention.

## macOS session checks

Use disposable entries to verify **Read → Resolve → Write → Verify**. Step through with saved exports and confirm Write applies only the checked actions. Collect fresh exports in Verify and check that a missing copy remains unconfirmed and a confirmed copy shows the destination. Repeat with **Run All** and automated exports, checking that unresolved conflicts remain available for review. For a negative write check, select text from a different entry and confirm the helper refuses it.

For the app smoke check, expand the built ZIP, verify the app signature and property list, run the extracted CLI, and check it loads the embedded converters into an isolated root.


## GitHub Actions

The Build workflow runs the package smoke check. The Tests workflow runs the same synthetic comparison and uploads the report, metadata and logs. A release tag runs the Tests workflow before building and inspecting both distribution packages. The live suite stays outside hosted CI.
