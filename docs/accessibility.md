# Accessibility for Journal Sync

The release app is `/Applications/Journal Sync.app`. Its bundle ID is `com.dayonejournalsync.app`, and the display name is **Journal Sync**. **JournalSyncUITestHost** is a separate Xcode test target. Its Accessibility row belongs to the test host. Leave that row disabled when testing the release app.

## Build, install, and launch

From the repository root:

```sh
Scripts/build-app.sh
Scripts/install.sh
open -a "/Applications/Journal Sync.app"
```

Quit an existing copy before reinstalling. Use Finder or Launch Services to start the bundle for permission tests. Avoid starting its inner Mach-O directly from a shell or test host, since that can change which process macOS attributes to a request.

Keep `install.sh` independent of Accessibility. It verifies and copies the signed app from the ZIP. It must neither invoke `tccutil reset` nor edit permission records, generate a signing certificate, or ask for Accessibility. Signing is a build-time choice.

## Permission flow

1. Launch **Journal Sync**. Opening its window leaves Accessibility alone.
2. Click **Sync**. In the installed app process, check `AXIsProcessTrusted()`. If false, request the system prompt once per running instance via `AXIsProcessTrustedWithOptions`. A prompt is asynchronous and its return value reflects the current trust state.
3. If the app is still untrusted, show **Open Accessibility Settings**. The user enables **Journal Sync** under **Privacy & Security → Accessibility**. If the correct row is missing, use **+** and select the exact app in Applications. The disabled test-host row can stay.
4. Return and click **Sync** again. A trusted app should open Day One’s JSON export and save it into the session folder, then do the same for Apple Journal. If access still reads as unavailable, quit and reopen the installed bundle. With ad hoc builds, the prior toggle may refer to a different code signature. The user can remove that stale **Journal Sync** row and add the current bundle.
5. **Choose Export Files** remains usable without Accessibility.

Journal Sync uses Accessibility to confirm Apple Journal’s export prompt, navigate each app’s save panel to the per-session folder, activate its save action, and dismiss both apps’ completion prompts. If the controls cannot be accessed or recognized, Journal Sync leaves the export available and shows a manual recovery message. Use **Copy Export Folder Path** with **Command–Shift–G**, then finish saving or choose a completed export manually. The session folder is removed after a successful import.

For a release or repeated development updates, use a consistent signing identity at build time. Compare `codesign -dr - "/Applications/Journal Sync.app"` before and after upgrading. A requirement containing only a CDHash is build-specific. Never weaken a signing requirement just to retain a grant.

## Remote desktop verification

Use the installed app and observe the Sync action, the exact name of the permissions row, and the export dialog after approval. A test host’s permission, an enabled-looking toggle, and a simulated click alone do not prove Journal Sync is trusted. The user performs the grant. Record any step that could not be verified.

[Apple’s Accessibility permission guide](https://support.apple.com/guide/mac-help/mh43185/mac) · [Apple’s code-signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)
