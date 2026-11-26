import Darwin
import Foundation

private let help = """
Usage: journal-sync [--root DIRECTORY] COMMAND

  sync                             Process completed exports in the inbox
  import-export PLATFORM PATH      Ingest an extracted export now
  ingest PLATFORM SNAPSHOT.xml     Ingest a normalized XML snapshot
  proposals PLATFORM               Print proposed writes for that platform as XML
  link DAY_ONE_ID APPLE_ID         Pair two existing observations
  resolve MASTER_ID PLATFORM       Prefer a platform until an observation changes
  export-apple                     Open Journal’s export dialog (English menus)
  apple-create-input MASTER_ID     Print new-entry JSON for a Journal Shortcut
  apply-body PLATFORM MASTER_ID    Edit the selected, matching body in an app
  create-apple MASTER_ID           Run the configured Journal creation shortcut
  create-day-one MASTER_ID         Run the bundled Day One CLI to create an entry
  reset-create PLATFORM MASTER_ID  Allow retry after checking for a created copy
  settings [KEY VALUE]             Configure menu, notifications, and journal adapters
  day-one-account-status           Check the configured account adapter and login
  menu-bar                         Run the optional menu-bar companion
  review                           List pending actions and compatibility issues
  conflict MASTER_ID               Print the base and the two conflicting bodies
  merge-body MASTER_ID REVISION FILE
                                   Stage a reviewed merged body from a UTF-8 file
  compatibility                    Print installed-build compatibility
  update-converters SOURCE SHA256  Activate a verified file or HTTPS converter pack
  enable                           Register the per-user LaunchAgent
  disable                          Unregister the per-user login job

Platforms: day-one, apple-journal
Default data directory: ~/Library/Application Support/DayOneJournalSync
"""

private func platform(_ value: String) throws -> Platform {
    guard let platform = Platform(rawValue: value) else { throw SyncError("Unknown platform: \(value).") }
    return platform
}

@MainActor
private func command() throws -> Int32 {
    var arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--help"] || (arguments.isEmpty && Bundle.main.bundleIdentifier != "com.dayonejournalsync.app") {
        print(help)
        return 0
    }
    let home = FileManager.default.homeDirectoryForCurrentUser
    var root = home.appendingPathComponent("Library/Application Support/DayOneJournalSync")
    if arguments.first == "--root" {
        guard arguments.count >= 3 else { throw SyncError(help) }
        root = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        arguments.removeFirst(2)
    }

    if arguments == ["migrate-login-job"] {
        try LaunchAgent(home: home).migrate()
        return 0
    }
    let store = try Store(root: root)
    switch arguments {
    case []:
        MenuBar(store: store).run(showWelcome: true)
        return 0
    case ["menu-bar"]:
        MenuBar(store: store).run()
        return 0
    case ["service"]:
        MenuBar(store: store).run(backgroundSync: true)
        return 0
    case ["enable"]:
        try LaunchAgent(home: home).enable(store: store)
        return 0
    case ["export-apple"]:
        let report = try store.locked { Compatibility.check(.apple, pack: try store.pack) }
        guard report.converter != nil else { throw SyncError(report.message) }
        guard try run("/usr/bin/open", ["-b", "com.apple.journal"]) == 0 else {
            throw SyncError("Could not open Apple Journal.")
        }
        let script = Bundle.module.resourceURL!.appendingPathComponent("open-apple-export.applescript")
        return try run("/usr/bin/osascript", [script.path])
    case ["disable"]:
        try LaunchAgent(home: home).disable()
        return 0
    default: break
    }

    if arguments.count == 2 && arguments[0] == "cleanup-apple-test-entry" {
        let report = try store.locked { Compatibility.check(.apple, pack: try store.pack) }
        guard report.converter != nil else { throw SyncError(report.message) }
        try AppleTestCleanup.remove(marker: arguments[1])
        return 0
    }

    if arguments.count == 2 && arguments[0] == "create-apple" {
        let payload = store.root.appendingPathComponent(".shortcut-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: payload) }
        try store.locked {
            let report = Compatibility.check(.apple, pack: try store.pack)
            guard report.converter != nil else { throw SyncError(report.message) }
            guard let shortcut = try Preferences.load(from: store.root).appleShortcut else {
                throw SyncError("Connect “\(Preferences.journalSyncShortcutName)” in Set Up Apple Journal before creating entries.")
            }
            let id = arguments[1]
            let marker = store.creationMarker(id, platform: .apple)
            guard !FileManager.default.fileExists(atPath: marker.path) else {
                throw SyncError("Creation was already requested. Check Journal and link the new export before attempting a retry.")
            }
            let diagnostic = marker.appendingPathExtension("stderr")
            try Data().write(to: diagnostic, options: .atomic)
            let log = try FileHandle(forWritingTo: diagnostic)
            defer { try? log.close() }
            try Engine(store).prepareAppleCreation(for: id, payload: payload)
            let status: Int32?
            do {
                status = try run("/usr/bin/shortcuts", ["run", shortcut, "--input-path", payload.path],
                                 quiet: true, timeout: 45, errorOutput: log)
            } catch {
                status = nil
                try log.write(contentsOf: Data((error.localizedDescription + "\n").utf8))
            }
            if status == 0 {
                try? FileManager.default.removeItem(at: diagnostic)
            } else if let status {
                try log.write(contentsOf: Data("Shortcuts exit status \(status)\n".utf8))
            }
            try publishReview(in: store)
        }
        print("Check Apple Journal. Import a fresh Journal export to confirm and link the entry.")
        return 0
    }

    if arguments.count == 2 && arguments[0] == "create-day-one" {
        let payload = store.root.appendingPathComponent(".day-one-new-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: payload) }
        let cli = "/Applications/Day One.app/Contents/MacOS/dayone"
        let account = try store.locked { try signedInDayOne(in: store) }
        var accountPayload: Engine.CreationInput?
        var options: [String] = try store.locked {
            let id = arguments[1]
            let marker = store.creationMarker(id, platform: .dayOne)
            guard !FileManager.default.fileExists(atPath: marker.path) else {
                throw SyncError("Creation was already requested. Check Day One before trying again.")
            }
            let userEntry = try Engine(store).creationInput(for: id, platform: .dayOne)
            if account != nil {
                accountPayload = userEntry
                try Data().write(to: marker, options: .atomic)
                try publishReview(in: store)
                return []
            }
            let report = Compatibility.check(.dayOne, pack: try store.pack)
            guard report.converter != nil else { throw SyncError(report.message) }
            guard FileManager.default.isExecutableFile(atPath: cli) else { throw SyncError("The bundled Day One CLI could not be found.") }
            guard let journal = try Preferences.load(from: store.root).dayOneJournal else {
                throw SyncError("Configure a destination journal with settings day-one-journal NAME.")
            }
            let text = userEntry.title.map { "# " + $0 + "\n\n" } ?? ""
            try Data((text + userEntry.message).utf8).write(to: payload, options: .atomic)
            var flags = ["--journal=" + journal]
            if userEntry.bookmarked == true { flags.append("--starred") }
            if let date = userEntry.date {
                if let instant = editDate(date) {
                    flags.append("--isoDate=" + ISO8601DateFormatter().string(from: instant))
                } else if date.count == 10 {
                    flags += ["--date=" + date, "--all-day"]
                }
            }
            try Data().write(to: marker, options: .atomic)
            try publishReview(in: store)
            return flags
        }
        if let account, let accountPayload {
            try account.create(accountPayload, store: store)
            print("Day One received the new entry. Sync and link the created copy.")
            return 0
        }
        options.append("new")
        let input = try FileHandle(forReadingFrom: payload)
        defer { try? input.close() }
        guard try run(cli, options, input: input) == 0 else {
            throw SyncError("Day One did not report success. Check the app for a created copy before resetting the retry marker.")
        }
        print("Review Day One, then import its new export and link the copy.")
        return 0
    }


    return try store.locked {
        switch (arguments[0], arguments.count) {
        case ("review", 1):
            try publishReview(in: store)
            if let review = ReviewState.load(from: store.root) {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                FileHandle.standardOutput.write(try encoder.encode(review) + Data([10]))
            }
        case ("settings", 1):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            FileHandle.standardOutput.write(try encoder.encode(Preferences.load(from: store.root)) + Data([10]))
        case ("day-one-account-status", 1):
            let settings = try Preferences.load(from: store.root)
            if let account = try signedInDayOne(in: store) {
                print("Day One account adapter ready for journal \(account.journal).")
                return 0
            }
            print(dayOneAccountIssue(settings) ?? "Day One account adapter is off. The service checks local exports.")
            return 2
        case ("settings", 3):
            var settings = try Preferences.load(from: store.root)
            switch (arguments[1], arguments[2]) {
            case ("notifications", "on"), ("notifications", "off"): settings.notifications = arguments[2] == "on"
            case ("menu-bar", "on"), ("menu-bar", "off"): settings.menuBar = arguments[2] == "on"
            case ("day-one-account-cli", "auto"): settings.dayOneAccountCLI = nil
            case ("day-one-account-cli", let value) where value.hasPrefix("/"):
                settings.dayOneAccountCLI = value
            case ("day-one-account-profile", "default"): settings.dayOneAccountProfile = nil
            case ("day-one-account-profile", let value) where !value.isEmpty && !value.hasPrefix("-"):
                settings.dayOneAccountProfile = value
            case ("day-one-account-journal", "off"): settings.dayOneAccountJournal = nil
            case ("day-one-account-journal", let value) where !value.isEmpty && !value.hasPrefix("-"):
                settings.dayOneAccountJournal = value
            case ("day-one-journal", "off"): settings.dayOneJournal = nil
            case ("day-one-journal", let value) where !value.isEmpty: settings.dayOneJournal = value
            case ("apple-shortcut", "off"): settings.appleShortcut = nil
            case ("apple-shortcut", let value) where !value.isEmpty && !value.hasPrefix("-"): settings.appleShortcut = value
            default: throw SyncError("Unknown setting or value. See the README for account adapter and menu settings.")
            }
            try settings.save(to: store.root)

        case ("compatibility", 1):
            let pack = try store.pack
            let reports = Platform.allCases.map { Compatibility.check($0, pack: pack) }
            for report in reports { print(report.message) }
            let settings = try Preferences.load(from: store.root)
            let account = try signedInDayOne(in: store)
            if account != nil { print("Day One account adapter ready and preferred.") }
            else if let issue = dayOneAccountIssue(settings) { print(issue) }
            return reports.contains { $0.converter == nil && ($0.platform != .dayOne || account == nil) } ? 2 : 0
        case ("sync", 1), ("agent-tick", 1):
            let startedAt = Date()
            let automatic = arguments[0] == "agent-tick"
            let pack = try store.pack
            let account = try signedInDayOne(in: store)
            let accountIssueMarker = store.root.appendingPathComponent(".day-one-account-failure")
            var failed = false
            var readbacks: [Platform: SyncReport.Readback] = [:]
            for platform in Platform.allCases {
                do {
                    if platform == .dayOne {
                        if FileManager.default.fileExists(atPath: accountIssueMarker.path) {
                            try FileManager.default.removeItem(at: accountIssueMarker)
                        }
                        if let account {
                            do {
                                let count = try account.pull(into: Engine(store), limited: automatic)
                                readbacks[platform] = count.map { .account(entries: $0) } ?? .deferred
                            } catch {
                                try Data(error.localizedDescription.utf8).write(to: accountIssueMarker, options: .atomic)
                                throw error
                            }
                            continue
                        }
                    }
                    let report = Compatibility.check(platform, pack: pack)
                    try report.reportIfNeeded(store: store, persistent: automatic)
                    guard let converter = report.converter else {
                        readbacks[platform] = .unsupported
                        continue
                    }
                    let inbox = store.root.appendingPathComponent("inbox").appendingPathComponent(platform.rawValue)
                    guard FileManager.default.fileExists(atPath: inbox.path) else {
                        readbacks[platform] = .missingExport
                        continue
                    }
                    let engine = try Engine(store)
                    if try engine.watch(platform, using: converter) {
                        try store.save(engine.document)
                        readbacks[platform] = .importedExport
                    } else {
                        readbacks[platform] = .unchangedExport
                    }
                } catch {
                    readbacks[platform] = .failed
                    FileHandle.standardError.write(Data(("Could not process \(platform.rawValue): \(error.localizedDescription)\n").utf8))
                    failed = true
                }
            }
            try publishReview(in: store)
            let review = ReviewState.load(from: store.root)
            let items = review?.items ?? []
            let report = SyncReport(
                startedAt: startedAt, finishedAt: Date(), automatic: automatic,
                dayOne: readbacks[.dayOne] ?? .failed, apple: readbacks[.apple] ?? .failed,
                appleCreations: items.filter { $0.kind == .create }.count,
                reviewItems: items.count, issues: review?.compatibility.count ?? 0
            )
            try report.record(in: store.root)
            if !automatic { print(report.summary) }
            return failed ? 1 : 0
        case ("import-export", 3):
            let side = try platform(arguments[1])
            let report = Compatibility.check(side, pack: try store.pack)
            guard let converter = report.converter else { throw SyncError(report.message) }
            let engine = try Engine(store)
            try engine.importExport(Export(URL(fileURLWithPath: arguments[2]).standardizedFileURL), using: converter)
            try store.save(engine.document)
            try publishReview(in: store)
        case ("ingest", 3):
            let side = try platform(arguments[1])
            let export = try Export(URL(fileURLWithPath: arguments[2]))
            guard export.files == [export.source] else { throw SyncError("Ingest expects a normalized XML file.") }
            let input = try store.xml.parse(Data(contentsOf: export.source))
            let engine = try Engine(store)
            try engine.ingest(input, platform: side)
            try store.archive(export.files, from: export.base, platform: side, into: engine.database)
            guard try Export(export.source).fingerprint == export.fingerprint else {
                throw SyncError("Snapshot changed during processing. Retry with a completed file.")
            }
            try store.save(engine.document)
            if side == .apple { try publishReview(in: store) }
        case ("proposals", 2):
            let result = try Engine(store).proposals(for: platform(arguments[1]))
            FileHandle.standardOutput.write(result.xmlData)
        case ("apply-body", 3):
            let side = try platform(arguments[1])
            if side == .dayOne, let account = try signedInDayOne(in: store) {
                let target = try Engine(store).dayOneAccountUpdate(for: arguments[2])
                try account.update(target, store: store)
                try account.pull(into: Engine(store), limited: false)
                try publishReview(in: store)
            } else {
                let report = Compatibility.check(side, pack: try store.pack)
                guard report.converter != nil else { throw SyncError(report.message) }
                try Engine(store).bodyEdit(for: arguments[2], platform: side).apply()
            }
        case ("reset-create", 3):
            let file = try store.creationMarker(arguments[2], platform: platform(arguments[1]))
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            try publishReview(in: store)
        case ("apple-create-input", 2):
            let input = try Engine(store).appleCreateInput(for: arguments[1])
            FileHandle.standardOutput.write(input)
        case ("link", 3):
            let engine = try Engine(store)
            try engine.link(dayOne: arguments[1], apple: arguments[2])
            try store.save(engine.document)
            try publishReview(in: store)
        case ("resolve", 3):
            let engine = try Engine(store)
            try engine.resolve(arguments[1], using: platform(arguments[2]))
            try store.save(engine.document)
            try publishReview(in: store)
        case ("conflict", 2):
            let result = try Engine(store).conflict(arguments[1])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            FileHandle.standardOutput.write(try encoder.encode(result) + Data([10]))
        case ("merge-body", 4):
            let text = try String(contentsOfFile: arguments[3], encoding: .utf8)
            let engine = try Engine(store)
            try engine.mergeBody(arguments[1], revision: arguments[2], text: text)
            try store.save(engine.document)
            try publishReview(in: store)
        case ("update-converters", 3):
            guard ConverterPack.validDigest(arguments[2]) else { throw SyncError("Provide a trusted lowercase SHA-256 digest.") }
            _ = try store.pack
            let data: Data
            if let url = URL(string: arguments[1]), url.scheme != nil {
                data = try ConverterPack.download(from: url, to: store)
            } else {
                data = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
            }
            try ConverterPack.install(data, sha256: arguments[2], to: store)
            print("Activated converter pack \(arguments[2]).")
        default:
            throw SyncError(help)
        }
        return 0
    }
}

func signedInDayOne(in store: Store) throws -> DayOneAccount? {
    guard let account = DayOneAccount.configured(try Preferences.load(from: store.root)),
          account.isSignedIn(store: store) else { return nil }
    return account
}

func dayOneAccountIssue(_ settings: Preferences) -> String? {
    guard settings.dayOneAccountJournal != nil else { return nil }
    if DayOneAccount.configured(settings) == nil {
        return "Day One account CLI was not found. Install Automattic’s account CLI or set day-one-account-cli to its absolute path."
    }
    return "Day One account login is unavailable. Open Connect Day One in Journal Sync to sign in or check Keychain access."
}

func publishReview(in store: Store) throws {
    let pack = try store.pack
    let reports = Platform.allCases.map { Compatibility.check($0, pack: pack) }
    let account = try signedInDayOne(in: store)
    var issues = reports.filter { $0.converter == nil && ($0.platform != .dayOne || account == nil) }.map(\.message)
    var supported = Set(reports.filter { $0.converter != nil }.map(\.platform))
    if account != nil {
        supported.insert(.dayOne)
        let marker = store.root.appendingPathComponent(".day-one-account-failure")
        if let failure = try? String(contentsOf: marker, encoding: .utf8) { issues.append(failure) }
    } else if let issue = dayOneAccountIssue(try Preferences.load(from: store.root)) {
        issues.append(issue)
    }
    try Engine(store).publishReview(issues: issues, supported: supported)
}

umask(0o077)
do {
    exit(try command())
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
