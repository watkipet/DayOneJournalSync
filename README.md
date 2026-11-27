# Day One Journal Sync

[![Build](https://github.com/watkipet/DayOneJournalSync/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/watkipet/DayOneJournalSync/actions/workflows/build.yml)
[![Tests](https://github.com/watkipet/DayOneJournalSync/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/watkipet/DayOneJournalSync/actions/workflows/test.yml)

A Swift macOS app that reconciles Day One and Apple Journal exports against a local XML master. Start a sync session when you want to review and approve changes.

| App | Build recognized by the bundled converter | Input |
| --- | --- | --- |
| Day One | 2026.24 (1796) | Extracted Day One JSON export with optional media |
| Apple Journal | 2.0 (49.120.2) | Export folder containing `Entries/*.html` and optional resources |

These mappings were based on the installed bundles, the documented export workflows, and public format examples. The live app write paths need validation with disposable entries. See [storage research](docs/storage-formats.md).

## Install and configure

Run `Scripts/build-app.sh` to build the ZIP in `.build/distribution`, then run `Scripts/install.sh` to install **Journal Sync.app** into **Applications**. The script also accepts a path to a release ZIP. For local installs, the installer creates a stable, self-signed code-signing identity in the developer's login Keychain and signs the app with it. The certificate is deliberately not trusted and is for local code identity only; it is not suitable for distribution. Switching from an ad hoc build may require re-enabling Journal Sync in System Settings > Privacy & Security > Accessibility once. Later installs using the same identity preserve that authorization. To use another stable signing identity, set `JOURNALSYNC_APP_SIGN_IDENTITY` before running the installer. A dry run does not create a Keychain identity or change permissions. Apple explains how macOS uses designated requirements to track code identity in [TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements); a [recent macOS report](https://github.com/jonocodes/deckd/issues/194) documents stable local signing across upgrades.

If you installed a prior version from a package, run [the legacy uninstaller](Scripts/uninstall-legacy.sh) first. Pass `--dry-run` to see what it will remove, then `--yes` to remove the login jobs, old application, and command wrapper. The app uses your existing database, archives, settings, and installed Shortcut.

## Start a sync session

1. Open Journal Sync and click **Sync**. The app opens the Day One JSON export dialog followed by the Apple Journal export dialog. Grant Accessibility when macOS asks, then click **Sync** again.
2. Approve each app’s export. Use **Copy Export Folder Path** and paste the path into the save dialog with **Command–Shift–G** to let Journal Sync detect the saved export. If you save elsewhere, use **Choose Saved Export**. To work from two exports you already have, use **Choose Export Files** instead.
3. Review the results in the main window. Use **Link Existing Entries** to pair copies. Resolve conflicts in the three-pane editor and approve each write. Run another session to confirm the result from fresh exports.

Day One JSON and ZIP exports and Apple Journal folders and ZIP exports can be selected directly. The app reads from the desktop exports without a subscription or background login job.

## Review, apply, and merge

- Select a proposed change in the review window. For an existing text entry, approve the change. When the account adapter is active, it handles supported Day One body writes by ID. For an Accessibility edit, open the intended entry for editing and select its entire body. The Accessibility helper checks the focused text area's full value and selection against the imported body before replacing it with plain text. Save in the journal app after reviewing the result. If the app doesn’t expose the required Accessibility attributes or the displayed body differs from the export, apply the proposal manually.
- Choose the destination journal by name when approving a new entry in the Day One desktop app. Follow the Shortcuts setup below for new Apple Journal entries. Both creation paths require explicit approval.
- After applying an edit, run another sync with fresh exports so the app can confirm the result. After creating an entry, export it and link the two copies. If an attempted creation fails, check the target app before running `journal-sync reset-create PLATFORM MASTER_ID`.
- Open a conflict in the review window to see Day One, an editable draft, and Apple Journal. The draft starts with the last matching version when available. Use one copy, insert selections from either side, or type a merged body. **Stage Merge** records a draft in the master and creates proposals for the copies that need that text. It rejects the draft if either app's observation changed while the window was open.
- A conflict retains the latest version from each app and the last matching version. When both copies diverge from that version, both are held for review even if their timestamps differ. When only one copy changes, it becomes the proposed source. If there is no common version, distinct, verified edit timestamps decide. Divergent copies with missing or tied edit timestamps are held for review. An Apple HTML display date and a file's modification time do not establish the edit time.

For Terminal review, use `journal-sync review` to list pending actions, `journal-sync conflict MASTER_ID` to see the three texts and revision, `journal-sync merge-body MASTER_ID REVISION FILE` to stage UTF-8 text, or `journal-sync resolve MASTER_ID PLATFORM` to prefer a whole observation. Use `journal-sync apply-body PLATFORM MASTER_ID` to request the interactive Accessibility edit.

### Apple Shortcuts

To enable approved creation in Apple Journal, choose **Set Up Apple Journal** in Journal Sync. Choose **Use Installed Shortcut** if you already have a compatible Shortcut in Apple Shortcuts. When the app includes a signed companion Shortcut, it also offers **Install Bundled Shortcut**. Export-only use can skip this step.

Implementation, authoring, signing, testing, and troubleshooting details are in [the Apple Shortcuts guide](docs/shortcuts.md).

## XML, archives, and converter updates

The app's private data directory holds `master.xml`, archived source files in content-addressed `blobs/`, and the active converter pack in `converters/`. The XML records both current observations, their common base, staged merge text, and file references for prior imports. Original exports preserve the features and media they include, including fields the counterpart cannot represent. The bridge projects text, title, date, and bookmark or star where available. New Apple Journal entries can carry formatted text through the rich-text Shortcut. Formatting changes to existing Apple Journal entries require review because the interactive body editor transfers plain text. Original formatting, media, and other platform-specific data stay in the archives. Journal data is stored as plain XML and exported files, separate from the apps’ protected storage.

[Formats](Sources/JournalSync/Formats) contains the manifest, master and platform XSDs, and XSLT layers. Swift decodes JSON or repairs HTML into XML. Version-selected stylesheets extract fields, and the remaining stylesheets map platform XML to and from the master representation. A reader with verified stable IDs and edit timestamps can use `journal-sync ingest PLATFORM FILE.xml`; the shipped Apple HTML reader provides neither.

To publish a converter-only update, add the tested app build and stylesheet to `manifest.json`, run `Scripts/build-converter-pack.sh`, and host the resulting JSON on HTTPS. Share its digest through a trusted release channel. Journal Sync checks the digest, validates the pack against its current master, and tests the mappings before activating it. New source encodings may require a new Swift decoder.

```sh
journal-sync update-converters 'https://example.org/releases/converters.json' TRUSTED_SHA256
```

A local pack file is also accepted. There is no default update server. An unknown installed build pauses that converter and reports the issue in the review window.

## Project documentation

- [Architecture and use cases](docs/architecture.md)
- [Converter update service specification](docs/converter-updates.md)
- [Storage research](docs/storage-formats.md)
- [Apple Shortcuts guide](docs/shortcuts.md)
- [Test plan](docs/test-plan.md)
- [Test report](docs/test-report.md)


## GitHub Actions

The build and synthetic test workflows run on pull requests and pushes to `main`. The test workflow uploads the golden comparison report and separate run metadata. A pushed `vMAJOR.MINOR.PATCH` tag runs the synthetic tests, builds Apple silicon and Intel app archives and creates a draft GitHub release with both ZIPs and their SHA-256 checksums. The apps use ad hoc signing unless a signing identity is configured. Publish the draft after reviewing it.
