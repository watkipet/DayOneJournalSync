# Apple Shortcuts

Journal Sync uses an installed Apple Shortcut to create entries in Apple Journal. The shortcut receives one JSON file and calls Journal's native **Create Entry** action.

This document covers the payload contract, manual authoring, signing, testing, and diagnostics. It does not cover editing existing Apple Journal entries, which is handled through the selected-body Accessibility adapter described in [the architecture](architecture.md).

## Workflow contract

| Property | Example | Create Entry parameter |
| --- | --- | --- |
| `html` | `"<p>A <strong>formatted</strong> entry.</p>"` | Input to **Make Rich Text from HTML**, then Message |
| `message` | `"A formatted entry."` | Plain-text equivalent; not the source for rich formatting |
| `title` | `"Journal Sync test"` | Title. An empty string means no title. |
| `date` | `"2026-11-26T12:00:00Z"` | Entry Date after date parsing. A date-only value represents a calendar day. |
| `bookmarked` | `false` | Bookmark |

The bridge supplies defaults for title, date, and bookmark:

```json
{
  "html": "<p>A <strong>formatted</strong> entry.</p>",
  "message": "A formatted entry.",
  "title": "Journal Sync test",
  "date": "2026-11-26T12:00:00Z",
  "bookmarked": false
}
```

The shortcut accepts one JSON file and turns `html` into a rich-text value with **Make Rich Text from HTML**. Pass the result to Journal’s **Message** field. Earlier shortcuts can use `message` with the current bridge for a plain-text copy. The HTML-based shortcut requires the current bridge’s payload.

Swift decodes Day One’s `richText` JSON runs into normalized XML. The [rich body stylesheet](../Sources/JournalSync/Formats/apple-journal-rich-body.xsl) renders their text, heading levels, inline styles, lists, and links as HTML. Older converter packs can use the bundled stylesheet. An explicit title takes precedence. Otherwise a leading level-one heading becomes the title. The bridge removes that heading from the body when it becomes the title or duplicates the explicit title. A different heading and ordinary opening text stay in the body. When native rich-text runs are unavailable, the bridge converts the Markdown text instead. Original exports stay in the archive.

After an approved creation, Journal Sync can open the export or import workflow to confirm the result. A fresh export can automatically link a unique new observation by title, body, date, and bookmark when prior Apple observations provide enough context to distinguish the new ID. With no prior observations or more than one possible match, the copy must be linked manually.

## Manual authoring

Use this procedure on a compatible iPhone or iPad if the **Create Entry** action is unavailable in the Mac editor. The tested Shortcut can then be shared or synced to the Mac.

1. Create a Shortcut with no blocking confirmation. Configure **Receive Apps and 18 more** to accept file input. If there is no input, stop or respond instead of creating an entry.
2. Add **Get Dictionary from Shortcut Input**.
3. Add four **Get Value for Key** actions. Set their keys to `html`, `title`, `date`, and `bookmarked`, and use the dictionary as their input.
4. Stop the shortcut if `html` has no value. Otherwise use the `html` dictionary value as input to **Make Rich Text from HTML**.
5. Add **Get Dates from Input** with the `date` dictionary value as input. Insert the parsed date through the **Date** field's **Insert Variable** submenu.
6. Add **If** for the `bookmarked` dictionary value. Set its type to Boolean, then create separate branches for `true` and `false`.
7. In each branch, add **Create Entry** and set:
   - **Message** to the rich text produced from `html`.
   - **Title** to the `title` value. Leave it empty for no title.
   - **Date** to the parsed date.
   - **Bookmark** on or off, matching the branch.
   - **Media Items** to no value.
   - **Open When Run** off unless interactive opening is intended.
8. Add no shell, network, AI, media, or bulk-import actions. Leave **Media Items** empty because pasting or editing an action can populate it accidentally.

Save and test it only with a disposable payload. Verify the title, body, date and bookmark state in Journal before linking or sharing the entry.

If the action is missing from the editor on a Mac, check Shortcuts on a compatible iPhone or iPad. Author it there, export it through Apple's sharing dialog, and verify the resulting file on the intended Mac before distribution. [Public notes on the Create Entry action](https://github.com/cdevans/dayone-journal-import#create-the-shortcut-from-scratch)

## Live behavior and diagnostics

A parser-only copy has returned the exact `message` from a JSON file passed with `--input-path`. Live prototypes have saved both `message` and `title` in Journal even when `shortcuts run` returned status 1 and reported "Couldn't communicate with a helper application."

Journal Sync therefore cannot treat a successful process exit or that helper communication error alone as proof that an entry was created. It keeps the raw output in a local `.create-apple-journal-*.stderr` diagnostic file and retains the retry guard until a fresh export confirms and links the copy.

Live tests sent one JSON file for each Boolean bookmark value. Journal saved the supplied title, body, date and time:

- `true` displayed **Remove Bookmark**.
- `false` displayed **Add Bookmark**.
- Both runs reported the helper error after saving.
- Both disposable entries were removed after verification.

This verifies the editor-authored shortcut. It does not by itself validate generated or signed distribution files.

## Build and signing

Run:

```sh
Scripts/build-shortcut.sh --unsigned
```

The script generates and lints the binary property list from [the workflow source](../Shortcuts/create-journal-entry.py). It does not contain journal data.

For a signed build, run:

```sh
Scripts/build-shortcut.sh
```

The signing command requires a Mac whose Shortcuts installation supports sharing the Journal Create Entry action. Apple receives the workflow for validation.

On the development Mac:

- Apple signed a Text-only control.
- Apple rejected the full Journal workflow and a minimal Journal variant with an unsupported-features error.
- The unsigned build is available for inspection only.
- A signed companion file is not yet an approved distribution artifact.

Once Apple signs the workflow, import it in a separate Shortcuts test library and run it once with a disposable payload. Keep the signed file as `Shortcuts/Journal Sync — Create Entry.shortcut` for packaging. Users can approve import from the app's **Set Up Apple Journal** dialog.

## Rejected sharing

The macOS signing dialog can report:

> Can't Share Shortcut
>
> This shortcut can't be shared because it contains unsupported features.

This is a Shortcuts or Apple signing limitation, not a Journal Sync payload error. Do not distribute an unsigned or rejected workflow as an approved companion file.

Use the live, editor-authored Shortcut only for local validation. A Mac maintainer can try Apple's sharing workflow again after authoring or syncing the same workflow on a compatible device. Apple may accept an updated revision even though it previously rejected the original.

For maintainer diagnostics, capture only the signing command and local error output. The bridge continues to treat an unconfirmed write as failed and retains its retry guard, even if the run later reports a helper communication error.

## Maintainer distribution

After a workflow is signed and live-tested:

1. Keep the signed file in `Shortcuts/`.
2. Import it in a separate Shortcuts test library.
3. Run it once with a payload whose title, body, date and bookmark are disposable and identifiable.
4. Export Journal and verify the created entry.
5. Remove the disposable entry.
6. Package the verified file with Journal Sync.

The generated property list and signed distribution file require separate validation. [Sharing shortcuts on Mac](https://support.apple.com/guide/shortcuts-mac/apdf01f8c054/mac)
