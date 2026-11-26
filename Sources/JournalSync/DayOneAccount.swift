import Darwin
import Foundation

struct DayOneAccount {
    let executable: String
    let journal: String
    let profile: String?

    static func configured(_ settings: Preferences) -> DayOneAccount? {
        guard let journal = settings.dayOneAccountJournal, let executable = availableCLI(settings) else { return nil }
        return DayOneAccount(executable: executable, journal: journal, profile: settings.dayOneAccountProfile)
    }

    static func availableCLI(_ settings: Preferences) -> String? {
        let local = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/dayone").path
        let defaults = [local, "/opt/homebrew/bin/dayone", "/usr/local/bin/dayone"]
        let paths = settings.dayOneAccountCLI.map { [$0] } ?? defaults
        return paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    func supportsAccountSetup(store: Store) -> Bool { encryptionCheck(store: store) != nil }

    func isSignedIn(store: Store) -> Bool {
        sessionDetails(store: store)?["session"] as? String == "present"
    }

    func keyIsInKeychain(store: Store) -> Bool {
        sessionDetails(store: store)?["key_source"] as? String == "keychain"
    }

    private func sessionDetails(store: Store) -> [String: Any]? {
        encryptionCheck(store: store)?["details"] as? [String: Any]
    }

    private func encryptionCheck(store: Store) -> [String: Any]? {
        guard let doctor = try? json(["doctor"], store: store),
              let checks = doctor["checks"] as? [[String: Any]] else { return nil }
        return checks.first { $0["check"] as? String == "session_encryption" }
    }

    private var prefix: [String] { profile.map { ["--profile", $0] } ?? [] }

    private var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["DAYONE_TELEMETRY"] = "0"
        environment["DAYONE_NO_UPDATE_NOTIFIER"] = "1"
        let bin = URL(fileURLWithPath: executable).deletingLastPathComponent().path
        environment["PATH"] = bin + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        return environment
    }

    func signIn(email: String, password: String) throws {
        let pipe = try credentialPipe(password)
        defer { try? pipe.fileHandleForReading.close() }
        let status = try run(executable, prefix + ["--api-host", "https://dayone.me", "auth", "login", "--email=" + email, "--password-stdin"],
                             quiet: true, input: pipe.fileHandleForReading, environment: environment, timeout: 120)
        guard status == 0 else { throw SyncError("Day One could not sign in. Check your email and Day One password.") }
    }

    func saveEncryptionKey(_ key: String, store: Store) throws {
        let pipe = try credentialPipe(key)
        defer { try? pipe.fileHandleForReading.close() }
        let result = try json(["auth", "key-set", "--key-stdin"], store: store, input: pipe.fileHandleForReading, interactiveKeychain: true)
        guard result["ok"] as? Bool == true, result["storage"] as? String == "keychain" else {
            throw SyncError("The official helper did not confirm Keychain storage. Unlock your login Keychain, approve any permission prompt, and try again. The helper may have stored the key in its own database.")
        }
    }

    private func credentialPipe(_ value: String) throws -> Pipe {
        guard !value.isEmpty, value.utf8.count <= 2_048, !value.contains("\n"), !value.contains("\r") else {
            throw SyncError("Enter a valid single-line credential.")
        }
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data((value + "\n").utf8))
        try pipe.fileHandleForWriting.close()
        return pipe
    }

    struct JournalChoice: Sendable {
        let id: String
        let name: String
    }

    func journals(store: Store) throws -> [JournalChoice] {
        try synchronize(in: store, interactiveKeychain: true)
        return try list(["list", "journals", "--limit", "100"], store: store).compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            return JournalChoice(id: id, name: item["name"] as? String ?? id)
        }
    }

    private func json(_ arguments: [String], store: Store, input: FileHandle? = nil,
                      interactiveKeychain: Bool = false) throws -> [String: Any] {
        let file = store.root.appendingPathComponent(".day-one-cli-\(UUID().uuidString).json")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        let terminal = try interactiveKeychain ? makeKeychainTerminal() : nil
        defer { try? terminal?.close() }
        let status = try run(executable, prefix + arguments, quiet: true, input: input, output: output,
                             environment: environment, timeout: 120, errorOutput: terminal)
        guard status == 0,
              let result = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
            throw SyncError("The Day One account CLI could not complete \(arguments.prefix(2).joined(separator: " ")). Open Connect Day One in Journal Sync to check the login, selected journal, and Keychain access.")
        }
        return result
    }

    // The official helper enables macOS Keychain dialogs only when one descriptor is a TTY.
    // Keep credentials on a separate pipe and discard diagnostic output from the pseudo-terminal.
    private func makeKeychainTerminal() throws -> FileHandle {
        var master: Int32 = -1
        var slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else {
            throw SyncError("Could not prepare the Day One helper for a Keychain prompt.")
        }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(slave, F_SETFD, FD_CLOEXEC)
        let reader = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        DispatchQueue.global(qos: .utility).async {
            defer { try? reader.close() }
            while let data = try? reader.read(upToCount: 8_192), !data.isEmpty {}
        }
        return FileHandle(fileDescriptor: slave, closeOnDealloc: true)
    }

    private func list(_ command: [String], store: Store) throws -> [[String: Any]] {
        var collected: [[String: Any]] = []
        var cursors = Set<String>()
        var cursor: String?
        repeat {
            let arguments = command + (cursor.map { ["--cursor", $0] } ?? [])
            let page = try json(arguments, store: store)
            guard page["ok"] as? Bool == true, let items = page["items"] as? [[String: Any]],
                  let more = page["has_more"] as? Bool else {
                throw SyncError("The Day One account CLI returned an unsupported list format.")
            }
            collected.append(contentsOf: items)
            cursor = nil
            if more {
                guard let next = page["next_cursor"] as? String, !next.isEmpty, cursors.insert(next).inserted else {
                    throw SyncError("The Day One account CLI did not advance to the next page.")
                }
                cursor = next
            }
        } while cursor != nil

        return collected
    }

    private func synchronize(in store: Store, interactiveKeychain: Bool = false) throws {
        guard try json(["sync"], store: store, interactiveKeychain: interactiveKeychain)["ok"] as? Bool == true else {
            throw SyncError("The Day One account CLI did not report a successful sync.")
        }
    }

    @discardableResult
    func pull(into engine: Engine, limited: Bool) throws -> Int? {
        let store = engine.store
        let marker = store.root.appendingPathComponent(".day-one-account-last-pull")
        let identity = digest(Data([executable, journal, profile ?? ""].joined(separator: "\n").utf8))
        if limited,
           (try? String(contentsOf: marker, encoding: .utf8)) == identity,
           let attrs = try? FileManager.default.attributesOfItem(atPath: marker.path),
           let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < 300 {
            return nil
        }

        try synchronize(in: store)
        let entries = try list(["list", "entries", "--journal-id", journal, "--limit", "100", "--sort-method", "editDate"], store: store)
        let path = store.root.appendingPathComponent(".day-one-account-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: path) }
        let file = path.appendingPathComponent("day-one-account.json")
        let data = try JSONSerialization.data(withJSONObject: ["journalID": journal, "entries": entries], options: [.sortedKeys])
        try data.write(to: file)
        let xml = try store.xml
        let raw = XMLElement(name: "jsonEntries")
        for var entry in entries {
            entry["_journalSyncJournalID"] = journal
            if let id = entry["id"] as? String { entry["id"] = dayOneID(id) }
            if let date = parseEpochOrISO(entry["date"]) {
                entry["date"] = date
            }
            if let modified = parseEpochOrISO(entry["user_edit_date"]), editDate(modified) != nil {
                entry["user_edit_date"] = modified
            } else {
                entry.removeValue(forKey: "user_edit_date")
            }
            try appendJournalJSON(entry, into: raw, nativeFormat: "day-one-account-json")
        }
        let snapshot = try xml.transform(raw, using: "day-one-account-v1")
        try engine.ingest(snapshot, platform: .dayOne)
        try store.archive([file], from: path, platform: .dayOne, into: engine.database)
        try store.save(engine.document)
        try Data(identity.utf8).write(to: marker, options: .atomic)
        return entries.count
    }

    func update(_ target: Engine.DayOneAccountUpdate, store: Store) throws {
        guard target.journal == journal else {
            throw SyncError("The pending entry belongs to a different Day One journal.")
        }
        try synchronize(in: store)
        let live = try json(["entry", "read", "--journal-id", journal, "--entry-id", target.entry], store: store)
        guard live["ok"] as? Bool == true, let entry = live["entry"] as? [String: Any],
              entry["body"] as? String == target.before,
              let stamp = editDate(parseEpochOrISO(live["user_edit_date"])), stamp == editDate(target.modified),
              !["deletedAt", "deleted_at"].contains(where: { entry[$0] != nil && !(entry[$0] is NSNull) }) else {
            throw SyncError("Day One changed since the last account snapshot. Sync and review the proposal again.")
        }
        guard (entry["moments"] as? [Any] ?? []).isEmpty,
              (entry["attachments"] as? [Any] ?? []).isEmpty else {
            throw SyncError("Use Day One to edit this entry and preserve its existing attachments.")
        }
        try write(target.after, args: ["--entry-id", target.entry], store: store)
    }

    func create(_ entry: Engine.CreationInput, store: Store) throws {
        try synchronize(in: store)
        let title = entry.title.map { "# " + $0 + "\n\n" } ?? ""
        let flags = entry.date.map { ["--date", $0] } ?? []
        try write(title + entry.message, args: flags, store: store)
    }

    private func write(_ text: String, args: [String], store: Store) throws {
        let file = store.root.appendingPathComponent(".day-one-account-body-\(UUID().uuidString)")
        try Data(text.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let result = try json(["entry", "write", "--journal-id", journal, "--body-stdin"] + args,
                              store: store, input: input)
        guard result["ok"] as? Bool == true, let operation = result["outbox_id"] as? String else {
            throw SyncError("The Day One account CLI did not confirm its local write.")
        }
        try synchronize(in: store)
        let outbox = try json(["outbox", "list"], store: store)
        if outbox["ok"] as? Bool == true, let items = outbox["items"] as? [[String: Any]],
           !items.contains(where: { ($0["id"] as? String ?? $0["outbox_id"] as? String) == operation }) {
            return
        }
        throw SyncError("Check the official Day One CLI outbox for the write before retrying.")
    }
}

private func parseEpochOrISO(_ value: Any?) -> String? {
    let text = value as? String ?? (value as? NSNumber)?.stringValue
    guard let text, !text.isEmpty else { return nil }
    if let epoch = Int64(text) {
        guard abs(Double(epoch)) < 10_000_000_000_000_000 else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: Double(epoch) / 1_000))
    }
    if text.count == 10 || editDate(text) != nil { return text }
    return nil
}
