import AppKit

@MainActor
final class SyncWindow: NSObject {
    private enum Step: Int, CaseIterable {
        case read, resolve, write, verify

        var title: String { ["Read", "Resolve", "Write", "Verify"][rawValue] }

        var operation: String {
            switch self {
            case .read: "Export from both apps"
            case .resolve: "Choose actions and resolve conflicts"
            case .write: "Update Apple Journal and Day One"
            case .verify: "Compare fresh exports from both apps"
            }
        }
    }

    private enum PendingAction: Hashable {
        case proposal(ReviewState.Item)
        case linkCopy(ReviewState.Item)

        var item: ReviewState.Item {
            switch self {
            case .proposal(let item), .linkCopy(let item): item
            }
        }

        var verificationPlatform: Platform? {
            switch self {
            case .proposal(let item) where item.kind == .checkApple: .apple
            case .proposal(let item) where item.kind == .awaitingExport: .dayOne
            default: nil
            }
        }

        var linksCopies: Bool {
            if case .linkCopy = self { return true }
            return false
        }

        var needsResolution: Bool { linksCopies || item.kind == .conflict }
    }

    private struct ActionResult {
        let message: String
        var detail: String? = nil
    }

    private struct VerificationTarget {
        let entry: ReviewState.PreviewEntry
        let destination: Platform
        var expectedBody: String? = nil
    }

    private let store: Store
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
    private let reviewHeading = NSTextField(labelWithString: "Journal entries")
    private let compatibilityStatus = NSTextField(wrappingLabelWithString: "")
    private let runButton = NSButton(title: "Run All", target: nil, action: nil)
    private let runStepButton = NSButton(title: "Run Step", target: nil, action: nil)
    private let savedExportsButton = NSButton(title: "Choose Exports to Read…", target: nil, action: nil)
    private let workflowTable = NSTableView()
    private let workflowScroll = NSScrollView()
    private let tablesSplit = NSSplitView()
    private var nextStep: Step? = .read
    private var automatic = false
    private var verificationTargets: [String: [VerificationTarget]] = [:]
    private let previewTable = NSTableView()
    private let previewScroll = NSScrollView()
    private var previewEntries: [ReviewState.PreviewEntry] = []
    private var actionsByEntry: [String: [ReviewState.Item]] = [:]
    private var selectedActions: Set<PendingAction> = []
    private var latestBatchIDs: Set<String>?
    private var batchInProgress = false
    private var results: [String: [ActionResult]] = [:]
    private let modificationFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
    private let calendarDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()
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
        runButton.target = self
        runButton.action = #selector(runAll)
        runButton.bezelColor = .controlAccentColor
        runStepButton.target = self
        runStepButton.action = #selector(runSelectedStep)
        savedExportsButton.target = self
        savedExportsButton.action = #selector(chooseExports)
        let toolbar = NSStackView(views: [runButton, runStepButton, savedExportsButton,
                                          button("Link Existing Entries…", #selector(linkEntries)),
                                          button("Set Up Apple Journal…", #selector(setupAppleShortcut))])
        toolbar.spacing = 8
        configureWorkflowTable()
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
        configurePreviewTable()
        reviewHeading.font = .systemFont(ofSize: 17, weight: .semibold)
        compatibilityStatus.textColor = .secondaryLabelColor
        let entriesPane = NSStackView(views: [reviewHeading, compatibilityStatus, previewScroll])
        entriesPane.orientation = .vertical
        entriesPane.alignment = .width
        entriesPane.spacing = 8
        entriesPane.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 0, right: 0)
        tablesSplit.isVertical = false
        tablesSplit.dividerStyle = .thin
        tablesSplit.delegate = self
        tablesSplit.addArrangedSubview(workflowScroll)
        tablesSplit.addArrangedSubview(entriesPane)
        tablesSplit.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        tablesSplit.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        let stack = NSStackView(views: [title, toolbar, status, sessionControls, tablesSplit])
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
            ])
        }
        window.contentMinSize = NSSize(width: 680, height: 420)
        window.minSize = NSSize(width: 680, height: 460)
        window.setContentSize(NSSize(width: 900, height: 620))
        refresh()
        window.contentView?.layoutSubtreeIfNeeded()
        tablesSplit.setPosition(146, ofDividerAt: 0)
        selectWorkflowStep(.read)
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate()
        if let review = ReviewState.load(from: store.root), review.previewVersion != ReviewState.currentPreviewVersion {
            launch(["refresh-review"])
        }
        app.run()
    }

    private func configurePreviewTable() {
        let columns: [(String, String, CGFloat, CGFloat)] = [
            ("entry", "Journal entry", 210, 135),
            ("dayOne", "Day One date", 172, 135),
            ("apple", "Apple Journal date", 172, 140),
            ("outcome", "Proposed change", 280, 235)
        ]
        for (identifier, title, width, minimum) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.minWidth = minimum
            column.width = width
            previewTable.addTableColumn(column)
        }
        previewTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        previewTable.headerView = NSTableHeaderView()
        previewTable.usesAlternatingRowBackgroundColors = true
        previewTable.allowsColumnReordering = false
        previewTable.delegate = self
        previewTable.dataSource = self
        previewScroll.documentView = previewTable
        previewScroll.hasVerticalScroller = true
        previewScroll.hasHorizontalScroller = true
        previewScroll.borderType = .bezelBorder
    }

    private func configureWorkflowTable() {
        let columns: [(String, String, CGFloat)] = [
            ("step", "Step", 180), ("status", "Status", 120), ("operation", "Operation", 535)
        ]
        for (identifier, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            column.minWidth = 100
            workflowTable.addTableColumn(column)
        }
        workflowTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        workflowTable.headerView = NSTableHeaderView()
        workflowTable.usesAlternatingRowBackgroundColors = true
        workflowTable.allowsColumnReordering = false
        workflowTable.delegate = self
        workflowTable.dataSource = self
        workflowTable.setAccessibilityLabel("Sync workflow")
        workflowScroll.documentView = workflowTable
        workflowScroll.hasVerticalScroller = true
        workflowScroll.borderType = .bezelBorder
    }

    @objc private func setupAppleShortcut() {
        guard availableForSync() else { return }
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
        actionsByEntry = Dictionary(grouping: items, by: \.id)
        let busy = awaitingExport != nil || activeProcess != nil || batchInProgress
        runButton.isEnabled = !busy
        savedExportsButton.isEnabled = !busy && (nextStep == .read || nextStep == .verify || nextStep == nil)
        savedExportsButton.title = nextStep == .verify ? "Choose Exports to Verify…" : "Choose Exports to Read…"
        let entries = review?.preview ?? []
        previewEntries = entries.sorted { left, right in
            if (results[left.id] != nil) != (results[right.id] != nil) { return results[left.id] != nil }
            let leftPending = actionsByEntry[left.id] != nil || !left.unavailableDestinations.isEmpty
            let rightPending = actionsByEntry[right.id] != nil || !right.unavailableDestinations.isEmpty
            if leftPending != rightPending { return leftPending }
            return left.title.localizedStandardCompare(right.title) == .orderedAscending
        }
        selectedActions.formIntersection(previewEntries.flatMap(pendingActions))
        reviewHeading.stringValue = nextStep == nil ? "Sync results" : "Journal entries"
        compatibilityStatus.stringValue = (review?.compatibility ?? []).joined(separator: "\n")
        compatibilityStatus.isHidden = compatibilityStatus.stringValue.isEmpty
        continueButton.isHidden = awaitingExport == nil
        cancelButton.isHidden = awaitingExport == nil
        copyFolderButton.isHidden = awaitingExport == nil || exportWorkspace == nil
        workflowTable.reloadData()
        updateRunStepButton()
        previewTable.reloadData()
    }

    private func canRunStep(_ step: Step) -> Bool {
        runButton.isEnabled && (step == (nextStep ?? .read) || (step == .resolve && nextStep == .write))
    }

    private func updateRunStepButton() {
        let step = Step(rawValue: workflowTable.selectedRow)
        runStepButton.isEnabled = step.map(canRunStep) ?? false
        runStepButton.title = step == .resolve && nextStep == .write ? "Reopen Resolve" : "Run Step"
        runStepButton.toolTip = step.map { "Selected step: \($0.title)" }
    }

    private func selectWorkflowStep(_ step: Step) {
        workflowTable.selectRowIndexes(IndexSet(integer: step.rawValue), byExtendingSelection: false)
        workflowTable.scrollRowToVisible(step.rawValue)
    }

    private func pendingActions(for entry: ReviewState.PreviewEntry) -> [PendingAction] {
        let items = (actionsByEntry[entry.id] ?? []).filter {
            $0.creationRevision == nil || latestBatchIDs?.contains(entry.id) != false
        }
        var actions = items.map(PendingAction.proposal)
        if entry.possibleExistingCopy, let creation = items.first(where: { $0.creationRevision != nil }) {
            actions.insert(.linkCopy(creation), at: 0)
        }
        return actions
    }

    private func actionTitle(_ action: PendingAction, possibleExistingCopy: Bool) -> String {
        if action.linksCopies { return "Review possible existing copy" }
        return proposalTitle(action.item.kind, possibleExistingCopy: possibleExistingCopy)
    }

    private func proposalTitle(_ kind: ReviewState.Kind, possibleExistingCopy: Bool) -> String {
        switch kind {
        case .create: return possibleExistingCopy ? "Create separate copy in Journal" : "Add to Apple Journal"
        case .edit: return "Review Apple Journal edit"
        case .dayOneCreate: return possibleExistingCopy ? "Create separate copy in Day One" : "Add to Day One"
        case .dayOneEdit: return "Review Day One edit"
        case .dayOneReview: return "Review Day One changes"
        case .conflict: return "Resolve conflict"
        case .review: return "Review Apple Journal changes"
        case .awaitingExport: return "Check Day One"
        case .checkApple: return "Check Apple Journal"
        }
    }

    private func actionMenu(for entry: ReviewState.PreviewEntry, actions: [PendingAction]) -> NSPopUpButton {
        let chosen = actions.filter { selectedActions.contains($0) }
        let title: String
        if actions.isEmpty {
            title = results[entry.id] == nil && entry.unavailableDestinations.isEmpty && !isMissingSource(entry)
                ? "No change" : "Actions"
        } else {
            switch chosen.count {
            case 0: title = actions.count == 1 ? actionTitle(actions[0], possibleExistingCopy: entry.possibleExistingCopy) : "Choose Actions…"
            case 1: title = actionTitle(chosen[0], possibleExistingCopy: entry.possibleExistingCopy)
            default: title = "\(chosen.count) actions selected"
            }
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        func addOption(_ label: String, action: PendingAction?) {
            let item = NSMenuItem(title: label, action: #selector(toggleAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            item.isEnabled = action.map(canSelect) ?? false
            if let action, selectedActions.contains(action) { item.state = .on }
            menu.addItem(item)
        }
        addOption("Review possible existing copy", action: actions.first(where: \.linksCopies))
        for kind in ReviewState.Kind.allCases {
            let action = actions.first { !$0.linksCopies && $0.item.kind == kind }
            addOption(proposalTitle(kind, possibleExistingCopy: entry.possibleExistingCopy), action: action)
        }
        let popup = NSPopUpButton(frame: .zero, pullsDown: true)
        popup.menu = menu
        popup.selectItem(at: 0)
        popup.isEnabled = runButton.isEnabled
        popup.setAccessibilityLabel("Actions for \(entry.title), \(chosen.count) selected")
        popup.toolTip = actions.contains { $0.verificationPlatform != nil }
            ? "Verify checks pending copies against fresh exports from both apps."
            : "\(chosen.count) selected. Choose actions during Resolve and Write."
        return popup
    }

    private func canSelect(_ action: PendingAction) -> Bool {
        guard action.verificationPlatform == nil else { return false }
        return nextStep == .resolve || (nextStep == .write && !action.needsResolution)
    }

    @objc private func toggleAction(_ sender: NSMenuItem) {
        guard runButton.isEnabled, let action = sender.representedObject as? PendingAction,
              canSelect(action) else { return }
        if selectedActions.remove(action) == nil {
            switch action {
            case .linkCopy(let item): selectedActions.remove(.proposal(item))
            case .proposal(let item): selectedActions.remove(.linkCopy(item))
            }
            selectedActions.insert(action)
        }
        refresh()
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func editBody(_ item: ReviewState.Item, platform: Platform) async -> ActionResult {
        guard requireExportAccessibility() else { return .init(message: "Accessibility permission needed") }
        let app = platform == .apple ? "Journal" : "Day One"
        let detail = "\(app) will open. Select the full body in the intended entry within 20 seconds. Journal Sync checks it against the last export before replacing it with plain text. Save the result in \(app)."
        guard confirm(item.title, detail, button: "Apply to \(app)") else { return .init(message: "Edit skipped") }
        do {
            let expected = try store.locked { try Engine(store).bodyEdit(for: item.id, platform: platform).after }
            if let entry = previewEntries.first(where: { $0.id == item.id }) {
                verificationTargets[item.id, default: []].append(.init(entry: entry, destination: platform, expectedBody: expected))
            }
            let (success, diagnostic) = await runCommand(["apply-body-local", platform.rawValue, item.id])
            guard success else { return .init(message: "Edit needs attention", detail: diagnostic) }
            alert("Save the edited entry in \(app)",
                  "Switch to \(app) and save the entry. Then return to Journal Sync and click OK to continue.")
            return .init(message: "Body updated · verification pending")
        } catch {
            return .init(message: "Edit needs attention", detail: error.localizedDescription)
        }
    }

    private func resolveConflict(_ item: ReviewState.Item) -> ActionResult {
        do {
            let conflict = try store.locked { try Engine(store).conflict(item.id) }
            let dialog = MergeWindow(title: item.title, conflict: conflict)
            guard let merged = dialog.run() else { return .init(message: "Conflict left for review") }
            try store.locked {
                let engine = try Engine(store)
                try engine.mergeBody(item.id, revision: conflict.revision, text: merged)
                try store.save(engine.document)
                try publishReview(in: store)
            }
            return .init(message: "Merge prepared · review the proposed edits")
        } catch {
            return .init(message: "Merge needs attention", detail: error.localizedDescription)
        }
    }

    @objc private func runAll() {
        guard availableForSync() else { return }
        automatic = true
        run(nextStep ?? .read)
    }

    @objc private func runSelectedStep() {
        guard let step = Step(rawValue: workflowTable.selectedRow), canRunStep(step), availableForSync() else { return }
        automatic = false
        if step == .resolve, nextStep == .write {
            nextStep = .resolve
            status.stringValue = "Choose actions in the entry table, then click Run Step to resolve them."
            refresh()
            return
        }
        guard step == (nextStep ?? .read) else { return }
        run(step)
    }

    private func run(_ step: Step) {
        switch step {
        case .read, .verify: startExports(for: step)
        case .resolve: resolveSelections()
        case .write: writeSelections()
        }
    }

    private func finish(_ step: Step, status message: String) {
        nextStep = Step(rawValue: step.rawValue + 1)
        status.stringValue = message
        if nextStep == nil { automatic = false }
        refresh()
        if let nextStep { selectWorkflowStep(nextStep) }
        if automatic, let nextStep { run(nextStep) }
    }

    private func prepareExports(for step: Step) {
        nextStep = step
        selectWorkflowStep(step)
        if step == .read {
            selectedActions.removeAll()
            latestBatchIDs = nil
            results.removeAll()
            verificationTargets.removeAll()
        }
    }

    private func startExports(for step: Step) {
        guard requireExportAccessibility() else { automatic = false; return }
        prepareExports(for: step)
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
            automatic = false
            refresh()
            alert("Could not prepare the export folder", error.localizedDescription)
        }
    }

    @objc private func chooseExports() {
        guard availableForSync(), let dayOne = pick(.dayOne), let apple = pick(.apple) else { return }
        let step: Step = nextStep == .verify ? .verify : .read
        prepareExports(for: step)
        reconcileExports(dayOne: dayOne, apple: apple, for: step)
    }

    @objc private func cancelExportSession() {
        exportTask?.cancel()
        exportTask = nil
        sessionID = UUID()
        exportAutomationFailed = false
        automatic = false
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
        } else if let dayOneExport, let step = nextStep {
            awaitingExport = nil
            self.dayOneExport = nil
            reconcileExports(dayOne: dayOneExport, apple: file, for: step)
        }
    }

    private func reconcileExports(dayOne: URL, apple: URL, for step: Step) {
        let targets = step == .verify ? targetsForVerification() : []
        launch(["import-pair", dayOne.path, apple.path]) { [weak self] success, detail in
            guard let self else { return }
            guard success, let review = ReviewState.load(from: self.store.root) else {
                self.automatic = false
                self.status.stringValue = "Could not compare the exports."
                self.refresh()
                self.alert("Journal Sync could not finish", detail.isEmpty ? "Try the export step again." : detail)
                return
            }
            self.latestBatchIDs = review.batchEligibleIDs
            if step == .read {
                self.selectedActions = Set(review.batchCreations.map(PendingAction.proposal))
                self.finish(.read, status: "Exports read. Choose actions in the entry table, then click Run Step to resolve them.")
            } else {
                self.recordVerification(targets, in: review)
                self.finish(.verify, status: "Both exports checked. Review the results and any unconfirmed changes.")
            }
        }
    }

    private var currentSelections: [PendingAction] {
        previewEntries.flatMap(pendingActions).filter { selectedActions.contains($0) }
    }

    private func resolveSelections() {
        let actions = currentSelections.filter(\.needsResolution)
        selectedActions.subtract(actions)
        batchInProgress = true
        status.stringValue = "Resolving selected entries…"
        refresh()
        Task { @MainActor in
            for action in actions {
                let result = await perform(action)
                results[action.item.id, default: []].append(result)
            }
            if !actions.isEmpty { automatic = false }
            batchInProgress = false
            finish(.resolve, status: "Resolution complete. Review the selected writes, then click Run Step.")
        }
    }

    private func writeSelections() {
        let actions = currentSelections.filter { !$0.needsResolution && $0.verificationPlatform == nil }
        selectedActions.removeAll()
        batchInProgress = true
        status.stringValue = "Writing selected changes…"
        refresh()
        Task { @MainActor in
            var dayOneDestination: Bool?
            for action in actions {
                if action.item.kind == .dayOneCreate, !automatic, preferences.dayOneAccountJournal == nil {
                    if dayOneDestination == nil,
                       ReviewState.load(from: store.root)?.items.contains(action.item) == true {
                        dayOneDestination = chooseDayOneDestination()
                    }
                    if dayOneDestination == false {
                        results[action.item.id, default: []].append(.init(message: "Day One copy skipped"))
                        continue
                    }
                }
                let result = await perform(action)
                results[action.item.id, default: []].append(result)
            }
            batchInProgress = false
            let message = actions.isEmpty
                ? "No writes selected. Run Verify to check both journals."
                : "Writing finished. Run Verify to check both journals with fresh exports."
            finish(.write, status: message)
        }
    }

    private func targetsForVerification() -> [VerificationTarget] {
        var targets = verificationTargets.values.flatMap { $0 }
        for entry in previewEntries {
            for item in actionsByEntry[entry.id] ?? [] {
                if let platform = PendingAction.proposal(item).verificationPlatform {
                    targets.append(.init(entry: entry, destination: platform))
                }
            }
        }
        return targets
    }

    private func recordVerification(_ targets: [VerificationTarget], in review: ReviewState) {
        let entries = review.preview ?? []
        var byNativeID: [Platform: [String: ReviewState.PreviewEntry]] = [:]
        for entry in entries {
            for platform in Platform.allCases {
                if let nativeID = entry.observation(in: platform)?.nativeID {
                    byNativeID[platform, default: [:]][nativeID] = entry
                }
            }
        }
        let engine = targets.contains { $0.expectedBody != nil } ? try? store.locked { try Engine(store) } : nil
        for target in targets {
            let platform = target.destination
            let lookup = target.expectedBody == nil ? platform.other : platform
            let nativeID = target.entry.observation(in: lookup)?.nativeID
            let current = nativeID.flatMap { byNativeID[lookup]?[$0] }
            let id = current?.id ?? target.entry.id
            if id != target.entry.id, let previous = results.removeValue(forKey: target.entry.id) {
                results[id, default: []].append(contentsOf: previous)
            }
            let present = current?.observation(in: platform)?.seenInRun == true
            let bodyMatches = target.expectedBody.map { engine?.observedBody(for: id, in: platform) == $0 } ?? true
            let app = platform == .apple ? "Apple Journal" : "Day One"
            results[id, default: []].append(.init(message: present && bodyMatches
                ? "Confirmed in \(app) export" : "\(app) change still unconfirmed"))
        }
    }

    private func chooseDayOneDestination() -> Bool {
        let dialog = NSAlert()
        dialog.messageText = "Choose the Day One destination"
        dialog.informativeText = "Selected entries will be copied to this journal in Day One."
        let field = NSTextField(string: preferences.dayOneJournal ?? "Journal")
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        dialog.accessoryView = field
        dialog.addButton(withTitle: "Use Journal")
        dialog.addButton(withTitle: "Skip Day One Copies")
        guard dialog.runModal() == .alertFirstButtonReturn else { return false }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        do {
            try store.locked {
                var settings = try Preferences.load(from: store.root)
                settings.dayOneJournal = name
                try settings.save(to: store.root)
            }
            return true
        } catch {
            alert("Could not save the Day One destination", error.localizedDescription)
            return false
        }
    }

    private func perform(_ action: PendingAction) async -> ActionResult {
        let item = action.item
        guard ReviewState.load(from: store.root)?.items.contains(item) == true else {
            return .init(message: "Action changed · review the latest proposal")
        }
        if case .linkCopy = action {
            guard let arguments = linkArguments(for: item.id) else { return .init(message: "Link skipped") }
            return await commandResult(arguments, success: "Copies linked", failure: "Link needs attention")
        }
        switch item.kind {
        case .create, .dayOneCreate:
            return await createCopy(item)
        case .edit, .dayOneEdit:
            return await editBody(item, platform: item.kind == .edit ? .apple : .dayOne)
        case .conflict:
            return resolveConflict(item)
        case .review, .dayOneReview:
            let app = item.kind == .review ? "Apple Journal" : "Day One"
            alert(item.title, "Open the corresponding entry in \(app) to review and apply changes to its title, date, formatting or media.")
            return .init(message: "Manual review in \(app)")
        case .awaitingExport, .checkApple:
            return .init(message: "Verification pending")
        }
    }

    private func createCopy(_ item: ReviewState.Item) async -> ActionResult {
        guard let revision = item.creationRevision else { return .init(message: "Run again to review this entry") }
        let platform: Platform = item.kind == .create ? .apple : .dayOne
        let command = platform == .apple ? "create-apple" : "create-day-one"
        let (success, detail) = await runCommand([command, item.id, revision])
        if !success { return .init(message: "Copy needs attention", detail: detail) }
        if platform == .apple {
            let diagnostic = store.creationMarker(item.id, platform: platform).appendingPathExtension("stderr")
            if FileManager.default.fileExists(atPath: diagnostic.path) {
                return .init(message: "Copy attempted · check Apple Journal",
                             detail: "Shortcuts reported a problem. Check Journal for the copy before retrying.")
            }
            return .init(message: "Shortcut completed · verify copy")
        }
        return .init(message: "Copied to Day One · verify in export")
    }

    private func runCommand(_ arguments: [String]) async -> (Bool, String) {
        await withCheckedContinuation { continuation in
            launch(arguments) { success, detail in continuation.resume(returning: (success, detail)) }
        }
    }

    private func commandResult(_ arguments: [String], success: String, failure: String) async -> ActionResult {
        let (completed, detail) = await runCommand(arguments)
        return completed ? .init(message: success) : .init(message: failure, detail: detail)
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
        guard awaitingExport == nil, activeProcess == nil, !batchInProgress else {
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

    @objc private func linkEntries() {
        guard availableForSync(), let arguments = linkArguments() else { return }
        launch(arguments)
    }

    private func linkArguments(for masterID: String? = nil) -> [String]? {
        do {
            let choices = try store.locked {
                let engine = try Engine(store)
                let dayOne = engine.unlinkedEntries(for: .dayOne)
                let apple = engine.unlinkedEntries(for: .apple)
                if let masterID, let match = dayOne.first(where: { $0.masterID == masterID }) {
                    return ([match], apple)
                }
                if let masterID, let match = apple.first(where: { $0.masterID == masterID }) {
                    return (dayOne, [match])
                }
                if masterID != nil { return ([], []) }
                return (dayOne, apple)
            }
            guard !choices.0.isEmpty, !choices.1.isEmpty else {
                alert("No unlinked pair available", "Import entries from both journals before linking them.")
                return nil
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
                  choices.1.indices.contains(pickers[1].indexOfSelectedItem) else { return nil }
            return ["link", choices.0[pickers[0].indexOfSelectedItem].id, choices.1[pickers[1].indexOfSelectedItem].id]
        } catch {
            alert("Could not load unlinked entries", error.localizedDescription)
            return nil
        }
    }

    private func requireExportAccessibility() -> Bool {
        guard JournalExport.requestAccessibility(prompt: !requestedExportAccessibility) else {
            requestedExportAccessibility = true
            status.stringValue = "Allow Journal Sync in Accessibility settings. If it isn’t listed, add Journal Sync.app from Applications. Then return here and retry the export step."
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

    private func launch(_ arguments: [String], completion: (@MainActor @Sendable (Bool, String) -> Void)? = nil) {
        guard activeProcess == nil else {
            let detail = "Finish the first action before starting a new one."
            if let completion { completion(false, detail) }
            else { alert("Journal Sync is waiting for another action", detail) }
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
                if let completion {
                    completion(success, detail)
                } else if success {
                    switch arguments[0] {
                    case "refresh-review":
                        self.status.stringValue = "Showing the last imported observations."
                    case let command where command.hasPrefix("import"):
                        self.status.stringValue = "Exports read. Review any proposed changes or links below."
                    default:
                        self.status.stringValue = "Action complete. Review the current status below."
                    }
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
            if let completion {
                completion(false, error.localizedDescription)
            } else {
                alert("Could not start Journal Sync action", error.localizedDescription)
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

extension SyncWindow: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === workflowTable ? Step.allCases.count : previewEntries.count
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === workflowTable { updateRunStepButton() }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === workflowTable { return 27 }
        let entry = previewEntries[row]
        let count = 1 + (isMissingSource(entry) ? 1 : 0) +
            entry.unavailableDestinations.count + (results[entry.id]?.count ?? 0)
        return CGFloat(max(1, count)) * 27 + 7
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === workflowTable, let step = Step(rawValue: row) {
            switch tableColumn?.identifier.rawValue {
            case "step":
                return tableCell(previewLabel("\(row + 1). \(step.title)"))
            case "status":
                let label = previewLabel(workflowStatus(for: step))
                label.textColor = .secondaryLabelColor
                return tableCell(label)
            case "operation":
                return tableCell(previewLabel(step.operation))
            default:
                return nil
            }
        }
        let entry = previewEntries[row]
        let content: NSView
        switch tableColumn?.identifier.rawValue {
        case "entry":
            let label = previewLabel(entry.title.replacingOccurrences(of: "\n", with: " "))
            label.toolTip = entry.title
            content = label
        case "dayOne":
            content = observationDateLabel(entry.dayOne)
        case "apple":
            content = observationDateLabel(entry.apple)
        case "outcome":
            var views: [NSView] = []
            for result in results[entry.id] ?? [] {
                let label = previewLabel(result.message)
                label.toolTip = result.detail ?? result.message
                views.append(label)
            }
            views.append(actionMenu(for: entry, actions: pendingActions(for: entry)))
            if isMissingSource(entry) {
                views.append(previewLabel("Missing from this run’s source export"))
            }
            for platform in entry.unavailableDestinations {
                let name = platform == .dayOne ? "Day One" : "Apple Journal"
                views.append(previewLabel("\(name) converter unavailable"))
            }
            let actionStack = NSStackView(views: views)
            actionStack.orientation = .vertical
            actionStack.alignment = .leading
            actionStack.spacing = 2
            content = actionStack
        default:
            return nil
        }
        return tableCell(content)
    }

    private func tableCell(_ content: NSView) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
            content.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -5),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func workflowStatus(for step: Step) -> String {
        if nextStep == step { return runButton.isEnabled ? "Ready" : "In progress" }
        if step.rawValue < (nextStep?.rawValue ?? Step.allCases.count) { return "Done" }
        return "Waiting"
    }

    private func isMissingSource(_ entry: ReviewState.PreviewEntry) -> Bool {
        latestBatchIDs?.contains(entry.id) == false &&
            (actionsByEntry[entry.id]?.contains { $0.creationRevision != nil } ?? false)
    }

    private func previewLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func observationDateLabel(_ observation: ReviewState.PreviewEntry.Observation?) -> NSTextField {
        guard let observation else { return previewLabel("No matched copy") }
        if let modified = observation.modified {
            let label = previewLabel(editDate(modified).map(modificationFormatter.string(from:)) ?? modified)
            label.toolTip = "Last modified: \(modified)"
            return label
        }
        if let entryDate = observation.entryDate {
            let date = entryDate.count == 10 ? editDate(entryDate + "T00:00:00Z") : editDate(entryDate)
            let display = date.map((entryDate.count == 10 ? calendarDayFormatter : modificationFormatter).string(from:)) ?? entryDate
            let label = previewLabel("\(display) · entry date")
            label.toolTip = "Entry date: \(entryDate). The export did not include a last-modified time."
            return label
        }
        return previewLabel("No date in export")
    }
}

extension SyncWindow: NSSplitViewDelegate {
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, 70)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(proposedMaximumPosition, max(70, splitView.bounds.height - 110))
    }
}

extension SyncWindow: NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        activeProcess == nil && !batchInProgress
    }
}
