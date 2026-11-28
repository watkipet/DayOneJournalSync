import Foundation

struct Preferences: Codable {
    static let journalSyncShortcutName = "Journal Sync — Create Entry"

    var appleShortcut: String?
    var dayOneJournal: String?
    var dayOneAccountCLI: String?
    var dayOneAccountProfile: String?
    var dayOneAccountJournal: String?

    private static func file(in root: URL) -> URL { root.appendingPathComponent("settings.json") }

    static func load(from root: URL) throws -> Preferences {
        do {
            return try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file(in: root)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Preferences()
        }
    }

    func save(to root: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.file(in: root), options: .atomic)
    }
}

struct ReviewState: Codable {
    static let currentPreviewVersion = 3

    struct Item: Codable, Hashable {
        let id: String
        let title: String
        let kind: Kind
        var creationRevision: String? = nil
    }

    enum Kind: String, Codable, CaseIterable {
        case create, edit, review, checkApple
        case dayOneCreate, dayOneEdit, dayOneReview, awaitingExport
        case conflict
    }

    struct PreviewEntry: Codable {
        struct Observation: Codable {
            let modified: String?
            var entryDate: String? = nil
            var nativeID: String? = nil
            var seenInRun: Bool? = nil
        }

        let id: String
        let title: String
        let dayOne: Observation?
        let apple: Observation?
        let unavailableDestinations: [Platform]
        let possibleExistingCopy: Bool

        func observation(in platform: Platform) -> Observation? { platform == .dayOne ? dayOne : apple }
    }

    let items: [Item]
    let compatibility: [String]
    let preview: [PreviewEntry]?
    var previewVersion: Int? = nil
    var batchEligibleIDs: Set<String>? = nil

    var batchCreations: [Item] {
        guard let batchEligibleIDs else { return [] }
        return availableCreations.filter { batchEligibleIDs.contains($0.id) }
    }

    var availableCreations: [Item] {
        let eligible = Set((preview ?? []).filter { !$0.possibleExistingCopy }.map(\.id))
        return items.filter { eligible.contains($0.id) && ($0.kind == .create || $0.kind == .dayOneCreate) }
    }
    static func load(from root: URL) -> ReviewState? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("review.json")) else { return nil }
        return try? JSONDecoder().decode(ReviewState.self, from: data)
    }

    func save(to root: URL) throws {
        try JSONEncoder().encode(self).write(to: root.appendingPathComponent("review.json"), options: .atomic)
    }
}
