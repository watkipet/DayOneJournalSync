import AppKit
import ApplicationServices

@MainActor
enum JournalExport {
    static func requestAccessibility(prompt: Bool) -> Bool {
        if AXIsProcessTrusted() { return true }
        guard prompt else { return false }
        // The C SDK imports kAXTrustedCheckOptionPrompt as a mutable global.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func open(_ platform: Platform) async throws {
        let bundle = platform == .apple ? "com.apple.journal" : "com.bloombuilt.dayone-mac"
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            throw SyncError("The journal app could not be found.")
        }
        let application = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        let journal = AXUIElementCreateApplication(application.processIdentifier)
        for _ in 0..<20 {
            if let bar: AXUIElement = attribute(kAXMenuBarAttribute, of: journal),
               let file = children(of: bar).first(where: {
                   let identifier: String? = attribute(kAXIdentifierAttribute, of: $0)
                   let title: String? = attribute(kAXTitleAttribute, of: $0)
                   return identifier == "com.apple.menu.file" || title == "File"
               }),
               let menu = children(of: file).first,
               let export = children(of: menu).first(where: {
                   let identifier: String? = attribute(kAXIdentifierAttribute, of: $0)
                   let title: String? = attribute(kAXTitleAttribute, of: $0)
                   return identifier == "export…" || ["Export…", "Export...", "Export"].contains(title ?? "")
               }),
               let command = platform == .apple ? export : children(of: export).first.flatMap({ submenu in
                   children(of: submenu).first { attribute(kAXTitleAttribute, of: $0) as String? == "JSON" }
               }) {
                guard attribute(kAXEnabledAttribute, of: command) as Bool? == true else {
                    throw SyncError("The Export command is unavailable. Unlock Journal and select a journal.")
                }
                guard AXUIElementPerformAction(command, kAXPressAction as CFString) == .success else { break }
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw SyncError("Journal Sync could not open the export command. Use File → Export in the journal app.")
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(kAXChildrenAttribute, of: element) ?? []
    }

    private static func attribute<T>(_ name: String, of element: AXUIElement) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result as? T
    }
}
