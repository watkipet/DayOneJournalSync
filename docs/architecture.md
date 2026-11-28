# Architecture

Day One Journal Sync is an interactive Swift macOS app. It reconciles observations from Day One and Apple Journal through a local XML master. Writes use the row selections in a stepped workflow or the eligible default proposals authorized by Run All.

## Components and data flow

```mermaid
flowchart LR
    DayOne["Day One"]
    Apple["Apple Journal"]
    Account["Automattic account CLI"]
    DayExport["Day One JSON export"]
    AppleExport["Apple Journal HTML export"]
    App["Interactive Journal Sync app"]
    Convert["Version-selected XSLT and XSD validation"]
    Master[("XML master and archived export blobs")]
    Review["Review state"]
    User["User and review window"]
    Write["Approved app adapter"]

    DayOne <--> Account
    DayOne --> DayExport
    Apple --> AppleExport
    DayExport --> App
    AppleExport --> App
    App --> Convert
    Convert <--> Master
    Master --> Review
    Review --> User
    User --> Write
    Write --> DayOne
    Write --> Apple
```

| Component | Responsibility |
| --- | --- |
| [Sync window](../Sources/JournalSync/SyncWindow.swift) | Collects both exports when the user requests a sync. Displays proposals, links, and conflicts in the same window. |
| [Day One account adapter](../Sources/JournalSync/DayOneAccount.swift) | Provides an optional developer CLI adapter for a signed-in account. Reads paginated observations, uses user-edit timestamps, and accepts approved writes by native ID. Credentials and encryption keys stay with the official CLI. |
| [Desktop export adapters](../Sources/JournalSync/Export.swift) | Read completed Day One JSON and Apple Journal HTML exports. The app opens each export dialog on request through Accessibility. ZIP extraction and conversion run after export. |
| [Format definitions](../Sources/JournalSync/Formats) | Normalize decoded exports or account JSON to platform XML. Separate XSLTs map platform XML to master observations and produce destination-specific proposals. XSDs validate the master and platform boundaries. |
| [Store and reconciliation engine](../Sources/JournalSync/Engine.swift) | Keep native identities, reject stale input, detect divergence, compute proposals, and stage merges. A file lock serializes mutations and an atomic replacement commits the validated master. |
| [Merge window](../Sources/JournalSync/MergeWindow.swift) | Display pending work, compatibility issues and conflicts. Open the three-pane merge view and ask for approval before starting app interactions. |

A sync session takes both snapshots before reconciling. Either source can be collected through its export dialog or selected from disk. Both snapshots must pass conversion before the updated master is committed. Verify collects a second pair and checks the destination observation for each attempted copy or body edit. A retained observation from a previous run does not confirm the result. Validated platform XML remains available for developer-driven imports.

```mermaid
flowchart LR
    Read["Read both exports"] --> Resolve["Resolve links and conflicts"]
    Resolve --> Write["Write selected changes"]
    Write --> Verify["Verify with a second pair of exports"]
```

## Master and preservation

```mermaid
erDiagram
    MASTER_ENTRY ||--|{ OBSERVATION : retains
    MASTER_ENTRY ||--o| COMMON_BASE : remembers
    MASTER_ENTRY ||--o| STAGED_BODY : targets
    ARCHIVE ||--|{ FILE_REFERENCE : lists
    FILE_REFERENCE }o--|| CONTENT_BLOB : resolves
```

- Every master entry has its own stable ID and can link to one native observation per platform. Day One uses its UUID. Apple HTML uses a provisional export filename, which should be checked after entry-date or same-day ordering changes.
- Observations contain shared fields and native payload references. The master records a common base once the copies agree. Conflict resolution keeps the two latest copies and the base. The merge view computes line differences from this base when it opens.
- Each imported archive records its source file paths and hashes. Identical files share a content-addressed blob. An export can preserve attachment bytes, formatting and platform-specific fields even when a destination writer handles only the body. Account listings preserve JSON and media metadata.
- The app stores journal data as local XML and export files in a user-owned directory. The storage is separate from both live app containers. The account CLI communicates with Day One when explicitly used. [Storage formats and app interfaces](storage-formats.md)

## Reconciliation

```mermaid
flowchart TD
    Observe["Ingest the latest observation from each app"]
    Linked{"Both copies are linked?"}
    Create["Stage a possible creation"]
    Agree{"Shared content agrees?"}
    Base["Record the common base"]
    HasBase{"Common base exists?"}
    Single{"Exactly one copy changed from base?"}
    Times{"Distinct verified edit timestamps?"}
    Winner["Stage an update from the changed or newer copy"]
    Conflict["Keep both copies and request review"]
    Draft["Stage the chosen or merged text"]
    Observe --> Linked
    Linked -- "No" --> Create
    Linked -- "Yes" --> Agree
    Agree -- "Yes" --> Base
    Agree -- "No" --> HasBase
    HasBase -- "Yes" --> Single
    Single -- "Yes" --> Winner
    Single -- "No" --> Conflict
    HasBase -- "No" --> Times
    Times -- "Yes" --> Winner
    Times -- "No" --> Conflict
    Conflict --> Draft
```

A newer timestamp can resolve differing observations when there is no common base. Once a base is established, a single changed copy can be identified by content. If both copies diverged, their timestamps do not discard either edit. Apple HTML exposes an entry date, which may be backdated, so the converter does not treat it as an edit time. Incomplete exports can omit an entry and never authorize its deletion.

The merge window shows Day One on the left, a draft initialized from the base in the middle, and Apple Journal on the right. The user can select either copy, insert pieces of text, and edit the draft. A revision check rejects a merge if the inputs have changed since the view opened. Approval and application remain separate.

## Approved writes

```mermaid
sequenceDiagram
    participant Client as Journal Sync app or CLI
    actor Owner as Account owner
    participant Adapter as Target adapter
    Client->>Client: Publish proposals and conflicts
    Client-->>Owner: Show the review window
    Owner->>Client: Review and approve a specific write
    Client->>Adapter: Request the approved change
    Adapter->>Adapter: Recheck the target before an existing-body write
    Adapter-->>Owner: Report result or prompt for manual completion
    Client->>Client: Confirm from a later account pull or fresh export
```

| Destination | Create | Existing entry |
| --- | --- | --- |
| Day One account | Official account CLI | Fresh account sync and a check of the stored body and user-edit stamp before writing by ID |
| Day One desktop | Bundled CLI and an explicitly chosen journal | User selects the intended editable body. The Accessibility helper confirms that the complete selection equals the last observed body. |
| Apple Journal | User-configured Create Entry Shortcut | Same selected-body check, with permission to interact through Accessibility |

After creating a copy, the user links it to the source. A local creation marker prevents accidental retries until the copy has been checked. A body write transfers plain text through the interactive Accessibility adapter. Other metadata and media can be applied in the apps.

The Apple Journal Create Entry Shortcut contract and authoring workflow are documented in [Apple Shortcuts](shortcuts.md).

## Compatibility and release

Desktop converters are mapped to exact version and build numbers. The shipped entries cover Day One 2026.24 build 1796 and Apple Journal 2.0 build 49.120.2. Unknown builds pause their desktop adapter and appear as issues in the review window.

The active converter pack lives under the user’s data directory. A pack update can come from a local file or a central HTTPS host. The bridge validates a separately supplied SHA-256 digest, checks the XSD and XSLT against the current master and representative inputs, and then atomically switches the active pack. A new file encoding can require a Swift decoder update. The ZIP contains a standalone app for Applications. A separate legacy uninstaller removes login jobs from earlier package releases. The proposed automatic update protocol and private production workflow are described in the [converter update service specification](converter-updates.md).

## Use cases and scenarios

| Use case | Scenario | Outcome |
| --- | --- | --- |
| Connect Day One | Official CLI signed in for the chosen journal | Prefer the account adapter for reads and approved writes. |
| Use exports | Account adapter unavailable | Read completed desktop exports for recognized builds. |
| Pair existing entries | Both apps already contain the same entry | Link by native IDs under one master ID. |
| Mirror a new entry | Only one side has the entry | Stage creation, then link the confirmed copy. |
| Reconcile a single edit | One copy differs from the common base | Stage the changed copy for the other app. |
| Reconcile without a common base | Available, distinct edit timestamps | Stage the newer verified observation. |
| Resolve concurrent edits | Both copies differ from their common base | Save both and let the user combine or choose text. |
| Resolve missing or tied timestamps | Linked copies disagree with no usable base | Require user review. |
| Protect a newer destination | Body or account edit stamp changed before an approved write | Stop the write and request another observation. |
| Avoid unintended writes | App is open but no change has been approved | Keep the entries unchanged until the user approves an action. |
| Keep unsupported features | One side includes media or native-only fields | Preserve the exported source while converting supported shared fields. |
| Handle incomplete snapshots | Previously seen entry is absent | Retain its observation and avoid a delete. |
| Upgrade an app | A desktop build is unknown | Pause that converter and surface the version issue. |
| Refresh mappings | A reviewed pack supports the new app build | Verify the pack and activate it without reinstalling the application. |
