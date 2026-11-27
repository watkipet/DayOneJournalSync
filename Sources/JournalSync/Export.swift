import CoreFoundation
import CryptoKit
import Darwin
import Foundation

func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

struct Export {
    let source: URL
    let base: URL
    let files: [URL]
    let fingerprint: String

    static func withSnapshot<T>(_ source: URL, in root: URL, _ consume: (Export) throws -> T) throws -> T {
        guard source.pathExtension.lowercased() == "zip" else { return try consume(Export(source)) }
        let zipped = try Export(source)
        guard zipped.files == [zipped.source] else { throw SyncError("Choose a ZIP export file.") }
        let stage = root.appendingPathComponent(".export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: stage) }
        let directory = stage.appendingPathComponent("contents")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let metadata = stage.appendingPathComponent("members.txt")
        func list(_ flag: String) throws -> [Substring] {
            try Data().write(to: metadata)
            let output = try FileHandle(forWritingTo: metadata)
            defer { try? output.close() }
            guard try run("/usr/bin/unzip", ["-Z", flag, zipped.source.path], quiet: true, output: output) == 0 else {
                throw SyncError("Could not read the journal export ZIP.")
            }
            return try String(contentsOf: metadata, encoding: .utf8).split(whereSeparator: \.isNewline)
        }
        let names = try list("-1")
        let modes = try list("-l").filter { row in
            let first = row.split(whereSeparator: \.isWhitespace).first ?? ""
            return first.count == 10 && first.dropFirst().allSatisfy { "rwxstST-".contains($0) }
        }
        guard !names.isEmpty, modes.count == names.count,
              modes.allSatisfy({ $0.first == "-" || $0.first == "d" }),
              names.allSatisfy({ name in
                  !name.hasPrefix("/") && !name.contains("\\") && !name.split(separator: "/").contains("..")
              }) else { throw SyncError("The export ZIP contains an unsupported path or file type.") }
        guard try run("/usr/bin/unzip", ["-n", "-q", zipped.source.path, "-d", directory.path], quiet: true) == 0,
              try Export(source).fingerprint == zipped.fingerprint else {
            throw SyncError("Could not extract a complete journal export.")
        }
        let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                                   options: [.skipsHiddenFiles])
            .filter { $0.lastPathComponent != "__MACOSX" }
        let snapshot = try Export(directory)
        if children.count == 1, let child = children.first, child.lastPathComponent != "Entries",
           try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            return try consume(Export(child))
        }
        return try consume(snapshot)
    }

    init(_ input: URL) throws {
        let values = try input.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw SyncError("Export must be a file or folder.") }
        guard let canonical = realpath(input.path, nil) else { throw SyncError("Could not resolve the export path.") }
        defer { free(canonical) }
        let source = URL(fileURLWithPath: String(cString: canonical), isDirectory: values.isDirectory == true)
        self.source = source
        if values.isDirectory == true {
            base = source
            let manager = FileManager.default
            var enumerationError: (any Error)?
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
            guard let enumerator = manager.enumerator(at: source, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles],
                                                      errorHandler: { _, error in enumerationError = error; return false }) else {
                throw SyncError("Could not enumerate the export folder.")
            }
            var found: [URL] = []
            for case let file as URL in enumerator {
                let properties = try file.resourceValues(forKeys: keys)
                guard properties.isSymbolicLink != true else { throw SyncError("Export folders cannot contain symbolic links.") }
                if properties.isRegularFile == true { found.append(file) }
            }
            if let enumerationError { throw enumerationError }
            files = found.sorted { $0.path < $1.path }
        } else if values.isRegularFile == true {
            base = source.deletingLastPathComponent()
            files = [source]
        } else {
            throw SyncError("Export must be a file or folder.")
        }
        guard !files.isEmpty else { throw SyncError("The export folder is empty.") }
        let metadata = try files.map { file -> [String] in
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            return [file.path, String(describing: attrs[.systemFileNumber] ?? ""),
                    String(describing: attrs[.size] ?? ""),
                    String(describing: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)]
        }
        fingerprint = digest(try JSONEncoder().encode(metadata))
    }

    func convert(using converter: ConverterPack.Mapping, xml: XML) throws -> XMLDocument {
        switch converter.decoder {
        case .dayOneJSON2026_24:
            let jsonFiles = files.filter { $0.deletingLastPathComponent().pathComponents == base.pathComponents && $0.pathExtension.lowercased() == "json" }
            guard !jsonFiles.isEmpty else { throw SyncError("Day One export must contain top-level journal JSON.") }
            let raw = XMLElement(name: "jsonEntries")
            for file in jsonFiles { try decodeDayOneJSON(file, into: raw) }
            return try xml.transform(raw, using: converter.exportStylesheet)
        case .appleHTML2_0:
            let entriesPath = source.appendingPathComponent("Entries", isDirectory: true).pathComponents
            let htmlFiles = files.filter {
                $0.deletingLastPathComponent().pathComponents == entriesPath && $0.pathExtension.lowercased() == "html"
            }
            guard !htmlFiles.isEmpty else { throw SyncError("Apple Journal export must contain Entries/*.html.") }
            let raw = XMLElement(name: "htmlEntries")
            for file in htmlFiles {
                let data = try Data(contentsOf: file)
                let element = raw.append("file")
                element.set("filename", file.lastPathComponent)
                element.set("sha256", digest(data))
                element.addChild(try xml.parseHTML(file))
            }
            let parsed = try xml.transform(raw, using: converter.exportStylesheet).rootElement()!.elements(forName: "entry")
            guard parsed.count == htmlFiles.count else { throw SyncError("Unrecognized Apple Journal HTML entry layout.") }
            let output = XMLElement(name: converter.platform.root)
            for entry in parsed {
                guard let filename = entry.attribute("filename") else { throw SyncError("Apple entry is missing its export filename.") }
                let normalized = entry.duplicate()
                normalized.set("id", "export:" + filename)
                normalized.set("date", appleDate(entry.attribute("dateLabel"), filename: filename))
                normalized.set("dateLabel", nil)
                normalized.set("filename", nil)
                if let message = normalized.first("message") {
                    message.stringValue = message.stringValue?.trimmingCharacters(in: .newlines)
                }
                output.addChild(normalized)
            }
            return XMLDocument(rootElement: output)
        }
    }

    private func decodeDayOneJSON(_ file: URL, into raw: XMLElement) throws {
        guard let document = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              let entries = document["entries"] as? [[String: Any]] else {
            throw SyncError("Unsupported Day One JSON layout.")
        }
        for var item in entries {
            if let id = item["uuid"] as? String { item["uuid"] = dayOneID(id) }
            try appendJournalJSON(item, into: raw, nativeFormat: "day-one-json")
        }
    }

    private func appleDate(_ header: String?, filename: String) -> String? {
        if let header = header?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            var dates: [String] = []
            for locale in [Locale.current, Locale(identifier: "en_US"), Locale(identifier: "en_GB")] {
                formatter.locale = locale
                formatter.dateStyle = .full
                formatter.timeStyle = .none
                if let date = formatter.date(from: header) {
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.dateFormat = "yyyy-MM-dd"
                    dates.append(formatter.string(from: date))
                }
            }
            if let date = dates.first { return date }
        }
        return filename.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}", options: .regularExpression).map { String(filename[$0]) }
    }
}


func dayOneID(_ value: String) -> String {
    let compact = value.replacingOccurrences(of: "-", with: "")
    if compact.count == 32, compact.range(of: "^[0-9a-fA-F]{32}$", options: .regularExpression) != nil {
        return compact.uppercased()
    }
    return value
}

func appendJournalJSON(_ item: [String: Any], into raw: XMLElement, nativeFormat: String) throws {
    let object = raw.append("object")
    for (name, value) in item.sorted(by: { $0.key < $1.key }) {
        if let text = value as? String {
            object.append("field", text).set("name", name)
        } else if let number = value as? NSNumber {
            let value = CFGetTypeID(number) == CFBooleanGetTypeID() ? number.boolValue.description : number.stringValue
            object.append("field", value).set("name", name)
        }
    }
    let json = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys])
    object.append("native", String(decoding: json, as: UTF8.self)).set("format", nativeFormat)
}
