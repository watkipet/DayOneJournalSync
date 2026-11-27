import Foundation

struct AppleJournalText {
    let title: String
    private let lines: [Line]
    let plain: String
    let requiresFormatting: Bool

    private struct Run {
        let text: String
        let styles: [String]
        let link: String?
    }

    private struct Line {
        var text = ""
        var runs: [Run] = []
        var heading: Int?
        var list: String?
        var styled: Bool { runs.contains { !$0.styles.isEmpty || $0.link != nil } }

        mutating func append(_ text: String, tags: [String], link: String?) {
            self.text += text
            let url = link.flatMap { URL(string: $0) }.flatMap { url -> URL? in
                guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "dayone"].contains(scheme) else { return nil }
                return url
            }
            runs.append(Run(text: text, styles: tags, link: url?.absoluteString))
        }
    }

    init(title explicitTitle: String?, body: String, native: XMLElement?) {
        let body = body.replacingOccurrences(of: "\r\n", with: "\n")
        let explicit = explicitTitle ?? ""
        var lines = Self.nativeLines(native) ?? Self.markdownLines(body)
        if let index = lines.firstIndex(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[index].heading == 1,
           explicit.isEmpty || explicit == lines[index].text {
            title = explicit.isEmpty ? lines[index].text : explicit
            lines.removeSubrange(...index)
            while lines.first?.text.isEmpty == true { lines.removeFirst() }
        } else {
            title = explicit
        }
        plain = lines.map(\.text).joined(separator: "\n").trimmingCharacters(in: .newlines)
        self.lines = lines
        requiresFormatting = lines.contains { $0.heading != nil || $0.list != nil || $0.styled }
    }

    private static func nativeLines(_ native: XMLElement?) -> [Line]? {
        guard let json = native?.stringValue,
              let entry = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let value = entry["richText"] ?? entry["rich_text"] else { return nil }
        let rich: [String: Any]?
        if let text = value as? String {
            rich = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        } else {
            rich = value as? [String: Any]
        }
        guard let contents = rich?["contents"] as? [[String: Any]], !contents.isEmpty else { return nil }
        var lines: [Line] = []
        var line = Line()
        for segment in contents {
            // An unknown non-text run may represent a Day One attachment. Use the
            // export's textual fallback rather than silently dropping the run.
            guard let raw = segment["text"] as? String else { return nil }
            let attributes = segment["attributes"] as? [String: Any] ?? [:]
            let block = attributes["line"] as? [String: Any] ?? [:]
            let parts = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            for (index, part) in parts.enumerated() {
                let endsLine = index < parts.count - 1
                guard !part.isEmpty || endsLine else { continue }
                if let level = block["header"] as? Int, (1...6).contains(level) { line.heading = level }
                if let style = block["listStyle"] as? String {
                    switch style {
                    case "bulleted": line.list = "ul"
                    case "numbered", "ordered": line.list = "ol"
                    default: break
                    }
                }
                var tags: [String] = []
                if attributes["bold"] as? Bool == true { tags.append("strong") }
                if attributes["italic"] as? Bool == true { tags.append("em") }
                if attributes["underline"] as? Bool == true { tags.append("u") }
                if attributes["strikethrough"] as? Bool == true { tags.append("s") }
                if attributes["code"] as? Bool == true { tags.append("code") }
                line.append(part, tags: tags, link: attributes["linkURL"] as? String)
                if endsLine {
                    lines.append(line)
                    line = Line()
                }
            }
        }
        if !line.text.isEmpty { lines.append(line) }
        return lines
    }

    private static func markdownLines(_ markdown: String) -> [Line] {
        guard let text = try? AttributedString(markdown: markdown) else {
            return markdown.components(separatedBy: "\n").map {
                var line = Line()
                line.append($0, tags: [], link: nil)
                return line
            }
        }
        var lines: [Line] = []
        var block: Int?
        for run in text.runs {
            let components = run.presentationIntent?.components ?? []
            let identity = components.first?.identity
            if lines.isEmpty || block != identity {
                var line = Line()
                for component in components {
                    switch component.kind {
                    case .header(let level): line.heading = level
                    case .unorderedList: line.list = "ul"
                    case .orderedList: line.list = "ol"
                    default: break
                    }
                }
                lines.append(line)
                block = identity
            }
            var tags: [String] = []
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.stronglyEmphasized) { tags.append("strong") }
            if intent.contains(.emphasized) { tags.append("em") }
            if intent.contains(.strikethrough) { tags.append("s") }
            if intent.contains(.code) { tags.append("code") }
            lines[lines.count - 1].append(String(text[run.range].characters), tags: tags, link: run.link?.absoluteString)
        }
        return lines
    }

    func html(using xml: XML) throws -> String {
        let body = XMLElement(name: "richBody")
        var list: XMLElement?
        for line in lines {
            if list?.attribute("kind") != line.list {
                list = line.list.map { kind in
                    let group = body.append("list")
                    group.set("kind", kind)
                    return group
                }
            }
            let element = (list ?? body).append("line")
            if let level = line.heading { element.set("heading", String(level)) }
            for run in line.runs {
                let node = element.append("run", run.text)
                if !run.styles.isEmpty { node.set("styles", run.styles.joined(separator: " ")) }
                node.set("href", run.link)
            }
        }

        let name = "apple-journal-rich-body"
        let installed = xml.formats.appendingPathComponent(name + ".xsl")
        let renderer = FileManager.default.fileExists(atPath: installed.path)
            ? xml : XML(work: xml.work, formats: ConverterPack.bundled)
        guard let html = try renderer.transform(body, using: name).rootElement(), html.name == "html" else {
            throw SyncError("The Apple Journal rich-text stylesheet did not produce HTML.")
        }
        return html.xmlString(options: [.nodeCompactEmptyElement])
    }
}
