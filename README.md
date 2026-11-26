# Day One Journal Sync

[![Build](https://github.com/watkipet/DayOneJournalSync/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/watkipet/DayOneJournalSync/actions/workflows/build.yml)
[![Tests](https://github.com/watkipet/DayOneJournalSync/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/watkipet/DayOneJournalSync/actions/workflows/test.yml)

A Swift macOS service that compares entries from Day One and Apple Journal, keeps an XML master, and stages changes in either direction. The background agent processes exports. The menu-bar companion lets you approve individual writes in the live apps and resolve conflicting text.

| App | Build recognized by the bundled converter | Input |
| --- | --- | --- |
| Day One | 2026.24 (1796) | Extracted Day One JSON export with optional media |
| Apple Journal | 2.0 (49.120.2) | Export folder containing `Entries/*.html` and optional resources |

These mappings were based on the installed bundles, the documented export workflows, and public format examples. The live app write paths need validation with disposable entries. See [storage research](docs/storage-formats.md).

## Install and configure

Build the local, unsigned package with Xcode or its command-line tools.

```sh
Scripts/build-pkg.sh
```

Open the generated `.pkg` in `.build/installer`, then open **Journal Sync** from Applications. Choose **Start at Login** to enable the background service and menu-bar companion. The package also installs an optional `journal-sync` command in `/usr/local/bin` for scripting and development.

The icon shows **!** when entries or compatibility issues need review. Notifications default to on. Review alerts are deduplicated and contain no journal text. One per-user login job runs the menu-bar companion and checks for changes at launch and every 60 seconds, including when the icon is hidden.

Earlier builds registered two jobs that macOS could display with the same name. During an upgrade, the installer stops the app and its loaded agents before replacing the executable. For active login sessions, it migrates previously loaded jobs to the single service. If the app was running on its own, the installer reopens it.

## Connect the Day One account

Choose **Connect Day One** in Journal Sync. The setup can download Automattic’s official account helper or use an installed copy. Enter your Day One email and password in the app, then select your journal by name. For an encrypted journal, enter the Day One encryption key when prompted. The official helper manages the login session and Keychain access. Approve any Keychain prompt from macOS in your login session. If the official helper reports using its local database instead of Keychain, Journal Sync stops that setup and explains how to retry. [Official helper and credential storage](https://github.com/Automattic/DayOne-Cli#profiles-credentials-and-local-data)

Users with an existing official helper session can reuse it. A login that requires an identity-provider flow unsupported by the official CLI must first be resolved through Day One's account tools. Journal Sync passes passwords and encryption keys over an in-memory input stream and saves the helper path, profile, and selected journal ID in its settings.

The bridge prefers a signed-in account adapter. It polls every five minutes and uses `user_edit_date` when available. For an approved write, it compares the current Day One body and edit timestamp with its observation before writing. The official helper can also push work already queued in that profile. The desktop export adapter remains available when the helper or login is unavailable. Account listings preserve JSON and attachment metadata. Submit an export with media to preserve original attachment files.

## Export and link entries

Export Day One as JSON and extract the ZIP. Export Apple Journal with **File → Export**, or use the menu bar’s **Open Journal Export** command. That optional command uses English menu labels through System Events and leaves the export destination for you to confirm. The calling process needs macOS Automation and Accessibility permission. For the packaged app, use **System Settings → Privacy & Security → Accessibility** and add `/Applications/Journal Sync.app`. macOS can also prompt the calling app to control System Events.

Choose **Import Day One Export** or **Import Apple Journal Export** in the menu to submit a completed export. To pair observations, use **Link Existing Entries** and select the existing copies by their displayed title and date. **Sync Now** refreshes the review menu.

**Sync Now** reports what each source returned and whether there are entries awaiting approval. **Last Sync** shows the last on-demand report, or the last background report if you haven’t run one. Journal Sync keeps up to 100 reports in `sync-history.json` in its private data folder. Reports include timestamps, source status, and counts. When the Mac app shows entries that the Day One account helper can’t read, import a Day One JSON export directly.

The same workflow is available from the developer CLI.

```sh
journal-sync import-export day-one "/path/to/extracted-day-one-export"
journal-sync import-export apple-journal "/path/to/AppleJournalEntries"
journal-sync sync
```

For recurring imports, place completed folders at `inbox/day-one` and `inbox/apple-journal` under `~/Library/Application Support/DayOneJournalSync`. Replace only completed snapshots. You can use `--root DIRECTORY` ahead of a command to put service data in another private directory.

Review native observation IDs and master IDs in `master.xml` or the proposal output. Pair existing copies before approving a creation. Apple HTML IDs use the provisional `export:filename.html` locator. Check Apple export filenames after date changes or changes to the set of entries on the same day. Those operations can change which entry a filename represents.

```sh
journal-sync link DAY_ONE_NATIVE_ID 'export:2025-12-01.html'
journal-sync proposals apple-journal
journal-sync proposals day-one
```

An existing destination in a proposal has an `id` and an `expectedRevision`. A proposal with only a `syncID` identifies a possible new entry. The bridge never interprets absence from a snapshot as a deletion.

## Review, apply, and merge

- Click the menu-bar icon to review a specific change. For an existing text entry, approve the change. When the account adapter is active, it handles supported Day One body writes by ID. For an Accessibility edit, open the intended entry for editing and select its entire body. The Accessibility helper checks the focused text area's full value and selection against the imported body before replacing it with plain text. Save in the journal app after reviewing the result. If the app doesn’t expose the required Accessibility attributes or the displayed body differs from the export, apply the proposal manually.
- Configure a destination with `journal-sync settings day-one-journal "Journal Name"` to approve new Day One entries through its bundled CLI. Follow the Shortcuts setup below for new Apple Journal entries. Both creation paths require explicit approval.
- After applying an edit, submit a fresh export so the service can confirm the result. After creating an entry, export it and link the two copies. If an attempted creation fails, check the target app before running `journal-sync reset-create PLATFORM MASTER_ID`.
- Open a conflict in the menu to see Day One, an editable draft, and Apple Journal. The draft starts with the last matching version when available. Use one copy, insert selections from either side, or type a merged body. **Stage Merge** records a draft in the master and creates proposals for the copies that need that text. It rejects the draft if either app's observation changed while the window was open.
- A conflict retains the latest version from each app and the last matching version. When both copies diverge from that version, both are held for review even if their timestamps differ. When only one copy changes, it becomes the proposed source. If there is no common version, distinct, verified edit timestamps decide. Divergent copies with missing or tied edit timestamps are held for review. An Apple HTML display date and a file's modification time do not establish the edit time.

For Terminal review, use `journal-sync review` to list pending actions, `journal-sync conflict MASTER_ID` to see the three texts and revision, `journal-sync merge-body MASTER_ID REVISION FILE` to stage UTF-8 text, or `journal-sync resolve MASTER_ID PLATFORM` to prefer a whole observation. Use `journal-sync apply-body PLATFORM MASTER_ID` to request the same interactive Accessibility edit as the menu.

### Apple Shortcuts

To enable approved creation in Apple Journal, choose **Set Up Apple Journal** in Journal Sync. Choose **Use Installed Shortcut** if you already have a compatible Shortcut in Apple Shortcuts. When the app includes a signed companion Shortcut, it also offers **Install Bundled Shortcut**. Export-only use can skip this step.

The [Journal Sync Shortcut source](Shortcuts/README.md) accepts a single JSON file. It passes the body, title, date, and bookmark to Apple Journal’s **Create Entry** action. The source builds locally. Apple’s signer on the development Mac refused the Journal action, so a signed companion file is pending. See the source guide for the manual Shortcuts editor route on a device where the action is available. [Apple’s Shortcuts sharing guide](https://support.apple.com/guide/shortcuts-mac/apdf01f8c054/mac)

## XML, archives, and converter updates

The private data directory holds `master.xml`, archived source files in content-addressed `blobs/`, and the active converter pack in `converters/`. The XML records both current observations, their common base, staged merge text, and file references for prior imports. Original exports preserve the features and media they include, including fields the counterpart cannot represent. The bridge projects text, title, date, and bookmark or star where available. The interactive body editor transfers plain text. Rich text, media, and other platform-specific features remain available in the archives. Journal data in the service directory is plain XML and exported files, separate from the apps’ protected storage.

[Formats](Sources/JournalSync/Formats) contains the manifest, master and platform XSDs, and XSLT layers. Swift decodes JSON or repairs HTML into XML. Version-selected stylesheets extract fields, and the remaining stylesheets map platform XML to and from the master representation. A reader with verified stable IDs and edit timestamps can use `journal-sync ingest PLATFORM FILE.xml`; the shipped Apple HTML reader provides neither.

To publish a converter-only update, add the tested app build and stylesheet to `manifest.json`, run `Scripts/build-converter-pack.sh`, and host the resulting JSON on HTTPS. Share its digest through a trusted release channel. The service checks the digest, validates the pack against its current master, and tests the mappings before activating it. New source encodings may require a new Swift decoder.

```sh
journal-sync update-converters 'https://example.org/releases/converters.json' TRUSTED_SHA256
```

A local pack file is also accepted. There is no default update server. An unknown installed build pauses that converter and reports the issue in the menu or in `agent.log`, with a Notification Center alert when enabled.

## Project documentation

- [Architecture and use cases](docs/architecture.md)
- [Converter update service specification](docs/converter-updates.md)
- [Storage research](docs/storage-formats.md)
- [Test plan](docs/test-plan.md)
- [Test report](docs/test-report.md)


## GitHub Actions

The build and synthetic test workflows run on pull requests and pushes to `main`. The test workflow uploads the golden comparison report and separate run metadata. A pushed `vMAJOR.MINOR.PATCH` tag runs the synthetic tests, builds Apple silicon and Intel installers, and creates a draft GitHub release with both packages and their SHA-256 checksums. The packages are unsigned for distribution. Publish the draft after reviewing it.
