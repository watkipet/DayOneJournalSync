import Foundation

struct Preferences: Codable {
    static let journalSyncShortcutName = "Journal Sync — Create Entry"

    var notifications = true
    var menuBar = false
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
    struct Item: Codable {
        let id: String
        let title: String
        let kind: Kind
    }

    enum Kind: String, Codable {
        case create, edit, review, dayOneCreate, dayOneEdit, dayOneReview, conflict, awaitingExport, checkApple
    }

    let items: [Item]
    let compatibility: [String]
    let notificationRevision: String?

    static func load(from root: URL) -> ReviewState? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("review.json")) else { return nil }
        return try? JSONDecoder().decode(ReviewState.self, from: data)
    }

    func save(to root: URL) throws {
        try JSONEncoder().encode(self).write(to: root.appendingPathComponent("review.json"), options: .atomic)
    }
}
