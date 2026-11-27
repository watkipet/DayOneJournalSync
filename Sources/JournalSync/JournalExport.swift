import AppKit
import ApplicationServices
import CoreGraphics

@MainActor
enum JournalExport {
    static func requestAccessibility(prompt: Bool) -> Bool {
        if AXIsProcessTrusted() { return true }
        guard prompt else { return false }
        // The C SDK imports kAXTrustedCheckOptionPrompt as a mutable global.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func open(_ platform: Platform, savingTo destination: URL? = nil) async throws {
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
                if let destination {
                    if platform == .apple {
                        try await acceptAppleExportConfirmation(in: journal)
                    }
                    try await saveExport(to: destination, in: journal)
                    try await dismissCompletion(
                        in: journal,
                        message: platform == .apple ? "Journal Entries Exported" : "Export completed",
                        application: platform == .apple ? "Apple Journal" : "Day One"
                    )
                }
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw SyncError("Journal Sync could not open the export command. Use File → Export in the journal app.")
    }

    private static func acceptAppleExportConfirmation(in journal: AXUIElement) async throws {
        let system = AXUIElementCreateSystemWide()
        var dialog: AXUIElement?
        for _ in 0..<50 {
            try Task.checkCancellation()
            dialog = appleExportConfirmation(in: journal, system: system)
            if dialog != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let dialog, button(in: dialog, titled: "Export") != nil else {
            throw SyncError("Journal Sync could not find Apple Journal’s export confirmation. If it is open, confirm the export, then finish the save manually.")
        }

        try postKey(48)
        var exportFocused = false
        for _ in 0..<20 {
            try Task.checkCancellation()
            if focusedButtonTitle(in: system) == "Export" {
                exportFocused = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        if exportFocused {
            try postKey(36)
            for _ in 0..<10 {
                try Task.checkCancellation()
                if appleExportConfirmation(in: journal, system: system) == nil { return }
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        if let dialog = appleExportConfirmation(in: journal, system: system),
           let export = button(in: dialog, titled: "Export"),
           AXUIElementPerformAction(export, kAXPressAction as CFString) != .success {
            throw SyncError("Journal Sync could not confirm Apple Journal’s export. The confirmation remains open for manual completion.")
        }
        for _ in 0..<50 {
            try Task.checkCancellation()
            if appleExportConfirmation(in: journal, system: system) == nil { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SyncError("Apple Journal’s export confirmation did not close. Confirm it manually, then finish the save.")
    }

    private static func dismissCompletion(
        in journal: AXUIElement,
        message: String,
        application: String
    ) async throws {
        let system = AXUIElementCreateSystemWide()
        for _ in 0..<300 {
            try Task.checkCancellation()
            if let dialog = completionDialog(in: journal, system: system, message: message),
               button(in: dialog, titled: "OK") != nil {
                if focusedButtonTitle(in: system) == "OK" {
                    try postKey(36)
                    for _ in 0..<10 {
                        try Task.checkCancellation()
                        if completionDialog(in: journal, system: system, message: message) == nil { return }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                }

                if let dialog = completionDialog(in: journal, system: system, message: message),
                   let ok = button(in: dialog, titled: "OK"),
                   AXUIElementPerformAction(ok, kAXPressAction as CFString) != .success {
                    throw SyncError("\(application)’s export completed, but Journal Sync could not dismiss its OK dialog. Press Return on OK, then choose the saved export.")
                }
                for _ in 0..<50 {
                    try Task.checkCancellation()
                    if completionDialog(in: journal, system: system, message: message) == nil { return }
                    try await Task.sleep(for: .milliseconds(100))
                }
                throw SyncError("\(application)’s export completed, but its OK dialog remains open. Press Return on OK, then choose the saved export.")
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw SyncError("Journal Sync did not detect \(application)’s export-completed dialog. If it is open, press Return on OK, then choose the saved export.")
    }

    private static func appleExportConfirmation(in journal: AXUIElement, system: AXUIElement) -> AXUIElement? {
        activeWindows(in: journal, system: system).first { window in
            containsAccessibilityText("Export Journal Entries?", in: window) &&
                button(in: window, titled: "Cancel") != nil &&
                button(in: window, titled: "Export") != nil
        }
    }

    private static func completionDialog(
        in journal: AXUIElement,
        system: AXUIElement,
        message: String
    ) -> AXUIElement? {
        activeWindows(in: journal, system: system).first { window in
            containsAccessibilityText(message, in: window) &&
                button(in: window, titled: "OK") != nil
        }
    }

    private static func button(in element: AXUIElement, titled title: String) -> AXUIElement? {
        firstDescendant(in: element) {
            attribute(kAXRoleAttribute, of: $0) as String? == "AXButton" &&
                attribute(kAXTitleAttribute, of: $0) as String? == title
        }
    }

    private static func focusedButtonTitle(in system: AXUIElement) -> String? {
        guard let focused: AXUIElement = attribute(kAXFocusedUIElementAttribute, of: system),
              attribute(kAXRoleAttribute, of: focused) as String? == "AXButton" else {
            return nil
        }
        return attribute(kAXTitleAttribute, of: focused)
    }

    private static func containsAccessibilityText(_ text: String, in element: AXUIElement) -> Bool {
        firstDescendant(in: element) {
            let title: String? = attribute(kAXTitleAttribute, of: $0)
            let value: String? = attribute(kAXValueAttribute, of: $0)
            let description: String? = attribute(kAXDescriptionAttribute, of: $0)
            return [title, value, description].compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(text) }
        } != nil
    }

    private static func saveExport(to destination: URL, in journal: AXUIElement) async throws {
        guard try await saveButton(in: journal) != nil else {
            throw SyncError("Journal Sync could not find the export save panel. If it is open, use Copy Export Folder Path and Command–Shift–G to select the session folder, then finish the export manually.")
        }

        let system = AXUIElementCreateSystemWide()
        guard let previousFocus: AXUIElement = attribute(kAXFocusedUIElementAttribute, of: system) else {
            throw SyncError("Journal Sync could not identify the save panel's focused control. The panel remains open for manual completion.")
        }
        try postKey(5, flags: .maskCommand.union(.maskShift))

        guard let locationField = try await waitForGoToFolderField(
            system: system,
            previousFocus: previousFocus
        ) else {
            throw SyncError("Journal Sync could not open the save panel's Go to Folder field. The panel remains open; use Copy Export Folder Path and Command–Shift–G to select the session folder, then finish the export manually.")
        }
        guard AXUIElementSetAttributeValue(locationField, kAXValueAttribute as CFString,
                                           destination.path as CFString) == .success else {
            throw SyncError("Journal Sync could not enter the session folder in the save panel. The panel remains open for manual completion.")
        }
        guard let enteredPath: String = attribute(kAXValueAttribute, of: locationField),
              enteredPath == destination.path else {
            throw SyncError("The save panel did not accept the session folder path. It remains open for manual completion.")
        }
        try postKey(36)

        guard let button = try await saveButton(in: journal, after: locationField) else {
            throw SyncError("The save panel did not accept the session folder. It remains open; select the folder manually and finish the export.")
        }
        try Task.checkCancellation()
        guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            throw SyncError("Journal Sync could not activate the export save button. The panel remains open for manual completion.")
        }
    }

    private static func waitForGoToFolderField(
        system: AXUIElement,
        previousFocus: AXUIElement
    ) async throws -> AXUIElement? {
        for _ in 0..<50 {
            try Task.checkCancellation()
            let field: AXUIElement? = attribute(kAXFocusedUIElementAttribute, of: system)
            if let field,
               attribute(kAXRoleAttribute, of: field) as String? == "AXTextField",
               !CFEqual(previousFocus, field) {
                return field
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private static func saveButton(in journal: AXUIElement, after field: AXUIElement? = nil) async throws -> AXUIElement? {
        for _ in 0..<50 {
            try Task.checkCancellation()
            let system = AXUIElementCreateSystemWide()
            let windows = activeWindows(in: journal, system: system)
            let button = windows.lazy
                .compactMap { firstDescendant(in: $0, matching: isSaveButton) }
                .first
            if let button {
                if let field {
                    let focused: AXUIElement? = attribute(kAXFocusedUIElementAttribute, of: system)
                    if let focused, CFEqual(focused, field) {
                        try await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                }
                return button
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private static func activeWindows(in journal: AXUIElement, system: AXUIElement) -> [AXUIElement] {
        var applications = [journal]
        let focusedApplication: AXUIElement? = attribute(kAXFocusedApplicationAttribute, of: system)
        if let focusedApplication {
            applications.insert(focusedApplication, at: 0)
        }
        return applications.flatMap { app -> [AXUIElement] in
            let windows: [AXUIElement]? = attribute(kAXWindowsAttribute, of: app)
            let focused: AXUIElement? = attribute(kAXFocusedWindowAttribute, of: app)
            return ([focused].compactMap { $0 } + (windows ?? []))
        }
    }

    private static func isSaveButton(_ element: AXUIElement) -> Bool {
        guard attribute(kAXRoleAttribute, of: element) as String? == "AXButton",
              attribute(kAXEnabledAttribute, of: element) as Bool? == true,
              let title: String = attribute(kAXTitleAttribute, of: element) else {
            return false
        }
        return ["Save", "Save…", "Save...", "Export", "Export…", "Export..."].contains(title)
    }

    private static func firstDescendant(
        in element: AXUIElement,
        depth: Int = 0,
        matching predicate: (AXUIElement) -> Bool
    ) -> AXUIElement? {
        guard depth < 12 else { return nil }
        if predicate(element) { return element }
        for child in children(of: element) {
            if let match = firstDescendant(in: child, depth: depth + 1, matching: predicate) {
                return match
            }
        }
        return nil
    }

    private static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags = []) throws {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            throw SyncError("Journal Sync could not send a keyboard action to the export save panel.")
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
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
