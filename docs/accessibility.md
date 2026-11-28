# Accessibility for Journal Sync

The release app is `/Applications/Journal Sync.app`. Its bundle ID is `com.dayonejournalsync.app`, and the display name is **Journal Sync**. **JournalSyncUITestHost** is a separate Xcode test target. Its Accessibility row belongs to the test host. Leave that row disabled when testing the release app.

## Build, install, and launch

From the repository root:

```sh
Scripts/build-local.sh
Scripts/install.sh
open -a "/Applications/Journal Sync.app"
```

Quit an existing copy before reinstalling. Use Finder or Launch Services to start the bundle for permission tests. Avoid starting its inner Mach-O directly from a shell or test host, since that can change which process macOS attributes to a request.

Keep `install.sh` independent of Accessibility. It verifies and copies the signed app from the ZIP. It must neither invoke `tccutil reset` nor edit permission records, generate a signing certificate, or ask for Accessibility. Signing is a build-time choice.

## Permission flow

1. Launch **Journal Sync**. Opening its window leaves Accessibility alone.
2. Select **Read** and click **Run Step**, or click **Run All**. In the installed app process, check `AXIsProcessTrusted()`. If false, request the system prompt once per running instance via `AXIsProcessTrustedWithOptions`. A prompt is asynchronous and its return value reflects the current trust state.
3. If the app is still untrusted, show **Open Accessibility Settings**. The user enables **Journal Sync** under **Privacy & Security → Accessibility**. If the correct row is missing, use **+** and select the exact app in Applications. The disabled test-host row can stay.
4. Return and retry **Read** or **Run All**. A trusted app should open Day One’s JSON export and save it into the session folder, then do the same for Apple Journal. If access still reads as unavailable, quit and reopen the installed bundle. With ad hoc builds, the prior toggle may refer to a different code signature. The user can remove that stale **Journal Sync** row and add the current bundle.
5. **Choose Exports to Read** and **Choose Exports to Verify** remain usable without Accessibility.

Journal Sync uses Accessibility to confirm Apple Journal’s export prompt, navigate each app’s save panel to the per-session folder, activate its save action, and dismiss both apps’ completion prompts. If the controls cannot be accessed or recognized, Journal Sync leaves the export available and shows a manual recovery message. Use **Copy Export Folder Path** with **Command–Shift–G**, then finish saving or choose a completed export manually. The session folder is removed after a successful import.

## Keep the Accessibility grant across builds

macOS checks the running app against the code-signing requirement stored with its privacy grant. An ad hoc signature identifies one build by CDHash, so System Settings can still list **Journal Sync** as enabled while the replacement build fails the trust check. Use **Apple Development** for local iteration. For direct distribution use **Developer ID Application** and notarize the release. [Apple’s designated requirement technote](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements), [Apple DTS on development signing](https://developer.apple.com/forums/thread/751658), [Apple’s Developer ID guidance](https://developer.apple.com/help/account/certificates/create-developer-id-certificates)

1. In Xcode, open **Settings → Accounts**, select your Apple Account and team, then choose **Manage Certificates → + → Apple Development**. Run `security find-identity -v -p codesigning` to find the identity’s SHA-1 fingerprint. [Apple’s Xcode signing identity guide](https://developer.apple.com/documentation/Xcode/sharing-your-teams-signing-certificates)
2. The build script automatically uses a single Apple Development identity from Keychain. If there are multiple identities, export `JOURNALSYNC_APP_SIGN_IDENTITY` with the fingerprint you want. With no identity available, local builds show a warning and use ad hoc signing. CI uses ad hoc signing by default. Set `JOURNALSYNC_APP_SIGN_IDENTITY=-` to explicitly request ad hoc signing. Quit Journal Sync before installing each new build.

   ```sh
   Scripts/build-local.sh && Scripts/install.sh && open -a "/Applications/Journal Sync.app"
   ```

3. Grant **Journal Sync** Accessibility once after switching to the certificate-signed build. On later builds, compare the designated requirement with `codesign -dr - "/Applications/Journal Sync.app"`. The signing requirement should remain equivalent while the executable’s hash changes. Running the **Read** step is the live trust check. [Apple’s Accessibility permission guide](https://support.apple.com/guide/mac-help/mh43185/mac)

## Remote desktop verification

Use the installed app and observe the **Read** action, the exact name of the permissions row, and the export dialog after approval. A test host’s permission, an enabled-looking toggle, and a simulated click alone do not prove Journal Sync is trusted. The user performs the grant. Record any step that could not be verified.

[Apple’s Accessibility permission guide](https://support.apple.com/guide/mac-help/mh43185/mac) · [Apple’s code-signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)
