# Journal Sync — Create Entry

This companion Shortcut accepts a single JSON file from Journal Sync and creates one entry in Apple Journal. It uses the native Create Entry action and has no network, AI, shell, media, or bulk-import actions.

Related projects solve different workflows. The [Day One bulk importer](https://github.com/jeffd/DayOneToJournal) accepts an export folder. The [single-entry import recipe](https://github.com/cdevans/dayone-journal-import) uses a different JSON contract. The source here targets the bridge's exact payload.

## Workflow contract

| Property | Example | Journal action parameter |
| --- | --- | --- |
| `message` | `"A disposable entry."` | Message |
| `title` | `"Journal Sync test"` | Title. An empty string represents no title. |
| `date` | `"2026-11-26T12:00:00Z"` | Entry Date after date parsing. A date-only value represents a calendar day. |
| `bookmarked` | `false` | Bookmark |

The bridge supplies defaults for title, date and bookmark. After creation, **Check Apple Journal** opens the export or import workflow. A fresh export can automatically link a unique new observation by title, body and date, with bookmark checked when the export includes it. Automatic linking requires prior Apple observations to distinguish a new ID from existing entries. With no prior observations or more than one possible match, review and link the copy manually.

On the development Mac, a parser-only copy returned the exact `message` from a `.json` file passed with `--input-path`. The live prototype saved both `message` and `title` in Journal even though `shortcuts run` exited with status 1 and reported “Couldn’t communicate with a helper application.” The disposable entry was removed after verification. Journal Sync keeps the raw output in a local `.create-apple-journal-*.stderr` diagnostic file and keeps the retry guard while the write is unconfirmed.

In the live Mac shortcut, insert the `date` lookup through the Date field’s **Insert Variable** submenu. For Bookmark, set the `bookmarked` lookup’s type to Boolean in an **If** action, then use one **Create Entry** action per branch with Bookmark on or off. Leave Media Items empty in each branch because Shortcuts may populate it when an action is pasted.

A live test sent one JSON file for each Boolean value. Journal saved each title, body, and supplied date and time. The entry for `true` exposed **Remove Bookmark**, and the entry for `false` exposed **Add Bookmark**. Both runs reported the helper error after saving. Both disposable entries were removed. This verifies the shortcut authored in the editor. The generated workflow and a signed distribution file still require separate validation.

## Maintainer build and signing

Run `Scripts/build-shortcut.sh --unsigned` to generate and lint the binary property list from the [workflow source](create-journal-entry.py). Run `Scripts/build-shortcut.sh` on a Mac whose Shortcuts installation supports sharing the Journal Create Entry action. Apple receives the workflow for validation. The source contains only the instructions and no journal data. [Sharing shortcuts on Mac](https://support.apple.com/guide/shortcuts-mac/apdf01f8c054/mac)

On the development Mac, Apple accepted a Text-only signing control. It rejected both the full workflow and a minimal Journal variant with an unsupported-features error. An unsigned build is available from the script for inspection. It is not an approved distribution artifact.

Once Apple signs the workflow, import it in a separate Shortcuts test library and run it once with a disposable payload. Keep the signed file as `Shortcuts/Journal Sync — Create Entry.shortcut` for packaging. Users can approve import from the app's **Set Up Apple Journal** dialog.

## Authoring on a device with Create Entry available

If the action is missing from the editor on a Mac, check Shortcuts on a compatible iPhone or iPad. A public single-entry importer reports authoring the action there and syncing it to macOS. On a compatible device, use **Get Text from Input**, **Get Dictionary from Input**, then dictionary lookups for the four fields above. Parse the date with **Get Dates from Input** and attach each value to **Create Entry**. Accept a file as input and leave Media Items empty. Export using Apple’s sharing dialog. Verify the resulting file on the intended Mac before distributing it. [Public notes on the Create Entry action](https://github.com/cdevans/dayone-journal-import#create-the-shortcut-from-scratch)
