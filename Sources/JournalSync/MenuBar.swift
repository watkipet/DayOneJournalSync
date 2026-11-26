import AppKit
import UserNotifications

@MainActor
final class MenuBar: NSObject {
    private let store: Store
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var timer: Timer?
    private var syncTimer: Timer?
    private var review: ReviewState?
    private var preferences = Preferences()
    private var activeProcess: Process?
    private var showingMenu = false
    private var sendingNotification = false
    private var settingUp = false
    private var foregroundLaunch = false

    init(store: Store) {
        self.store = store
        super.init()
        item.button?.imagePosition = .imageLeft
    }

    func run(showWelcome: Bool = false, backgroundSync: Bool = false) {
        foregroundLaunch = showWelcome
        let app = NSApplication.shared
        app.delegate = self
        app.setActivationPolicy(.accessory)
        refresh()
        timer = Timer.scheduledTimer(timeInterval: 5, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
        if backgroundSync {
            syncTimer = Timer.scheduledTimer(timeInterval: 60, target: self, selector: #selector(backgroundTick), userInfo: nil, repeats: true)
            backgroundTick()
        }
        if showWelcome { Task { @MainActor in welcome() } }
        app.run()
    }

    private func welcome() {
        guard !settingUp else { return }
        let welcome = NSAlert()
        welcome.messageText = "Journal Sync"
        welcome.informativeText = "Connect your journal apps and start the service. You can change these options from the Journal Sync menu."
        welcome.addButton(withTitle: "Connect Day One…")
        welcome.addButton(withTitle: "Set Up Apple Journal…")
        welcome.addButton(withTitle: "Start at Login")
        welcome.addButton(withTitle: "Close")
        NSApplication.shared.activate()
        switch welcome.runModal() {
        case .alertFirstButtonReturn: connectDayOne()
        case .alertSecondButtonReturn: setupAppleShortcut()
        case .alertThirdButtonReturn: startAtLogin()
        default:
            if foregroundLaunch { NSApplication.shared.terminate(nil) }
        }
    }

    private func startAtLogin() {
        do {
            try store.locked {
                var settings = try Preferences.load(from: store.root)
                settings.menuBar = true
                try settings.save(to: store.root)
            }
            let agent = LaunchAgent(home: FileManager.default.homeDirectoryForCurrentUser)
            try agent.enable(store: store)
            if foregroundLaunch { NSApplication.shared.terminate(nil) }
        } catch {
            alert("Could not start Journal Sync", error.localizedDescription)
            if foregroundLaunch { welcome() }
        }
    }

    @objc private func connectDayOne() {
        guard !settingUp else { return }
        settingUp = true
        Task { @MainActor in
            do {
                if try await DayOneSetup(store: store).connect() {
                    alert("Day One is connected", "Journal Sync will use your selected journal the next time it runs.")
                    refresh()
                }
            } catch {
                alert("Day One setup needs attention", error.localizedDescription)
            }
            settingUp = false
            if foregroundLaunch { welcome() }
        }
    }

    @objc private func setupAppleShortcut() {
        let shortcutName = Preferences.journalSyncShortcutName
        let bundled = Bundle.main.resourceURL?.appendingPathComponent(shortcutName + ".shortcut")
        let file = bundled.flatMap { FileManager.default.isReadableFile(atPath: $0.path) ? $0 : nil }
        let notice = NSAlert()
        notice.messageText = "Connect Apple Journal"
        if file != nil {
            notice.informativeText = "Install the Journal Sync Shortcut once in Shortcuts. macOS will let you review it and approve access to Journal."
            notice.addButton(withTitle: "Install Bundled Shortcut…")
        } else {
            notice.informativeText = "If “\(shortcutName)” is already in Shortcuts, choose Use Installed Shortcut to connect it. You can also import and review Apple Journal exports without a creation Shortcut."
        }
        notice.addButton(withTitle: "Use Installed Shortcut…")
        notice.addButton(withTitle: "Done")
        NSApplication.shared.activate()
        let choice = notice.runModal()
        if let file, choice == .alertFirstButtonReturn {
            do {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                guard try handle.read(upToCount: 4) == Data("AEA1".utf8), NSWorkspace.shared.open(file) else {
                    throw SyncError("The bundled Shortcut could not be opened in Apple Shortcuts.")
                }
                alert("Approve the import in Shortcuts", "After it appears in your shortcuts, return here and choose Use Installed Shortcut.")
            } catch {
                alert("Could not open the Shortcut", error.localizedDescription)
            }
        } else if choice == (file == nil ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
            configureAppleShortcut()
        }
        if foregroundLaunch { welcome() }
    }

    private func configureAppleShortcut() {
        let setup = NSAlert()
        setup.messageText = "Use an installed Shortcut"
        setup.informativeText = "Enter the name shown in Apple Shortcuts. Journal Sync runs it when you approve creating an entry."
        let name = NSTextField(string: preferences.appleShortcut ?? Preferences.journalSyncShortcutName)
        name.frame = NSRect(x: 0, y: 0, width: 320, height: 26)
        setup.accessoryView = name
        setup.addButton(withTitle: "Use Shortcut")
        setup.addButton(withTitle: "Cancel")
        guard setup.runModal() == .alertFirstButtonReturn else { return }
        let expected = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expected.isEmpty, !expected.hasPrefix("-"), !expected.contains("\n") else {
            alert("Enter a Shortcut name", "Use the exact name shown in Apple Shortcuts.")
            return
        }
        do {
            let output = store.root.appendingPathComponent(".shortcuts-\(UUID().uuidString)")
            try Data().write(to: output)
            defer { try? FileManager.default.removeItem(at: output) }
            let handle = try FileHandle(forWritingTo: output)
            defer { try? handle.close() }
            let status = try JournalSync.run("/usr/bin/shortcuts", ["list"], quiet: true, output: handle, timeout: 10)
            guard status == 0, try String(contentsOf: output, encoding: .utf8).split(whereSeparator: \.isNewline).contains(Substring(expected)) else {
                throw SyncError("The installed Shortcut could not be verified. Finish importing it in Shortcuts and check its displayed name.")
            }
            try store.locked {
                var settings = try Preferences.load(from: store.root)
                settings.appleShortcut = expected
                try settings.save(to: store.root)
            }
            refresh()
        } catch {
            alert("Apple Journal setup needs attention", error.localizedDescription)
        }
    }

    @objc private func refresh() {
        preferences = (try? Preferences.load(from: store.root)) ?? Preferences()
        review = ReviewState.load(from: store.root)
        notifyIfNeeded()
        item.isVisible = preferences.menuBar
        guard preferences.menuBar else { return }

        let entries = review?.items ?? []
        let issues = review?.compatibility ?? []
        let attention = !issues.isEmpty || entries.contains { $0.kind != .awaitingExport }
        item.button?.image = NSImage(systemSymbolName: "book.closed", accessibilityDescription: "Journal Sync")
        item.button?.title = attention ? "!" : ""
        item.button?.toolTip = attention ? "Journal Sync needs review" : "Journal Sync"
        if !showingMenu { item.menu = makeMenu(entries: entries, issues: issues) }
    }

    private func notifyIfNeeded() {
        let marker = store.root.appendingPathComponent(".review-notified")
        guard let revision = review?.notificationRevision else {
            if review != nil && FileManager.default.fileExists(atPath: marker.path) {
                try? FileManager.default.removeItem(at: marker)
            }
            return
        }
        guard preferences.notifications, Bundle.main.bundleIdentifier == "com.dayonejournalsync.app",
              !sendingNotification, (try? String(contentsOf: marker, encoding: .utf8)) != revision else { return }

        sendingNotification = true
        Task { @MainActor in
            defer { sendingNotification = false }
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            do {
                if status == .notDetermined {
                    guard try await center.requestAuthorization(options: [.alert]) else { return }
                } else {
                    guard status == .authorized || status == .provisional else { return }
                }
                guard (try Preferences.load(from: store.root)).notifications,
                      ReviewState.load(from: store.root)?.notificationRevision == revision else { return }
                let content = UNMutableNotificationContent()
                content.title = "Journal Sync"
                content.body = review?.items.contains(where: { $0.kind == .checkApple }) == true
                    ? "Check Apple Journal. Import a fresh export to confirm pending entries."
                    : "Review pending changes or compatibility in the Journal Sync menu."
                try await center.add(UNNotificationRequest(identifier: "journal-sync-review", content: content, trigger: nil))
                try Data(revision.utf8).write(to: marker, options: .atomic)
            } catch {
                FileHandle.standardError.write(Data("Could not deliver the Journal Sync notification.\n".utf8))
            }
        }
    }

    private func makeMenu(entries: [ReviewState.Item], issues: [String]) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        if entries.isEmpty && issues.isEmpty {
            add("No pending Journal changes", to: menu)
        }
        for issue in issues {
            add(issue, to: menu)
        }
        for entry in entries {
            let title = entry.title.replacingOccurrences(of: "\n", with: " ")
            switch entry.kind {
            case .create:
                add("Add “\(title)”…", action: #selector(reviewAdd(_:)), id: entry.id, to: menu)
            case .edit:
                add("Review edit to “\(title)”…", action: #selector(reviewEdit(_:)), id: entry.id, to: menu)
            case .dayOneCreate:
                add("Add “\(title)” to Day One…", action: #selector(reviewDayOneAdd(_:)), id: entry.id, to: menu)
            case .dayOneEdit:
                add("Review Day One edit to “\(title)”…", action: #selector(reviewDayOneEdit(_:)), id: entry.id, to: menu)
            case .dayOneReview:
                add("Review Day One changes to “\(title)”…", action: #selector(reviewDayOneOther(_:)), id: entry.id, to: menu)
            case .conflict:
                add("Resolve conflict for “\(title)”…", action: #selector(reviewConflict(_:)), id: entry.id, to: menu)
            case .review:
                add("Review changes to “\(title)”…", action: #selector(reviewOther(_:)), id: entry.id, to: menu)
            case .awaitingExport:
                add("Awaiting export and link for “\(title)”", to: menu)
            case .checkApple:
                add("Check Apple Journal for “\(title)”…", action: #selector(reviewAppleCreation(_:)), to: menu)
            }
        }
        menu.addItem(.separator())
        add("Connect Day One…", action: #selector(connectDayOne), to: menu)
        add("Set Up Apple Journal…", action: #selector(setupAppleShortcut), to: menu)
        add("Open Journal Export…", action: #selector(exportJournal), to: menu)
        add("Import Apple Journal Export…", action: #selector(importApple), to: menu)
        add("Import Day One Export…", action: #selector(importDayOne), to: menu)
        add("Link Existing Entries…", action: #selector(linkEntries), to: menu)
        add("Sync Now", action: #selector(syncNow), to: menu)
        add("Last Sync…", action: #selector(showLastSync), to: menu)
        let notifications = add("Notifications", action: #selector(toggleNotifications), to: menu)
        notifications.state = preferences.notifications ? .on : .off
        add("Hide Menu Bar Icon", action: #selector(hideIcon), to: menu)
        return menu
    }

    @discardableResult
    private func add(_ title: String, action: Selector? = nil, id: String? = nil, to menu: NSMenu) -> NSMenuItem {
        let option = NSMenuItem(title: title, action: action, keyEquivalent: "")
        option.target = self
        option.representedObject = id
        option.isEnabled = action != nil
        menu.addItem(option)
        return option
    }

    @objc private func reviewAdd(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        guard let shortcut = preferences.appleShortcut else {
            alert("Set up a Journal Shortcut",
                  "Configure an Apple Journal Create Entry shortcut first. See the Shortcuts section of the project README.")
            return
        }
        if confirm(sender.title, "Run “\(shortcut)” to create an entry in Journal? A fresh export will let Journal Sync confirm the copy.", button: "Run Shortcut") {
            launch(["create-apple", id])
        }
    }

    @objc private func reviewAppleCreation(_ sender: NSMenuItem) {
        let dialog = NSAlert()
        dialog.messageText = sender.title
        dialog.informativeText = "The entry may already be saved. Export Apple Journal and import the new export to confirm it. If there are multiple possible matches, choose the correct copy in Link Existing Entries."
        dialog.addButton(withTitle: "Open Journal Export")
        dialog.addButton(withTitle: "Import Export…")
        dialog.addButton(withTitle: "Close")
        NSApplication.shared.activate()
        switch dialog.runModal() {
        case .alertFirstButtonReturn: exportJournal()
        case .alertSecondButtonReturn: importApple()
        default: break
        }
    }

    @objc private func reviewDayOneAdd(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        guard let journal = preferences.dayOneAccountJournal ?? preferences.dayOneJournal else {
            alert("Choose a Day One journal", "Run journal-sync settings day-one-journal NAME before creating the entry.")
            return
        }
        if confirm(sender.title, "Create a new entry in “\(journal)” using the Day One CLI? Export and link the created copy afterward.", button: "Create Entry") {
            launch(["create-day-one", id])
        }
    }

    @objc private func reviewEdit(_ sender: NSMenuItem) { reviewBodyEdit(sender, platform: .apple) }
    @objc private func reviewDayOneEdit(_ sender: NSMenuItem) { reviewBodyEdit(sender, platform: .dayOne) }

    private func reviewBodyEdit(_ sender: NSMenuItem, platform: Platform) {
        guard let id = sender.representedObject as? String else { return }
        let app = platform == .apple ? "Journal" : "Day One"
        let accountEdit = platform == .dayOne && preferences.dayOneAccountJournal != nil
        let detail = accountEdit
            ? "Apply this Day One body change through the account CLI if signed in. If the account adapter is unavailable, Day One opens for a selected-body edit."
            : "\(app) will open. In the intended entry, select the entire body within 20 seconds. The helper checks that the text still matches the last export before replacing it with plain text."
        if confirm(sender.title, detail, button: "Apply to \(app)") {
            launch(["apply-body", platform.rawValue, id])
        }
    }

    @objc private func reviewConflict(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        do {
            let conflict = try store.locked { try Engine(store).conflict(id) }
            let dialog = MergeWindow(title: sender.title, conflict: conflict)
            if let text = dialog.run() {
                try store.locked {
                    let engine = try Engine(store)
                    try engine.mergeBody(id, revision: conflict.revision, text: text)
                    try store.save(engine.document)
                    try publishReview(in: store)
                }
                refresh()
            }
        } catch {
            alert("Could not finish the merge", error.localizedDescription)
        }
    }

    @objc private func reviewOther(_ sender: NSMenuItem) {
        alert(sender.title, "Review the proposed changes with journal-sync proposals apple-journal. Title, dates, formatting and media can be edited directly in Journal.")
    }

    @objc private func reviewDayOneOther(_ sender: NSMenuItem) {
        alert(sender.title, "Review the proposed changes with journal-sync proposals day-one and apply them to the intended entry in Day One.")
    }

    @objc private func importApple() { importSnapshot(.apple) }
    @objc private func importDayOne() { importSnapshot(.dayOne) }
    @objc private func syncNow() { launch(["sync"]) }
    @objc private func backgroundTick() { launch(["agent-tick"], background: true) }

    @objc private func showLastSync() {
        let history = SyncReport.history(in: store.root)
        guard let report = history.last(where: { !$0.automatic }) ?? history.last else {
            alert("No sync report yet", "Choose Sync Now to check both journals.")
            return
        }
        alert("Last Sync", report.finishedAt.formatted(date: .abbreviated, time: .shortened) + "\n\n" + report.summary)
    }

    private func importSnapshot(_ platform: Platform) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = platform == .dayOne
        picker.allowsMultipleSelection = false
        picker.message = "Choose the completed export."
        NSApplication.shared.activate()
        guard picker.runModal() == .OK, let file = picker.url else { return }
        launch(["import-export", platform.rawValue, file.path])
    }

    @objc private func linkEntries() {
        do {
            let choices = try store.locked {
                let engine = try Engine(store)
                return (engine.unlinkedEntries(for: .dayOne), engine.unlinkedEntries(for: .apple))
            }
            guard !choices.0.isEmpty, !choices.1.isEmpty else {
                alert("No unlinked pair available", "Import entries from both journals before linking them.")
                return
            }
            let dialog = NSAlert()
            dialog.messageText = "Link copies of an entry"
            dialog.informativeText = "Choose the Day One copy first and the Apple Journal copy second. Check the titles and dates before linking."
            let selectors = NSStackView()
            selectors.orientation = .vertical
            selectors.alignment = .leading
            for label in ["Day One", "Apple Journal"] {
                selectors.addArrangedSubview(NSTextField(labelWithString: label))
                let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 410, height: 26))
                let entries = label == "Day One" ? choices.0 : choices.1
                picker.addItems(withTitles: entries.map(\.label))
                selectors.addArrangedSubview(picker)
                picker.widthAnchor.constraint(equalToConstant: 410).isActive = true
            }
            dialog.accessoryView = selectors
            dialog.addButton(withTitle: "Link Copies")
            dialog.addButton(withTitle: "Cancel")
            NSApplication.shared.activate()
            let pickers = selectors.arrangedSubviews.compactMap { $0 as? NSPopUpButton }
            guard dialog.runModal() == .alertFirstButtonReturn, pickers.count == 2,
                  choices.0.indices.contains(pickers[0].indexOfSelectedItem),
                  choices.1.indices.contains(pickers[1].indexOfSelectedItem) else { return }
            launch(["link", choices.0[pickers[0].indexOfSelectedItem].id, choices.1[pickers[1].indexOfSelectedItem].id])
        } catch {
            alert("Could not load unlinked entries", error.localizedDescription)
        }
    }

    @objc private func exportJournal() { launch(["export-apple"]) }
    @objc private func toggleNotifications() { set("notifications", preferences.notifications ? "off" : "on") }
    @objc private func hideIcon() { set("menu-bar", "off") }

    private func set(_ setting: String, _ value: String) {
        do {
            try store.locked {
                var settings = try Preferences.load(from: store.root)
                if setting == "notifications" { settings.notifications = value == "on" }
                if setting == "menu-bar" { settings.menuBar = value == "on" }
                try settings.save(to: store.root)
            }
            refresh()
        } catch {
            alert("Could not save settings", error.localizedDescription)
        }
    }

    private func launch(_ arguments: [String], background: Bool = false) {
        guard activeProcess == nil else {
            if !background {
                alert("Journal Sync is waiting for another action", "Finish the first action before starting a new one.")
            }
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        process.arguments = ["--root", store.root.path] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = background ? FileHandle.standardError : FileHandle.nullDevice
        let startedAt = Date()
        process.terminationHandler = { [weak self] finished in
            let success = finished.terminationStatus == 0
            Task { @MainActor in
                guard let self else { return }
                self.activeProcess = nil
                self.refresh()
                if arguments == ["sync"] {
                    let report = SyncReport.history(in: self.store.root).last {
                        !$0.automatic && $0.startedAt >= startedAt
                    }
                    self.alert(success ? "Sync check complete" : "Sync check needs attention",
                               report?.summary ?? "Journal Sync could not record this check. Review the menu for connection or compatibility issues.")
                } else if !success && !background {
                    self.alert("Journal action needs attention", "Open the Journal Sync menu and check the pending action before trying again.")
                }
            }
        }
        do {
            activeProcess = process
            try process.run()
        } catch {
            activeProcess = nil
            if background {
                FileHandle.standardError.write(Data("Could not start the background sync: \(error.localizedDescription)\n".utf8))
            } else {
                alert("Could not start Journal action", error.localizedDescription)
            }
        }
    }

    private func confirm(_ title: String, _ detail: String, button: String) -> Bool {
        let choice = NSAlert()
        choice.messageText = title
        choice.informativeText = detail
        choice.addButton(withTitle: button)
        choice.addButton(withTitle: "Cancel")
        // Return and Escape keep Cancel as the default for a journal write.
        choice.buttons[0].keyEquivalent = ""
        choice.buttons[1].keyEquivalent = "\u{1b}"
        NSApplication.shared.activate()
        return choice.runModal() == .alertFirstButtonReturn
    }

    private func alert(_ title: String, _ detail: String) {
        let notice = NSAlert()
        notice.messageText = title
        notice.informativeText = detail
        NSApplication.shared.activate()
        notice.runModal()
    }
}

extension MenuBar: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) { showingMenu = true }
    func menuDidClose(_ menu: NSMenu) { showingMenu = false }
}

extension MenuBar: NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        welcome()
        return false
    }
}
