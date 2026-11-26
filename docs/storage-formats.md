# Journal storage findings

Inspected on November 26, 2026, using macOS 26.6.2 (25G83), Day One 2026.24, and Apple Journal 2.0. The inspection read installed app metadata, a shipped Core Data model, and Day One’s SQLite schema. It queried zero journal rows and made zero changes to the apps or their databases.

## Day One

Day One documents `~/Library/Group Containers/5U8NS4GX82.dayoneapp2` as its macOS data directory. The installed app uses `Data/Documents/DayOne.sqlite` with SQLite write-ahead logging. The observed `ZENTRY` schema has `ZUUID` and `ZJOURNAL` in a composite index, separate `ZCREATIONDATE` and `ZMODIFIEDDATE` fields, and both `ZMARKDOWNTEXT` and `ZRICHTEXTJSON` representations. The schema also has relationships and tables for attachments, tags, locations, weather, music, and synchronization state. The live store is private to the app’s implementation. [Day One storage guide](https://dayoneapp.com/guides/getting-started-with-day-one/where-is-my-data-stored/)

The documented interchange format is a ZIP containing journal JSON and optionally media directories such as `photos`, `videos`, `audios`, and `pdfs`. Existing export consumers confirm the JSON entry fields `uuid`, `creationDate`, and `modifiedDate`. Day One also documents a one-way import of an Apple Journal folder or ZIP. [Day One export guide](https://dayoneapp.com/guides/settings/exporting-entries/), [Day One Apple Journal import guide](https://dayoneapp.com/guides/tips-and-tutorials/importing-from-apple-journal/), [Public Day One JSON reader model](https://pkg.go.dev/kwo.dev/dayone2md@v1.2.2#Entry)

The CLI bundled in the Mac app supports `new`. Automattic ships a separate account-based CLI that documents `sync`, listing entries with `user_edit_date` and `updated_at`, reading an entry, and editing an existing entry by journal and entry IDs. Its `user_edit_date` denotes a user edit. Its `updated_at` may reflect a server update or a local write before sync. Account-based read and write operations were not exercised. [Bundled Day One CLI](https://dayoneapp.com/guides/day-one-for-mac/command-line-interface-cli/), [Automattic DayOne-Cli](https://github.com/Automattic/DayOne-Cli#entries)

## Apple Journal

The macOS export is an HTML directory. Public parsers identify `Entries/*.html` and a `Resources/` directory holding media and JSON metadata. Entry HTML uses `pageHeader` for the localized entry date, `title` and `bodyText` for content, and `gridItem` for media and other assets. A grid item’s ID refers to a resource. In the layouts reviewed, the date-based entry filename serves as an export locator. The research found no stable native entry ID or edit timestamp in those layouts. In particular, the date shown in `pageHeader` and asset dates describe the entry or media. Neither establishes which app last edited an entry. [Apple Mac export guide](https://support.apple.com/guide/journal/dev883fc2329/mac), [Apple iPhone export guide](https://support.apple.com/121822), [Public Apple Journal export reader](https://github.com/kpod13/journal2day1/blob/master/internal/parser/applejournal.go), [Public example export reader](https://github.com/davicedraz/journal-to-howwefeel-app-importer/blob/main/import_journal_to_howwefeel.py)

The system ships a Core Data model under `/System/Library/PrivateFrameworks/JournalShared.framework/Resources/moments.momd`. Its version manifest selects `JournalData_23`. The following fields are present in the archived model.

| Entity | Fields and types observed |
| --- | --- |
| `JournalEntryMO` | `id` is a UUID. `createdDate`, `entryDate`, `updatedDate`, and `entryDataUpdateDate` are dates. `title`, `text`, and `recordSystemFields` are binary data. Also includes `mergeableAttributes`, `journals`, `assets`, and draft and deletion fields. |
| `JournalMO` | Journal ID, dates, entry relationships, and mergeable attributes. |
| Asset and attachment entities | Asset and parent IDs, metadata, relationships, and file paths. |
| `SyncDataMO` | Model version, metadata, user ID, and state. |

macOS denied a directory listing of `~/Library/Group Containers/group.com.apple.Journal` in this environment. The actual backing file, binary entry encoding, and behavior of `updatedDate` versus `entryDataUpdateDate` therefore remain unverified. The model establishes that those fields exist. A disposable journal with a controlled sequence of content edits, entry date changes, and iCloud imports would be needed to establish their semantics.

The installed Journal bundle’s `Metadata.appintents/extract.actionsdata` lists Create Entry, Create Audio Entry, Open Entry, and Search Entries. The entity exposes title, message, entry date, location, and media. The bundle metadata exposes no update action or edit timestamp. Apple’s public Journaling Suggestions framework provides suggestions to an app’s own journaling experience. Apple separately documents interactive edits in Journal. [Apple Journaling Suggestions](https://developer.apple.com/documentation/JournalingSuggestions), [Apple Journal editing guide](https://support.apple.com/guide/journal/dev7c1z9b800/mac)

## Implications for sync

Day One’s documented export and the separate account CLI provide paths to get real edit timestamps. Apple Journal exports can preserve visible content and exported media. Divergent copies without a verified edit timestamp require review. A future native reader would need verified permissions, stable identity and timestamp semantics, and safe decoding of the binary body. Unattended write-back to existing Apple Journal entries still needs a demonstrated interface. The private model’s cloud and merge fields make direct SQL updates unsuitable as a supported integration.
