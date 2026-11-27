---
name: macos-ui-testing
description: Build and diagnose macOS XCTest UI automation, including app launching, signing, permissions, and native window gestures.
---

# macOS UI Testing

Use this skill when a macOS app needs real UI automation through XCTest and XCUIAutomation.

## Set up the test host safely

- Keep code signing enabled for the UI-test bundle and its host. Do not set `CODE_SIGNING_ALLOWED=NO` to work around local signing; an unsigned test bundle or host can make Gatekeeper reject the runner or report that an app is damaged.
- Do not overwrite or delete an Xcode product bundle in a build phase before Xcode's code-signing phase. If the app under test is already installed, use a small, separate host app and launch the installed app by bundle identifier.
- Keep a separate host process alive for the test session (for example, run `NSApplication.shared.run()` in the host). Use `XCUIApplication(bundleIdentifier:)` when the test must target another installed app.
- Diagnose signing failures before retrying launches: inspect `codesign --verify`, Gatekeeper assessments and recent `syspolicyd` logs. Do not bypass Gatekeeper or treat an XCTest runner rejection as a failed UI assertion.
- Let the user approve the macOS UI-automation permission prompt. A moving cursor only proves that automation sent pointer events; it does not prove that the intended app was visible or that a gesture hit its target.
- An Accessibility switch can remain enabled for an older build while `AXIsProcessTrusted()` rejects the current one. Compare `codesign -dr -` for the installed and candidate apps; an ad-hoc signature's designated requirement is commonly its CDHash, which changes when the executable changes. Re-add the current app after such a change, or use the same stable signing identity across builds. For a developer-only install, a self-signed code-signing certificate can provide a stable designated requirement without being trusted by macOS; keep its private key in the login Keychain and do not weaken the requirement to the bundle identifier alone. `security find-identity -p codesigning` without `-v` lists this intentionally untrusted identity; `-v` filters it out even though `codesign` can use it. This is separate from distribution signing and does not bypass Gatekeeper. Apple describes designated requirements in [TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).
- A package installer cannot silently grant Accessibility. It can detect a changed designated requirement and clear the stale per-app authorization, but a user must approve the current app in Privacy & Security.

## Run and inspect tests

Use a unique result bundle and explicit macOS destination, for example:

```sh
xcodebuild -project Tests/UITests/JournalSyncUIAutomation.xcodeproj \
  -scheme JournalSyncUIAutomation \
  -destination 'platform=macOS,arch=arm64' \
  -resultBundlePath .build/ui-test-result.xcresult test
```

Then inspect the test result rather than relying only on the process exit code:

```sh
xcrun xcresulttool get test-results summary --path .build/ui-test-result.xcresult
xcrun xcresulttool get test-results tests --path .build/ui-test-result.xcresult
xcrun xcresulttool get test-results activities --path .build/ui-test-result.xcresult \
  --test-id 'TestSuite/testMethod()'
```

Use `xcresulttool export attachments` to retrieve recordings and screenshots when the reported state is surprising. Check launch activities, the actual window frame, synthesized pointer coordinates, and recordings before concluding that the app did not launch or that a resize gesture reached the window edge.

For resize coverage, assert the initial frame and each measured size change separately. Passing an initial-size assertion is not evidence that the window can be resized; a horizontal drag must produce a wider frame, and a separate drag must produce a taller frame. If only one dimension fails, inspect the gesture coordinates and window hit target as well as the app's resize delegate.
