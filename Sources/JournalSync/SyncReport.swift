import Foundation

struct SyncReport: Codable {
    enum Readback: Codable {
        case account(entries: Int)
        case deferred
        case importedExport
        case unchangedExport
        case missingExport
        case unsupported
        case failed

        var detail: String {
            switch self {
            case .account(let entries):
                entries == 1 ? "The connected account journal returned 1 entry." :
                    "The connected account journal returned \(entries) entries."
            case .deferred: "The account was checked recently."
            case .importedExport: "Imported a new export."
            case .unchangedExport: "The inbox export is unchanged."
            case .missingExport: "No export is waiting in the inbox."
            case .unsupported: "This app version needs a compatible converter."
            case .failed: "The check failed. See the Journal Sync menu for details."
            }
        }
    }

    let startedAt: Date
    let finishedAt: Date
    let automatic: Bool
    let dayOne: Readback
    let apple: Readback
    let appleCreations: Int
    let reviewItems: Int
    let issues: Int

    var summary: String {
        var lines = [
            "Day One — \(dayOne.detail)",
            "Apple Journal — \(apple.detail)"
        ]
        if appleCreations > 0 {
            lines.append("Open the menu and choose Add to approve a new Apple Journal entry.")
        } else if reviewItems > 0 || issues > 0 {
            lines.append("Open the menu to review the pending items.")
        } else if case .account(entries: 0) = dayOne {
            lines.append("There is nothing queued. If Day One shows entries on this Mac, use Import Day One Export to read a JSON export from the app. Use Connect Day One to check the selected account journal.")
        } else {
            lines.append("There is nothing queued for review.")
        }
        return lines.joined(separator: "\n\n")
    }

    private static func file(in root: URL) -> URL {
        root.appendingPathComponent("sync-history.json")
    }

    static func history(in root: URL) -> [SyncReport] {
        guard let data = try? Data(contentsOf: file(in: root)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return (try? decoder.decode([SyncReport].self, from: data)) ?? []
    }

    func record(in root: URL) throws {
        let history = Array((Self.history(in: root) + [self]).suffix(100))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(history).write(to: Self.file(in: root), options: .atomic)
    }
}
