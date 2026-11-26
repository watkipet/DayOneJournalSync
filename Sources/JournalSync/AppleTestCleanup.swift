import AppKit
import ApplicationServices

enum AppleTestCleanup {
    @MainActor
    static func remove(marker: String) throws {
        let parts = marker.split(separator: " ")
        guard parts.count == 4, parts[0] == "JournalSync", parts[1] == "E2E",
              UUID(uuidString: String(parts[2])) != nil, ["DAY-ONE", "APPLE"].contains(String(parts[3])) else {
            throw SyncError("Accessibility cleanup accepts only a generated live test marker.")
        }
        guard AXIsProcessTrusted() else { throw SyncError("Allow Accessibility to use the live-test cleanup helper.") }
        guard try run("/usr/bin/open", ["-b", "com.apple.journal"]) == 0 else {
            throw SyncError("Could not open Journal for test cleanup.")
        }

        print("Bring the test entry into view in Journal within 20 seconds: \(marker)")
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == "com.apple.journal" {
                let app = AXUIElementCreateApplication(front.processIdentifier)
                if let window = axElement(attribute(kAXFocusedWindowAttribute, app)) {
                    let found = scan(window, marker: marker, depth: 0)
                    if found.textControls.count == 1, let control = found.textControls.first {
                        if let delete = actions(of: control).first(where: { ["Delete", "AXDelete"].contains($0) }),
                           AXUIElementPerformAction(control, delete as CFString) == .success {
                            print("Delete requested for the marked test entry. Confirm in Journal if it asks.")
                            return
                        }
                    }
                    if found.candidates.count == 1 {
                        try openDeleteMenu(attachedTo: found.candidates[0])
                        return
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        throw SyncError("Could not confirm a unique, visible test entry and its More button. Use Journal’s More → Delete on the exact marker.")
    }

    private struct Match {
        var markerFound = false
        var buttons: [AXUIElement] = []
        var textControls: [AXUIElement] = []
        var candidates: [AXUIElement] = []
    }

    private static func scan(_ element: AXUIElement, marker: String, depth: Int) -> Match {
        guard depth < 18 else { return Match() }
        let role = (attribute(kAXRoleAttribute, element) as? String) ?? ""
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
            .compactMap { attribute($0, element) as? String }
        let isEntryText = ["AXStaticText", "AXTextArea", "AXHeading"].contains(role)
        var found = Match(markerFound: isEntryText && labels.contains(marker))
        if role == "AXTextArea", labels.contains("Journal Text"), labels.contains(marker) {
            found.textControls.append(element)
        }
        if ["AXButton", "AXMenuButton", "AXPopUpButton"].contains(role),
           labels.contains(where: { ["More", "More Actions", "More Options"].contains($0) }) {
            found.buttons.append(element)
        }
        for child in (children(element) ?? []).prefix(100) {
            let subtree = scan(child, marker: marker, depth: depth + 1)
            found.markerFound = found.markerFound || subtree.markerFound
            found.buttons.append(contentsOf: subtree.buttons)
            found.textControls.append(contentsOf: subtree.textControls)
            found.candidates.append(contentsOf: subtree.candidates)
        }
        if found.candidates.isEmpty, found.markerFound, found.buttons.count == 1,
           ["AXRow", "AXCell", "AXListItem"].contains(role) ||
                (role == "AXGroup" && labels.contains(marker)) {
            found.candidates = found.buttons
        }
        return found
    }

    private static func openDeleteMenu(attachedTo button: AXUIElement) throws {
        guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            throw SyncError("Journal did not open the test entry’s More menu.")
        }
        for _ in 0..<15 {
            var candidates = children(button) ?? []
            if let menu = axElement(attribute("AXShownMenuUIElement", button)) {
                candidates.append(menu)
            }
            let actions = candidates.filter { (attribute(kAXRoleAttribute, $0) as? String) == "AXMenu" }
                .flatMap { children($0) ?? [] }
                .filter { action in
                    (attribute(kAXRoleAttribute, action) as? String) == "AXMenuItem" &&
                    ["Delete", "Delete…", "Delete..."].contains(attribute(kAXTitleAttribute, action) as? String ?? "")
                }
            if let action = actions.first, actions.allSatisfy({ CFEqual($0, action) }),
               AXUIElementPerformAction(action, kAXPressAction as CFString) == .success {
                print("Delete requested for the marked test entry. Confirm in Journal if it asks.")
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw SyncError("Journal did not expose an attached Delete action for that entry. Use its open More menu to finish.")
    }

    private static func actions(of element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement]? {
        attribute(kAXChildrenAttribute, element) as? [AXUIElement]
    }

    private static func axElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func attribute(_ key: String, _ element: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }
}
