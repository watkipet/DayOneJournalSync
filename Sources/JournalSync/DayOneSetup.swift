import AppKit

enum DayOneHelperDownload {
    private static let release = "https://github.com/Automattic/DayOne-Cli/releases/download/v0.23.1/"

    static func install(in store: Store) async throws -> String {
        #if arch(arm64)
        let name = "dayone-darwin-arm64"
        let length = 37_903_200
        let sha256 = "24425f5474e8e31ad05faf409c9e742d8e1099a14065cc5181189046d9590eb3"
        #else
        let name = "dayone-darwin-x64"
        let length = 16_276_160
        let sha256 = "aefc82c15cee070f183cf015f8695f86dc35955559cf440007c2deca60c30fd7"
        #endif
        let url = URL(string: release + name)!
        let (file, download) = try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 120))
        defer { try? FileManager.default.removeItem(at: file) }
        guard (download as? HTTPURLResponse)?.statusCode == 200, download.url?.scheme == "https",
              ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(download.url?.host ?? ""),
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == length,
              digest(try Data(contentsOf: file, options: .mappedIfSafe)) == sha256 else {
            throw SyncError("The Day One helper download failed its integrity check.")
        }
        let folder = store.root.appendingPathComponent("account-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("dayone-0.23.1")
        try Data(contentsOf: file).write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.path)
        return destination.path
    }
}

@MainActor
struct DayOneSetup {
    let store: Store

    func connect() async throws -> Bool {
        let saved = try store.locked { try Preferences.load(from: store.root) }
        guard let executable = try await helper(preferences: saved) else { return false }
        let account = DayOneAccount(executable: executable, journal: "", profile: saved.dayOneAccountProfile)
        if !(await Task.detached { account.isSignedIn(store: store) }.value) {
            guard let fields = credentials() else { return false }
            try await Task.detached { try account.signIn(email: fields.email, password: fields.password) }.value
        }
        if !(await Task.detached { account.keyIsInKeychain(store: store) }.value) {
            let key = encryptionKey()
            if key.cancelled { return false }
            if let value = key.value {
                try await Task.detached { try account.saveEncryptionKey(value, store: store) }.value
            }
        }
        let choices = try await Task.detached { try account.journals(store: store) }.value
        guard !choices.isEmpty else { throw SyncError("Create a journal in Day One, then reconnect to select it.") }
        guard let journal = select(choices, current: saved.dayOneAccountJournal) else { return false }

        try store.locked {
            var settings = try Preferences.load(from: store.root)
            guard settings.dayOneAccountCLI == saved.dayOneAccountCLI,
                  settings.dayOneAccountProfile == saved.dayOneAccountProfile,
                  settings.dayOneAccountJournal == saved.dayOneAccountJournal else {
                throw SyncError("The Day One account settings changed during setup. Reopen setup and try again.")
            }
            settings.dayOneAccountCLI = executable
            settings.dayOneAccountJournal = journal.id
            try settings.save(to: store.root)
        }
        return true
    }

    private func helper(preferences: Preferences) async throws -> String? {
        if let existing = DayOneAccount.availableCLI(preferences) {
            let account = DayOneAccount(executable: existing, journal: "", profile: preferences.dayOneAccountProfile)
            if await Task.detached(operation: { account.supportsAccountSetup(store: store) }).value {
                return existing
            }
        }
        let prompt = dialog("Install the Day One account helper",
                            "Journal Sync uses Automattic’s official helper to sign in and access your selected journal.")
        prompt.addButton(withTitle: "Download Helper")
        prompt.addButton(withTitle: "Choose File…")
        prompt.addButton(withTitle: "Cancel")
        switch prompt.runModal() {
        case .alertFirstButtonReturn:
            return try await DayOneHelperDownload.install(in: store)
        case .alertSecondButtonReturn:
            let picker = NSOpenPanel()
            picker.allowsMultipleSelection = false
            picker.canChooseDirectories = false
            picker.message = "Choose an installed copy of Automattic’s official Day One account CLI."
            guard picker.runModal() == .OK, let file = picker.url else { return nil }
            guard FileManager.default.isExecutableFile(atPath: file.path) else {
                throw SyncError("This file is not an executable Day One helper. Use Download Helper to install the official binary.")
            }
            let account = DayOneAccount(executable: file.path, journal: "", profile: preferences.dayOneAccountProfile)
            guard await Task.detached(operation: { account.supportsAccountSetup(store: store) }).value else {
                throw SyncError("This executable does not expose the official account setup interface.")
            }
            return file.path
        default:
            return nil
        }
    }

    private func credentials() -> (email: String, password: String)? {
        let alert = dialog("Connect to Day One", "Use the email and password for your Day One account.")
        let email = NSTextField()
        email.placeholderString = "Day One email"
        let password = NSSecureTextField()
        password.placeholderString = "Day One password"
        email.nextKeyView = password
        alert.accessoryView = form([email, password])
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .informational
        alert.window.initialFirstResponder = email
        defer { password.stringValue = "" }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return (email.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), password.stringValue)
    }

    private func encryptionKey() -> (value: String?, cancelled: Bool) {
        let alert = dialog("Unlock encrypted Day One entries",
                           "If this journal is encrypted, enter its encryption key. The official helper uses your login Keychain. macOS may ask you to grant access.")
        let field = NSSecureTextField()
        field.placeholderString = "Day One encryption key"
        alert.accessoryView = form([field])
        alert.addButton(withTitle: "Save Key")
        alert.addButton(withTitle: "Continue Without Key")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        defer { field.stringValue = "" }
        switch alert.runModal() {
        case .alertFirstButtonReturn: return (field.stringValue, false)
        case .alertSecondButtonReturn: return (nil, false)
        default: return (nil, true)
        }
    }

    private func select(_ journals: [DayOneAccount.JournalChoice], current: String?) -> DayOneAccount.JournalChoice? {
        let alert = dialog("Choose a Day One journal", "Only the selected journal will be imported by Journal Sync.")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        for journal in journals {
            let duplicate = journals.filter { $0.name == journal.name }.count > 1
            let title = duplicate ? "\(journal.name) · \(journal.id.suffix(6))" : journal.name
            let option = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            picker.menu?.addItem(option)
        }
        if let index = journals.firstIndex(where: { $0.id == current }) { picker.selectItem(at: index) }
        alert.accessoryView = picker
        alert.addButton(withTitle: "Connect Journal")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, journals.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return journals[picker.indexOfSelectedItem]
    }

    private func dialog(_ title: String, _ detail: String) -> NSAlert {
        NSApplication.shared.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        return alert
    }

    private func form(_ fields: [NSTextField]) -> NSView {
        let size = CGFloat(fields.count * 34)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: size))
        for (index, field) in fields.reversed().enumerated() {
            field.frame = NSRect(x: 0, y: CGFloat(index * 34), width: 320, height: 26)
            view.addSubview(field)
        }
        return view
    }
}
