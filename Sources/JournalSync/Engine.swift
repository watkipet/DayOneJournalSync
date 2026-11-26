import Foundation

struct Engine {
    let store: Store
    let document: XMLDocument
    var database: XMLElement { document.rootElement()! }
    private var entries: XMLElement { database.first("entries")! }
    private var allEntries: [XMLElement] { entries.elements(forName: "entry") }

    init(_ store: Store) throws {
        self.store = store
        document = try store.load()
    }

    func ingest(_ snapshot: XMLDocument, platform: Platform) throws {
        try store.xml.validate(snapshot, as: platform.rawValue)
        let source = try store.xml.transform(snapshot.rootElement()!, using: platform.rawValue + "-to-master")
        let records = source.rootElement()!.elements(forName: "record")
        var index: [String: XMLElement] = [:]
        for entry in allEntries {
            if let record = record(in: entry, for: platform) { index[record.attribute("id")!] = entry }
        }
        var seen: Set<String> = []
        for incoming in records {
            guard let id = incoming.attribute("id"), seen.insert(id).inserted else {
                throw SyncError("Snapshot contains a missing or repeated native ID.")
            }
            guard incoming.attribute("modified") == nil || editDate(incoming.attribute("modified")) != nil else {
                throw SyncError("Edit timestamps must include a UTC offset.")
            }
            let entry = index[id] ?? entries.append("entry")
            if entry.attribute("id") == nil { entry.set("id", UUID().uuidString) }
            if let previous = record(in: entry, for: platform) {
                if previous.xmlString == incoming.xmlString { continue }
                if let old = editDate(previous.attribute("modified")) {
                    guard let new = editDate(incoming.attribute("modified")), new >= old else { continue }
                    if new == old {
                        guard sameContent(previous, incoming) else {
                            throw SyncError("A native entry has different content at the same edit timestamp.")
                        }
                    }
                }
                if !sameContent(previous, incoming) {
                    entry.set("preferred", nil)
                    if let merge = entry.first("mergedBody"), body(incoming) != (merge.stringValue ?? ""),
                       body(previous) != body(incoming) {
                        merge.detach()
                    }
                }
                previous.detach()
            }
            // Keep observations ahead of their baseline and any staged merge.
            if let firstMetadata = entry.first("base") ?? entry.first("mergedBody") {
                entry.insertChild(incoming.duplicate(), at: firstMetadata.index)
            } else {
                entry.addChild(incoming.duplicate())
            }
            reconcile(entry)
        }
        if platform == .apple { try confirmAppleCreations(seen: seen) }
    }

    private struct AppleCreation: Codable {
        let input: CreationInput
        let calendarDay: String?
        let knownIDs: Set<String>

        func matches(_ observation: XMLElement) -> Bool {
            guard !input.message.isEmpty,
                  input.title == (observation.first("title")?.stringValue ?? ""),
                  input.message == observation.first("body")?.stringValue,
                  let calendarDay, let date = observation.attribute("date") else { return false }
            if let bookmark = observation.first("bookmark")?.stringValue,
               input.bookmarked != (bookmark == "true" || bookmark == "1") { return false }
            if date.count == 10 { return calendarDay == date }
            guard let instant = editDate(date) else { return false }
            return instant == editDate(input.date)
        }
    }

    func prepareAppleCreation(for id: String, payload: URL) throws {
        let data = try appleCreateInput(for: id)
        let input = try JSONDecoder().decode(CreationInput.self, from: data)
        let knownIDs = Set(allEntries.compactMap { record(in: $0, for: .apple)?.attribute("id") })
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let day = input.date?.count == 10 ? input.date : editDate(input.date).map(formatter.string(from:))
        let pending = AppleCreation(input: input, calendarDay: day, knownIDs: knownIDs)
        try data.write(to: payload, options: .atomic)
        try JSONEncoder().encode(pending).write(to: store.creationMarker(id, platform: .apple), options: .atomic)
    }

    private func confirmAppleCreations(seen: Set<String>) throws {
        let pending = allEntries.compactMap { entry -> (XMLElement, AppleCreation)? in
            guard record(in: entry, for: .apple) == nil, record(in: entry, for: .dayOne) != nil,
                  let id = entry.attribute("id"),
                  let data = try? Data(contentsOf: store.creationMarker(id, platform: .apple)),
                  let creation = try? JSONDecoder().decode(AppleCreation.self, from: data) else { return nil }
            return (entry, creation)
        }
        let candidates = allEntries.filter { record(in: $0, for: .dayOne) == nil }
        for (entry, creation) in pending where !creation.knownIDs.isEmpty {
            let matches = candidates.filter { candidate in
                guard let apple = record(in: candidate, for: .apple) else { return false }
                return creation.matches(apple)
            }
            guard matches.count == 1, let candidate = matches.first,
                  let apple = record(in: candidate, for: .apple),
                  let id = apple.attribute("id"), seen.contains(id), !creation.knownIDs.contains(id),
                  pending.filter({ $0.1.matches(apple) }).count == 1,
                  let dayOne = record(in: entry, for: .dayOne)?.attribute("id") else { continue }
            try link(dayOne: dayOne, apple: id)
        }
    }

    func importExport(_ export: Export, using converter: ConverterPack.Mapping) throws {
        try ingest(export.convert(using: converter, xml: store.xml), platform: converter.platform)
        try store.archive(export.files, from: export.base, platform: converter.platform, into: database)
        guard try Export(export.source).fingerprint == export.fingerprint else {
            throw SyncError("Export changed during processing. Retry with a completed snapshot.")
        }
    }

    func watch(_ platform: Platform, using converter: ConverterPack.Mapping) throws -> Bool {
        let source = store.root.appendingPathComponent("inbox").appendingPathComponent(platform.rawValue)
        guard FileManager.default.fileExists(atPath: source.path) else { return false }
        let sourceExport = try Export(source)
        let watch = database.elements(forName: "watch").first { $0.attribute("platform") == platform.rawValue }
        let fingerprint = digest(Data(try (sourceExport.fingerprint + store.pack.directory.lastPathComponent + converter.build).utf8))
        guard watch?.attribute("fingerprint") != fingerprint else { return false }
        try importExport(sourceExport, using: converter)
        let checkpoint = watch ?? database.append("watch")
        checkpoint.set("platform", platform.rawValue)
        checkpoint.set("fingerprint", fingerprint)
        return true
    }

    struct LinkChoice {
        let id: String
        let label: String
    }

    func unlinkedEntries(for platform: Platform) -> [LinkChoice] {
        allEntries.compactMap { entry in
            guard record(in: entry, for: platform.other) == nil,
                  let observation = record(in: entry, for: platform),
                  let id = observation.attribute("id") else { return nil }
            let name = observation.first("title")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let excerpt = body(observation).split(whereSeparator: \.isNewline).first.map(String.init) ?? "Untitled"
            let date = observation.attribute("date").map { " · " + String($0.prefix(10)) } ?? ""
            return LinkChoice(id: id, label: String((name.isEmpty ? excerpt : name).prefix(74)) + date + " · " + id.suffix(8))
        }
    }

    func link(dayOne: String, apple: String) throws {
        guard let left = allEntries.first(where: { record(in: $0, for: .dayOne)?.attribute("id") == dayOne }),
              let right = allEntries.first(where: { record(in: $0, for: .apple)?.attribute("id") == apple }) else {
            throw SyncError("Import both native IDs before linking.")
        }
        if left === right { return }
        guard record(in: left, for: .apple) == nil, record(in: right, for: .dayOne) == nil else {
            throw SyncError("One of those native IDs already has a different link.")
        }
        left.addChild(record(in: right, for: .apple)!.duplicate())
        right.detach()
        reconcile(left)
    }

    func resolve(_ id: String, using platform: Platform) throws {
        guard let entry = allEntries.first(where: { $0.attribute("id") == id }),
              record(in: entry, for: platform) != nil else {
            throw SyncError("No observation from that platform exists for the specified master ID.")
        }
        entry.first("mergedBody")?.detach()
        entry.set("preferred", platform.rawValue)
        reconcile(entry)
    }

    private func record(in entry: XMLElement, for platform: Platform) -> XMLElement? {
        entry.elements(forName: "record").first { $0.attribute("platform") == platform.rawValue }
    }

    private func reconcile(_ entry: XMLElement) {
        entry.set("winner", nil)
        entry.set("conflict", nil)
        guard let left = record(in: entry, for: .dayOne), let right = record(in: entry, for: .apple) else {
            entry.set("winner", (record(in: entry, for: .dayOne) != nil ? Platform.dayOne : .apple).rawValue)
            return
        }

        if let merge = entry.first("mergedBody") {
            let text = merge.stringValue ?? ""
            guard body(left) == text, body(right) == text else { return }
            merge.detach()
        }
        if sameContent(left, right) {
            entry.set("preferred", nil)
            entry.set("winner", Platform.dayOne.rawValue)
            if entry.first("base").map({ sameContent($0, left) }) != true {
                entry.first("base")?.detach()
                let base = left.duplicate()
                base.name = "base"
                base.set("modified", nil)
                entry.addChild(base)
            }
        } else if let preferred = entry.attribute("preferred") {
            entry.set("winner", preferred)
        } else if let base = entry.first("base") {
            let dayOneChanged = !sameContent(base, left)
            let appleChanged = !sameContent(base, right)
            if dayOneChanged != appleChanged {
                entry.set("winner", (dayOneChanged ? Platform.dayOne : .apple).rawValue)
            } else {
                entry.set("conflict", "true")
            }
        } else if let dayOneTime = editDate(left.attribute("modified")),
                  let appleTime = editDate(right.attribute("modified")), dayOneTime != appleTime {
            entry.set("winner", (dayOneTime > appleTime ? Platform.dayOne : .apple).rawValue)
        } else {
            entry.set("conflict", "true")
        }
    }

    private func body(_ observation: XMLElement) -> String { observation.first("body")?.stringValue ?? "" }

    private func sameContent(_ lhs: XMLElement, _ rhs: XMLElement) -> Bool {
        if lhs.attribute("platform") != rhs.attribute("platform") {
            let dayOne = lhs.attribute("platform") == Platform.dayOne.rawValue ? lhs : rhs
            let apple = dayOne === lhs ? rhs : lhs
            let projection = appleText(for: dayOne)
            guard projection.title == (apple.first("title")?.stringValue ?? ""),
                  projection.plain == body(apple) else { return false }
        } else {
            guard (lhs.first("title")?.stringValue ?? "") == (rhs.first("title")?.stringValue ?? ""),
                  body(lhs) == body(rhs) else { return false }
        }
        if let date = lhs.attribute("date"), let other = rhs.attribute("date") {
            if date.count == 10 || other.count == 10 {
                guard date.prefix(10) == other.prefix(10) else { return false }
            } else if date != other && (editDate(date) == nil || editDate(date) != editDate(other)) {
                return false
            }
        }
        if let bookmark = lhs.first("bookmark")?.stringValue, let other = rhs.first("bookmark")?.stringValue,
           (bookmark == "1" || bookmark == "true") != (other == "1" || other == "true") {
            return false
        }
        return true
    }

    private func appleText(for record: XMLElement) -> AppleJournalText {
        AppleJournalText(title: record.first("title")?.stringValue, body: body(record), native: record.first("native"))
    }

    private func revision(of entry: XMLElement) -> String { digest(Data(entry.xmlString.utf8)) }

    func conflict(_ id: String) throws -> TextConflict {
        guard let entry = allEntries.first(where: { $0.attribute("id") == id }),
              entry.attribute("conflict") == "true",
              let dayOne = record(in: entry, for: .dayOne), let apple = record(in: entry, for: .apple) else {
            throw SyncError("This conflict has changed. Refresh before choosing a resolution.")
        }
        return TextConflict(revision: revision(of: entry), dayOne: body(dayOne),
                            base: entry.first("base").map(body), apple: body(apple))
    }

    func mergeBody(_ id: String, revision expected: String, text: String) throws {
        let conflict = try conflict(id)
        guard conflict.revision == expected,
              let entry = allEntries.first(where: { $0.attribute("id") == id }) else {
            throw SyncError("The conflict changed while it was open. Review the latest versions.")
        }
        entry.set("preferred", nil)
        entry.append("mergedBody", text)
        reconcile(entry)
    }

    struct DayOneAccountUpdate {
        let journal: String
        let entry: String
        let modified: String
        let before: String
        let after: String
    }

    func dayOneAccountUpdate(for id: String) throws -> DayOneAccountUpdate {
        let edit = try bodyEdit(for: id, platform: .dayOne)
        guard let master = allEntries.first(where: { $0.attribute("id") == id }),
              let observation = record(in: master, for: .dayOne),
              let modified = observation.attribute("modified"),
              let native = observation.first("native"), native.attribute("format") == "day-one-account-json",
              let encoded = native.stringValue,
              let fields = try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any],
              let journal = fields["_journalSyncJournalID"] as? String,
              let raw = fields["body"] as? String,
              let entry = observation.attribute("id") else {
            throw SyncError("Sync the Day One account to obtain the current entry and edit timestamp before writing.")
        }
        return DayOneAccountUpdate(journal: journal, entry: entry, modified: modified, before: raw, after: edit.after)
    }

    func bodyEdit(for id: String, platform: Platform) throws -> JournalBodyEdit {
        let output = try proposals(for: platform)
        guard let proposal = output.rootElement()?.elements(forName: "entry").first(where: { $0.attribute("syncID") == id }),
              let entry = allEntries.first(where: { $0.attribute("id") == id }),
              let edit = bodyEdit(proposal, entry: entry, platform: platform) else {
            throw SyncError("The master ID has no pending change to a nonempty body in \(platform.rawValue).")
        }
        return edit
    }

    private func bodyEdit(_ proposal: XMLElement, entry: XMLElement, platform: Platform) -> JournalBodyEdit? {
        guard let destination = record(in: entry, for: platform),
              var after = proposal.first(platform == .apple ? "message" : "text")?.stringValue,
              !body(destination).isEmpty else { return nil }
        if platform == .apple, entry.first("mergedBody") == nil, let source = record(in: entry, for: .dayOne) {
            let text = appleText(for: source)
            // Accessibility replaces selected text as plain text. Leave rich edits for review.
            guard text.markdown == text.plain,
                  text.title == (destination.first("title")?.stringValue ?? "") else { return nil }
            after = text.plain
        }
        guard body(destination) != after else { return nil }
        return JournalBodyEdit(platform: platform, before: body(destination), after: after)
    }

    func publishReview(issues: [String], supported: Set<Platform>) throws {
        var proposalBytes = Data()
        var items: [ReviewState.Item] = []
        let indexed = Dictionary(uniqueKeysWithValues: allEntries.map { ($0.attribute("id")!, $0) })
        for entry in allEntries where entry.attribute("conflict") == "true" {
            let name = record(in: entry, for: .dayOne)?.first("title")?.stringValue
            items.append(.init(id: entry.attribute("id")!, title: name ?? "Untitled entry", kind: .conflict))
        }
        for platform in Platform.allCases where supported.contains(platform) {
            let proposals = try proposals(for: platform)
            proposalBytes.append(proposals.xmlData)
            for proposal in proposals.rootElement()!.elements(forName: "entry") {
                guard let id = proposal.attribute("syncID"), let entry = indexed[id] else { continue }
                let kind: ReviewState.Kind
                if proposal.attribute("id") == nil {
                    let awaitingExport = FileManager.default.fileExists(atPath: store.creationMarker(id, platform: platform).path)
                    if platform == .apple {
                        kind = awaitingExport ? .checkApple : .create
                    } else {
                        kind = awaitingExport ? .awaitingExport : .dayOneCreate
                    }
                } else {
                    let canEdit = bodyEdit(proposal, entry: entry, platform: platform) != nil
                    if platform == .apple {
                        kind = canEdit ? .edit : .review
                    } else {
                        kind = canEdit ? .dayOneEdit : .dayOneReview
                    }
                }
                items.append(.init(id: id, title: proposal.first("title")?.stringValue ?? "Untitled entry", kind: kind))
            }
        }
        let pending = items.filter { $0.kind != .awaitingExport }
        let key = pending.map { $0.id + $0.kind.rawValue }.joined(separator: "|") + issues.joined(separator: "|")
        let revision = key.isEmpty ? nil : digest(Data(key.utf8) + proposalBytes)
        try ReviewState(items: items, compatibility: issues, notificationRevision: revision).save(to: store.root)
    }

    struct CreationInput: Codable {
        let title: String?
        let message: String
        let date: String?
        let bookmarked: Bool?
    }

    struct AppleShortcutInput: Codable {
        let title: String
        let message: String
        let markdown: String?
        let date: String
        let bookmarked: Bool
    }

    func creationInput(for id: String, platform: Platform) throws -> CreationInput {
        let candidates = try proposals(for: platform).rootElement()!.elements(forName: "entry")
        guard let proposal = candidates.first(where: { $0.attribute("syncID") == id }),
              proposal.attribute("id") == nil else {
            throw SyncError("The master ID does not have a new \(platform.rawValue) entry proposal.")
        }
        let bookmarked = proposal.first(platform == .apple ? "bookmarked" : "starred")?.stringValue
        return CreationInput(title: proposal.first("title")?.stringValue,
                             message: proposal.first(platform == .apple ? "message" : "text")?.stringValue ?? "",
                             date: proposal.attribute("date"), bookmarked: bookmarked.map { $0 == "1" || $0 == "true" })
    }

    func appleCreateInput(for id: String) throws -> Data {
        let entry = try creationInput(for: id, platform: .apple)
        let source = allEntries.first { $0.attribute("id") == id }.flatMap { record(in: $0, for: .dayOne) }
        let text = AppleJournalText(title: entry.title, body: entry.message, native: source?.first("native"))
        let payload = AppleShortcutInput(
            title: text.title,
            message: text.plain,
            markdown: text.markdown,
            date: entry.date ?? ISO8601DateFormatter().string(from: Date()),
            bookmarked: entry.bookmarked ?? false
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload) + Data([10])
    }

    func proposals(for platform: Platform) throws -> XMLDocument {
        let output = XMLElement(name: "records")
        for entry in allEntries {
            let destination = record(in: entry, for: platform)
            let proposal: XMLElement
            if let merged = entry.first("mergedBody"), let destination {
                let replacement = merged.stringValue ?? ""
                guard body(destination) != replacement else { continue }
                proposal = destination.duplicate()
                proposal.first("body")?.stringValue = replacement
                proposal.first("native")?.detach()
            } else {
                guard entry.attribute("winner") == platform.other.rawValue,
                      let source = record(in: entry, for: platform.other) else { continue }
                if let destination, sameContent(source, destination) { continue }
                proposal = source.duplicate()
            }
            proposal.set("syncID", entry.attribute("id"))
            if let destination {
                proposal.set("destinationID", destination.attribute("id"))
                proposal.set("expectedRevision", digest(Data(destination.xmlString.utf8)))
            }
            output.addChild(proposal)
        }
        let result = try store.xml.transform(output, using: "master-to-" + platform.rawValue)
        try store.xml.validate(result, as: platform.rawValue)
        return result
    }
}

struct TextConflict: Encodable {
    let revision: String
    let dayOne: String
    let base: String?
    let apple: String
}
