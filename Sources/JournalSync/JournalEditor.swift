import AppKit
import ApplicationServices

struct JournalBodyEdit {
    let platform: Platform
    let before: String
    let after: String

    @MainActor
    func apply() throws {
        guard AXIsProcessTrusted() else {
            throw SyncError("Allow Accessibility for the invoking app or journal-sync in System Settings, then retry.")
        }
        let app = platform == .apple ? "Apple Journal" : "Day One"
        guard try run("/usr/bin/open", ["-b", bundleID]) == 0 else {
            throw SyncError("Could not open \(app).")
        }
        print("Within 20 seconds, open the intended editable entry in \(app) and select its entire body.")
        fflush(nil)
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            if let editor = selectedEditor() {
                let status = AXUIElementSetAttributeValue(editor, kAXSelectedTextAttribute as CFString, after as CFString)
                guard status == .success else {
                    throw SyncError("\(app) did not accept the Accessibility edit. Check the entry before retrying.")
                }
                print("\(app) accepted the replacement. Review the entry, save it, then export a new snapshot.")
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw SyncError("No matching editable selection was found in \(app). Check the full body or edit it directly.")
    }

    private var bundleID: String { platform == .apple ? "com.apple.journal" : "com.bloombuilt.dayone-mac" }

    @MainActor
    private func selectedEditor() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundleID else { return nil }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        guard let element = attribute(kAXFocusedUIElementAttribute, of: application),
              CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        let editor = element as! AXUIElement
        guard (attribute(kAXRoleAttribute, of: editor) as? String) == kAXTextAreaRole else { return nil }
        let value = attribute(kAXValueAttribute, of: editor)
        let body = value as? String ?? (value as? NSAttributedString)?.string
        guard let body, body.utf16.elementsEqual(before.utf16),
              let selection = attribute(kAXSelectedTextAttribute, of: editor) as? String,
              selection.utf16.elementsEqual(before.utf16),
              let range = attribute(kAXSelectedTextRangeAttribute, of: editor), CFGetTypeID(range) == AXValueGetTypeID() else {
            return nil
        }
        var selected = CFRange()
        guard AXValueGetValue(range as! AXValue, .cfRange, &selected), selected.location == 0,
              selected.length == before.utf16.count else { return nil }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(editor, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return nil }
        return editor
    }

    private func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
