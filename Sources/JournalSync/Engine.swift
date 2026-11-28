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

    @discardableResult
    func ingest(_ snapshot: XMLDocument, platform: Platform) throws -> Set<String> {
        try store.xml.validate(snapshot, as: platform.rawValue)
        let source = try store.xml.transform(snapshot.rootElement()!, using: platform.rawValue + "-to-master")
        let records = source.rootElement()!.elements(forName: "record")
        var index: [String: XMLElement] = [:]
        for entry in allEntries {
            if let record = record(in: entry, for: platform) { index[record.attribute("id")!] = entry }
        }
        var seen: Set<String> = []
        var observed: Set<String> = []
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
                if previous.xmlString == incoming.xmlString {
                    observed.insert(id)
                    continue
                }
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
            observed.insert(id)
        }
        if platform == .apple { try confirmAppleCreations(seen: seen) }
        return observed
    }

    private struct AppleCreation: Codable {
        let input: CreationInput
        let calendarDay: String?
        let knownIDs: Set<String>

        func matches(_ observation: XMLElement) -> Bool {
            guard !input.message.isEmpty || input.title?.isEmpty == false,
                  input.title == (observation.first("title")?.stringValue ?? ""),
                  input.message == (observation.first("body")?.stringValue ?? ""),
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

    func importExport(_ export: Export, using converter: ConverterPack.Mapping) throws -> Set<String> {
        let observed = try ingest(export.convert(using: converter, xml: store.xml), platform: converter.platform)
        try store.archive(export.files, from: export.base, platform: converter.platform, into: database)
        guard try Export(export.source).fingerprint == export.fingerprint else {
            throw SyncError("Export changed during processing. Retry with a completed snapshot.")
        }
        return observed
    }

    struct LinkChoice {
        let id: String
        let masterID: String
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
            return LinkChoice(id: id, masterID: entry.attribute("id")!,
                              label: String((name.isEmpty ? excerpt : name).prefix(74)) + date + " · " + id.suffix(8))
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
        attachAppleRecord(record(in: right, for: .apple)!, from: right, to: left)
    }

    private func attachAppleRecord(_ apple: XMLElement, from right: XMLElement, to left: XMLElement) {
        left.addChild(apple.duplicate())
        right.detach()
        reconcile(left)
    }

    @discardableResult
    func linkLikelyCopies() -> Bool {
        let candidates = copyCandidates()
        let indexed = Dictionary(uniqueKeysWithValues: allEntries.map { ($0.attribute("id")!, $0) })
        var linked = false
        for (id, candidate) in candidates.dayOne {
            guard case let .unique(appleID) = candidate, candidates.apple[appleID] == .unique(id),
                  let left = indexed[id], let right = indexed[appleID],
                  let dayOne = record(in: left, for: .dayOne), let apple = record(in: right, for: .apple),
                  dayOne.attribute("date") != nil, apple.attribute("date") != nil,
                  !body(apple).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  sameContent(dayOne, apple) else { continue }
            attachAppleRecord(apple, from: right, to: left)
            linked = true
        }
        return linked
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

    func observedBody(for id: String, in platform: Platform) -> String? {
        guard let entry = allEntries.first(where: { $0.attribute("id") == id }) else { return nil }
        return record(in: entry, for: platform).map(body)
    }

    private func sameContent(_ lhs: XMLElement, _ rhs: XMLElement) -> Bool {
        if lhs.attribute("platform") != rhs.attribute("platform") {
            let dayOne = lhs.attribute("platform") == Platform.dayOne.rawValue ? lhs : rhs
            let apple = dayOne === lhs ? rhs : lhs
            let appleTitle = apple.first("title")?.stringValue ?? ""
            if (dayOne.first("title")?.stringValue ?? "") != appleTitle || body(dayOne) != body(apple) {
                let projection = appleText(for: dayOne)
                guard projection.title == appleTitle, projection.plain == body(apple) else { return false }
            }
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

    private func reviewTitle(_ proposal: XMLElement?, dayOne: XMLElement?) -> String {
        let title = proposal?.first("title")?.stringValue
        if let title, !title.isEmpty { return title }
        if let dayOne {
            let inferred = appleText(for: dayOne).title
            if !inferred.isEmpty { return inferred }
        }
        return "Untitled entry"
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
            guard !text.requiresFormatting,
                  text.title == (destination.first("title")?.stringValue ?? "") else { return nil }
            after = text.plain
        }
        guard body(destination) != after else { return nil }
        return JournalBodyEdit(platform: platform, before: body(destination), after: after)
    }

    func publishReview(issues: [String], supported: Set<Platform>, observed: [Platform: Set<String>]? = nil) throws {
        var items: [ReviewState.Item] = []
        var batchEligibleIDs: Set<String> = []
        let indexed = Dictionary(uniqueKeysWithValues: allEntries.map { ($0.attribute("id")!, $0) })
        for entry in allEntries where entry.attribute("conflict") == "true" {
            let name = reviewTitle(nil, dayOne: record(in: entry, for: .dayOne))
            items.append(.init(id: entry.attribute("id")!, title: name, kind: .conflict))
        }
        for platform in Platform.allCases where supported.contains(platform) {
            let proposals = try proposals(for: platform)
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
                let source = platform == .apple ? record(in: entry, for: .dayOne) : nil
                let creationRevision = kind == .create || kind == .dayOneCreate ? revision(of: entry) : nil
                if creationRevision != nil,
                   let sourceID = record(in: entry, for: platform.other)?.attribute("id"),
                   observed?[platform.other]?.contains(sourceID) == true {
                    batchEligibleIDs.insert(id)
                }
                items.append(.init(id: id, title: reviewTitle(proposal, dayOne: source), kind: kind,
                                   creationRevision: creationRevision))
            }
        }
        let titles = Dictionary(items.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let possibleCopies = copyCandidates()
        func observation(_ record: XMLElement?, in platform: Platform) -> ReviewState.PreviewEntry.Observation? {
            guard let record, let id = record.attribute("id") else { return nil }
            return .init(modified: record.attribute("modified"), entryDate: record.attribute("date"),
                         nativeID: id, seenInRun: observed?[platform]?.contains(id))
        }
        let preview = allEntries.map { entry in
            let id = entry.attribute("id")!
            let dayOne = record(in: entry, for: .dayOne)
            let apple = record(in: entry, for: .apple)
            let title = titles[id] ?? reviewTitle(apple, dayOne: dayOne)
            let unavailable = Platform.allCases.filter { platform in
                !supported.contains(platform) &&
                    proposalSource(for: platform, entry: entry, destination: record(in: entry, for: platform)) != nil
            }
            return ReviewState.PreviewEntry(id: id, title: title,
                dayOne: observation(dayOne, in: .dayOne),
                apple: observation(apple, in: .apple),
                unavailableDestinations: unavailable,
                possibleExistingCopy: possibleCopies.dayOne[id] != nil || possibleCopies.apple[id] != nil)
        }
        try ReviewState(items: items, compatibility: issues, preview: preview, previewVersion: ReviewState.currentPreviewVersion,
                        batchEligibleIDs: observed == nil ? nil : batchEligibleIDs).save(to: store.root)
    }

    private enum CopyCandidate: Equatable {
        case unique(String)
        case ambiguous

        init(_ ids: [String]) {
            self = ids.count == 1 ? .unique(ids[0]) : .ambiguous
        }

        func combining(_ other: Self) -> Self { self == other ? self : .ambiguous }
    }

    private func copyCandidates() -> (dayOne: [String: CopyCandidate], apple: [String: CopyCandidate]) {
        struct Content: Hashable {
            let title: String
            let body: String
        }
        var dayOneIDs: [Content: [String]] = [:]
        var appleIDs: [Content: [String]] = [:]
        for entry in allEntries {
            let id = entry.attribute("id")!
            switch (record(in: entry, for: .dayOne), record(in: entry, for: .apple)) {
            case let (dayOne?, nil):
                let native = Content(title: dayOne.first("title")?.stringValue ?? "", body: body(dayOne))
                let text = appleText(for: dayOne)
                let projected = Content(title: text.title, body: text.plain)
                dayOneIDs[native, default: []].append(id)
                if native != projected { dayOneIDs[projected, default: []].append(id) }
            case let (nil, apple?):
                let content = Content(title: apple.first("title")?.stringValue ?? "", body: body(apple))
                appleIDs[content, default: []].append(id)
            default: break
            }
        }
        var dayOneMatches: [String: CopyCandidate] = [:]
        var appleMatches: [String: CopyCandidate] = [:]
        for (content, ids) in dayOneIDs where !content.title.isEmpty || !content.body.isEmpty {
            guard let other = appleIDs[content] else { continue }
            let apple = CopyCandidate(other)
            let dayOne = CopyCandidate(ids)
            for id in ids { dayOneMatches[id] = dayOneMatches[id]?.combining(apple) ?? apple }
            for id in other { appleMatches[id] = appleMatches[id]?.combining(dayOne) ?? dayOne }
        }
        return (dayOneMatches, appleMatches)
    }

    struct CreationInput: Codable {
        let title: String?
        let message: String
        let date: String?
        let bookmarked: Bool?
    }

    func verifyCreationRevision(for id: String, expected: String?) throws {
        guard let expected else { return }
        guard let entry = allEntries.first(where: { $0.attribute("id") == id }), revision(of: entry) == expected else {
            throw SyncError("This entry changed after the preview. Run again before creating its copy.")
        }
    }

    struct AppleShortcutInput: Codable {
        let title: String
        let message: String
        let html: String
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
            html: try text.html(using: store.xml),
            date: entry.date ?? ISO8601DateFormatter().string(from: Date()),
            bookmarked: entry.bookmarked ?? false
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload) + Data([10])
    }

    private func proposalSource(for platform: Platform, entry: XMLElement, destination: XMLElement?) -> XMLElement? {
        if let merged = entry.first("mergedBody"), let destination {
            return body(destination) == (merged.stringValue ?? "") ? nil : destination
        }
        guard entry.attribute("winner") == platform.other.rawValue,
              let source = record(in: entry, for: platform.other) else { return nil }
        if let destination, sameContent(source, destination) { return nil }
        return source
    }

    func proposals(for platform: Platform) throws -> XMLDocument {
        let output = XMLElement(name: "records")
        for entry in allEntries {
            let destination = record(in: entry, for: platform)
            guard let source = proposalSource(for: platform, entry: entry, destination: destination) else { continue }
            let proposal = source.duplicate()
            if let merged = entry.first("mergedBody"), destination != nil {
                proposal.first("body")?.stringValue = merged.stringValue ?? ""
                proposal.first("native")?.detach()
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
