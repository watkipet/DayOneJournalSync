import AppKit

@MainActor
final class SyncWindow: NSObject {
    private let store: Store
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
    private let rows = NSStackView()
    private let accessibilityButton = NSButton(title: "Open Accessibility Settings", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "Get fresh exports from both apps to review changes.")
    private let continueButton = NSButton(title: "Choose Saved Export…", target: nil, action: nil)
    private let copyFolderButton = NSButton(title: "Copy Export Folder Path", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel Export Session", target: nil, action: nil)
    private var preferences = Preferences()
    private var activeProcess: Process?
    private var exportTask: Task<Void, Never>?
    private var requestedExportAccessibility = false
    private var awaitingExport: Platform?
    private var dayOneExport: URL?
    private var sessionID = UUID()
    private var exportWorkspace: URL?
    private var exportAutomationFailed = false

    init(store: Store) {
        self.store = store
        super.init()
    }

    func run() {
        let app = NSApplication.shared
        app.delegate = self
        app.setActivationPolicy(.regular)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Journal Sync", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        let mainMenu = NSMenu()
        mainMenu.addItem(appItem)
        app.mainMenu = mainMenu

        window.title = "Journal Sync"
        window.isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: "Journal Sync")
        title.font = .systemFont(ofSize: 27, weight: .semibold)
        status.textColor = .secondaryLabelColor
        let sync = button("Sync", #selector(syncNow))
        sync.bezelColor = .controlAccentColor
        let toolbar = NSStackView(views: [sync, button("Choose Export Files…", #selector(chooseExports)),
                                          button("Link Existing Entries…", #selector(linkEntries)),
                                          button("Set Up Apple Journal…", #selector(setupAppleShortcut))])
        toolbar.spacing = 8
        continueButton.target = self
        continueButton.action = #selector(chooseSavedExport)
        cancelButton.target = self
        cancelButton.action = #selector(cancelExportSession)
        copyFolderButton.target = self
        copyFolderButton.action = #selector(copyExportPath)
        accessibilityButton.target = self
        accessibilityButton.action = #selector(openAccessibilitySettings)
        accessibilityButton.isHidden = true
        let sessionControls = NSStackView(views: [accessibilityButton, copyFolderButton, continueButton, cancelButton])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        rows.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(rows)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = content
        let divider = NSBox()
        divider.boxType = .separator
        let stack = NSStackView(views: [title, toolbar, status, sessionControls, divider, scroll])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(stack)
        if let host = window.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                stack.topAnchor.constraint(equalTo: host.topAnchor),
                stack.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 680),
                content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                rows.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                rows.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor),
                rows.topAnchor.constraint(equalTo: content.topAnchor),
                rows.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
        window.contentMinSize = NSSize(width: 680, height: 420)
        window.minSize = NSSize(width: 680, height: 460)
        window.setContentSize(NSSize(width: 900, height: 620))
        refresh()
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate()
        app.run()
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

    private func refresh() {
        preferences = (try? Preferences.load(from: store.root)) ?? Preferences()
        let review = ReviewState.load(from: store.root)
        let items = review?.items ?? []
        continueButton.isHidden = awaitingExport == nil
        cancelButton.isHidden = awaitingExport == nil
        copyFolderButton.isHidden = awaitingExport == nil || exportWorkspace == nil
        for view in rows.arrangedSubviews {
            rows.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let heading = NSTextField(labelWithString: "Review changes")
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        rows.addArrangedSubview(heading)
        for issue in review?.compatibility ?? [] {
            rows.addArrangedSubview(NSTextField(wrappingLabelWithString: issue))
        }
        if items.isEmpty {
            rows.addArrangedSubview(NSTextField(labelWithString: "No changes awaiting review."))
        }
        for item in items {
            let title = item.title.replacingOccurrences(of: "\n", with: " ")
            let action: Selector
            let label: String
            switch item.kind {
            case .create: (label, action) = ("Add to Apple Journal", #selector(reviewAdd(_:)))
            case .edit: (label, action) = ("Review Apple Journal edit", #selector(reviewEdit(_:)))
            case .dayOneCreate: (label, action) = ("Add to Day One", #selector(reviewDayOneAdd(_:)))
            case .dayOneEdit: (label, action) = ("Review Day One edit", #selector(reviewDayOneEdit(_:)))
            case .dayOneReview: (label, action) = ("Review Day One changes", #selector(reviewDayOneOther(_:)))
            case .conflict: (label, action) = ("Resolve conflict", #selector(reviewConflict(_:)))
            case .review: (label, action) = ("Review Apple Journal changes", #selector(reviewOther(_:)))
            case .awaitingExport: (label, action) = ("Check Day One", #selector(reviewDayOneCreation(_:)))
            case .checkApple: (label, action) = ("Check Apple Journal", #selector(reviewAppleCreation(_:)))
            }
            let entryButton = button("\(label) — \(title)", action, id: item.id)
            entryButton.isEnabled = awaitingExport == nil && activeProcess == nil
            rows.addArrangedSubview(entryButton)
        }
    }

    private func button(_ title: String, _ action: Selector, id: String? = nil) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        if let id { button.identifier = NSUserInterfaceItemIdentifier(id) }
        return button
    }

    @objc private func reviewAdd(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        guard let shortcut = preferences.appleShortcut else {
            alert("Set up a Journal Shortcut",
                  "Configure an Apple Journal Create Entry shortcut first. See the Shortcuts section of the project README.")
            return
        }
        if confirm(sender.title, "Run “\(shortcut)” to create an entry in Journal? A fresh export will let Journal Sync confirm the copy.", button: "Run Shortcut") {
            launch(["create-apple", id])
        }
    }

    @objc private func reviewAppleCreation(_ sender: NSButton) {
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

    @objc private func reviewDayOneAdd(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let dialog = NSAlert()
        dialog.messageText = sender.title
        dialog.informativeText = "Choose the name of the destination journal in the Day One Mac app."
        let field = NSTextField(string: preferences.dayOneJournal ?? "Journal")
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        dialog.accessoryView = field
        dialog.addButton(withTitle: "Create Entry")
        dialog.addButton(withTitle: "Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            try store.locked {
                var settings = try Preferences.load(from: store.root)
                settings.dayOneJournal = name
                try settings.save(to: store.root)
            }
            launch(["create-day-one-local", id])
        } catch {
            alert("Could not save the Day One destination", error.localizedDescription)
        }
    }

    @objc private func reviewEdit(_ sender: NSButton) { reviewBodyEdit(sender, platform: .apple) }
    @objc private func reviewDayOneEdit(_ sender: NSButton) { reviewBodyEdit(sender, platform: .dayOne) }

    private func reviewBodyEdit(_ sender: NSButton, platform: Platform) {
        guard let id = sender.identifier?.rawValue else { return }
        let app = platform == .apple ? "Journal" : "Day One"
        guard requireExportAccessibility() else { return }
        let detail = "\(app) will open. Select the full body in the intended entry within 20 seconds. Journal Sync checks it against the last export before replacing it with plain text. Save the result in \(app)."
        if confirm(sender.title, detail, button: "Apply to \(app)") {
            launch(["apply-body-local", platform.rawValue, id])
        }
    }

    @objc private func reviewConflict(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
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

    @objc private func reviewOther(_ sender: NSButton) {
        alert(sender.title, "Open the corresponding entry in Apple Journal to review and apply changes to its title, date, formatting or media.")
    }

    @objc private func reviewDayOneOther(_ sender: NSButton) {
        alert(sender.title, "Open the corresponding entry in Day One to review and apply changes.")
    }

    @objc private func importApple() { importSnapshot(.apple) }

    @objc private func reviewDayOneCreation(_ sender: NSButton) {
        if confirm(sender.title, "Check Day One for the saved copy. Import a fresh export, then use Link Existing Entries.", button: "Import Day One Export") {
            importSnapshot(.dayOne)
        }
    }

    @objc private func syncNow() {
        guard availableForSync(), requireExportAccessibility() else { return }
        dayOneExport = nil
        let workspace = store.root.appendingPathComponent(".sync-export-\(UUID().uuidString)", isDirectory: true)
        do {
            for platform in Platform.allCases {
                try FileManager.default.createDirectory(at: workspace.appendingPathComponent(platform.rawValue),
                                                        withIntermediateDirectories: true)
            }
            exportWorkspace = workspace
            beginExport(.dayOne)
        } catch {
            alert("Could not prepare the export folder", error.localizedDescription)
        }
    }

    @objc private func chooseExports() {
        guard availableForSync(),
              let dayOne = pick(.dayOne), let apple = pick(.apple) else { return }
        launch(["import-pair", dayOne.path, apple.path])
    }

    @objc private func cancelExportSession() {
        exportTask?.cancel()
        exportTask = nil
        sessionID = UUID()
        exportAutomationFailed = false
        awaitingExport = nil
        dayOneExport = nil
        discardEmptyWorkspace()
        exportWorkspace = nil
        status.stringValue = "Export session canceled. Any saved exports were kept."
        refresh()
    }

    @objc private func chooseSavedExport() {
        let token = sessionID
        guard let platform = awaitingExport, let file = pick(platform), token == sessionID else { return }
        acceptExport(file, for: platform)
    }

    private func acceptExport(_ file: URL, for platform: Platform) {
        exportTask?.cancel()
        exportTask = nil
        exportAutomationFailed = false
        sessionID = UUID()
        if platform == .dayOne {
            dayOneExport = file
            beginExport(.apple)
        } else if let dayOneExport {
            awaitingExport = nil
            self.dayOneExport = nil
            launch(["import-pair", dayOneExport.path, file.path])
        }
    }

    private var exportDestination: URL? {
        guard let awaitingExport else { return nil }
        return exportWorkspace?.appendingPathComponent(awaitingExport.rawValue, isDirectory: true)
    }

    @objc private func copyExportPath() {
        guard let exportDestination else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(exportDestination.path, forType: .string)
    }

    private func discardEmptyWorkspace() {
        guard let exportWorkspace else { return }
        for platform in Platform.allCases {
            let folder = exportWorkspace.appendingPathComponent(platform.rawValue)
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        if (try? FileManager.default.contentsOfDirectory(atPath: exportWorkspace.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: exportWorkspace)
        }
    }

    private func availableForSync() -> Bool {
        guard awaitingExport == nil, activeProcess == nil else {
            alert("A sync session is already open", "Finish or cancel the current session first.")
            return false
        }
        return true
    }

    private func beginExport(_ platform: Platform) {
        awaitingExport = platform
        exportAutomationFailed = false
        let token = UUID()
        sessionID = token
        let app = platform == .apple ? "Apple Journal" : "Day One"
        status.stringValue = "Opening the \(app) export and saving it automatically into this session’s folder."
        refresh()
        guard let destination = exportDestination else {
            status.stringValue = "Could not prepare the \(app) export destination."
            alert("Could not save \(app) export", "The per-session export folder is unavailable.")
            return
        }
        exportTask?.cancel()
        exportTask = Task { @MainActor in
            do {
                try await JournalExport.open(platform, savingTo: destination)
                guard sessionID == token else { return }
                exportTask = nil
                status.stringValue = "Waiting for the \(app) export to finish."
            } catch is CancellationError {
                return
            } catch {
                guard sessionID == token else { return }
                exportTask = nil
                exportAutomationFailed = true
                status.stringValue = "Automatic saving could not finish. If the export panel is open, it remains available. Save into this session’s folder using Copy Export Folder Path, or choose a saved export."
                alert("Could not save \(app) export automatically", error.localizedDescription)
            }
        }
        if let destination = exportDestination {
            Task { @MainActor in
                var previous: String?
                while sessionID == token {
                    try? await Task.sleep(for: .seconds(1))
                    guard sessionID == token else { return }
                    let files = (try? FileManager.default.contentsOfDirectory(at: destination,
                                                                              includingPropertiesForKeys: nil,
                                                                              options: [.skipsHiddenFiles])) ?? []
                    guard files.count == 1, let file = files.first,
                          ["zip", "json", ""].contains(file.pathExtension.lowercased()) ||
                            (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                          let snapshot = try? Export(file) else { previous = nil; continue }
                    if previous == snapshot.fingerprint {
                        guard exportTask == nil, !exportAutomationFailed else {
                            previous = snapshot.fingerprint
                            continue
                        }
                        acceptExport(file, for: platform)
                        return
                    }
                    previous = snapshot.fingerprint
                }
            }
        }
    }

    private func pick(_ platform: Platform) -> URL? {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = false
        picker.directoryURL = exportDestination
        picker.message = platform == .apple ? "Choose the Apple Journal export folder or ZIP." : "Choose the Day One JSON, ZIP, or extracted export folder."
        NSApplication.shared.activate()
        return picker.runModal() == .OK ? picker.url : nil
    }

    private func importSnapshot(_ platform: Platform) {
        guard let file = pick(platform) else { return }
        launch(["import-export", platform.rawValue, file.path])
    }

    @objc private func linkEntries() {
        guard availableForSync() else { return }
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

    private func requireExportAccessibility() -> Bool {
        guard JournalExport.requestAccessibility(prompt: !requestedExportAccessibility) else {
            requestedExportAccessibility = true
            status.stringValue = "Allow Journal Sync in Accessibility settings. If it isn’t listed, add Journal Sync.app from Applications. Then return here and click Sync again."
            accessibilityButton.isHidden = false
            return false
        }
        accessibilityButton.isHidden = true
        return true
    }

    @objc private func openAccessibilitySettings() {
        let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        if !NSWorkspace.shared.open(pane) {
            alert("Open Accessibility settings",
                  "Choose System Settings → Privacy & Security → Accessibility, then enable Journal Sync from Applications.")
        }
    }

    @objc private func exportJournal() {
        guard requireExportAccessibility() else { return }
        Task { @MainActor in
            do { try await JournalExport.open(.apple) }
            catch { alert("Could not open Apple Journal export", error.localizedDescription) }
        }
    }

    private func launch(_ arguments: [String]) {
        guard activeProcess == nil else {
            alert("Journal Sync is waiting for another action", "Finish the first action before starting a new one.")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        process.arguments = ["--root", store.root.path] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let diagnostics = Pipe()
        process.standardError = diagnostics
        process.terminationHandler = { [weak self] finished in
            let success = finished.terminationStatus == 0
            let detail = String(decoding: diagnostics.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                guard let self else { return }
                self.activeProcess = nil
                self.refresh()
                if arguments[0] == "import-pair", let workspace = self.exportWorkspace {
                    if success {
                        for path in arguments.dropFirst() {
                            let export = URL(fileURLWithPath: path)
                            if export.deletingLastPathComponent().deletingLastPathComponent().path == workspace.path {
                                try? FileManager.default.removeItem(at: export)
                            }
                        }
                        self.discardEmptyWorkspace()
                    }
                    self.exportWorkspace = nil
                }
                if success {
                    self.status.stringValue = arguments[0].hasPrefix("import")
                        ? "Exports read. Review any proposed changes or links below."
                        : "Action complete. Review the current status below."
                } else {
                    self.status.stringValue = "Action needs attention."
                    self.alert("Journal Sync could not finish", detail.isEmpty ? "Check the review list and try again." : detail)
                }
            }
        }
        do {
            activeProcess = process
            try process.run()
            status.stringValue = "Working…"
            refresh()
        } catch {
            activeProcess = nil
            alert("Could not start Journal Sync action", error.localizedDescription)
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

extension SyncWindow: NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        activeProcess == nil
    }
}
