import Foundation

struct AppleJournalText {
    let title: String
    let markdown: String
    let plain: String

    init(title explicitTitle: String?, body: String, native: XMLElement?) {
        let body = body.replacingOccurrences(of: "\r\n", with: "\n")
        let explicit = explicitTitle ?? ""
        var lines = body.components(separatedBy: "\n")
        var heading: String?
        var firstLine: Int?
        if let index = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let line = lines[index]
            if let prefix = line.range(of: #"^ {0,3}#[ \t]+"#, options: .regularExpression) {
                let content = String(line[prefix.upperBound...])
                    .replacingOccurrences(of: #"[ \t]+#+[ \t]*$"#, with: "", options: .regularExpression)
                heading = Self.render(content).trimmingCharacters(in: .whitespaces)
            } else if let nativeTitle = Self.richTextTitle(native),
                      Self.render(line) == nativeTitle {
                heading = nativeTitle
            }
            firstLine = index
        }
        if let heading, !heading.isEmpty, let firstLine, explicit.isEmpty || explicit == heading {
            title = explicit.isEmpty ? heading : explicit
            lines.removeFirst(firstLine + 1)
            while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
            markdown = lines.joined(separator: "\n")
        } else {
            title = explicit
            markdown = body
        }
        plain = Self.render(markdown)
    }

    private static func richTextTitle(_ native: XMLElement?) -> String? {
        guard let native, let json = native.stringValue,
              let entry = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let richText = entry["richText"] ?? entry["rich_text"] else { return nil }
        let rich: [String: Any]?
        if let text = richText as? String {
            rich = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        } else {
            rich = richText as? [String: Any]
        }
        guard let contents = rich?["contents"] as? [[String: Any]],
              let attributes = contents.first?["attributes"] as? [String: Any],
              let line = attributes["line"] as? [String: Any],
              line["header"] as? Int == 1 else { return nil }
        var heading = ""
        for segment in contents {
            guard let text = segment["text"] as? String else { return nil }
            if let end = text.firstIndex(where: \.isNewline) {
                return heading + text[..<end]
            }
            heading += text
        }
        return heading
    }

    private static func render(_ markdown: String) -> String {
        guard let text = try? AttributedString(markdown: markdown) else { return markdown }
        var body = ""
        var block: Int?
        for run in text.runs {
            let next = run.presentationIntent?.components.first?.identity
            if !body.isEmpty, next != block { body += "\n" }
            body += String(text[run.range].characters)
            block = next
        }
        return body
    }
}
