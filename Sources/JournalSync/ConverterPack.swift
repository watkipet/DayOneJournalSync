import Foundation

struct ConverterPack {
    struct Mapping: Decodable {
        let platform: Platform
        let version: String
        let build: String
        let decoder: Converter
        let exportStylesheet: String
    }

    private struct Manifest: Decodable {
        let formatVersion: Int
        let converters: [Mapping]
    }

    static var bundled: URL { Bundle.module.resourceURL!.appendingPathComponent("Formats", isDirectory: true) }
    let directory: URL
    let mappings: [Mapping]

    init(_ directory: URL) throws {
        self.directory = directory
        let data = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.formatVersion == 1, !manifest.converters.isEmpty,
              manifest.converters.allSatisfy({
                  $0.decoder.platform == $0.platform &&
                  $0.exportStylesheet.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil &&
                  FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0.exportStylesheet + ".xsl").path)
              }),
              Set(manifest.converters.map({ "\($0.platform.rawValue)/\($0.version)/\($0.build)" })).count == manifest.converters.count else {
            throw SyncError("The converter manifest is invalid.")
        }
        mappings = manifest.converters
    }

    static func active(in root: URL) throws -> ConverterPack {
        let path = root.appendingPathComponent("converters")
        let pointer = path.appendingPathComponent("active")
        let manager = FileManager.default
        if !manager.fileExists(atPath: pointer.path) {
            try manager.createDirectory(at: path, withIntermediateDirectories: true)
            let initial = path.appendingPathComponent("bundled-v1")
            if !manager.fileExists(atPath: initial.path) {
                let staging = path.appendingPathComponent(".bundled-\(UUID().uuidString)")
                defer { try? manager.removeItem(at: staging) }
                try manager.copyItem(at: bundled, to: staging)
                try manager.moveItem(at: staging, to: initial)
            }
            try Data("bundled-v1".utf8).write(to: pointer, options: .atomic)
        }
        let name = try String(contentsOf: pointer, encoding: .utf8)
        guard name == "bundled-v1" || validDigest(name) else { throw SyncError("Invalid active converter version.") }
        return try ConverterPack(path.appendingPathComponent(name))
    }

    static func validDigest(_ hex: String) -> Bool {
        hex.utf8.count == 64 && hex.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func download(from url: URL, to store: Store) throws -> Data {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
            throw SyncError("Provide an HTTPS URL without embedded credentials.")
        }
        let download = store.root.appendingPathComponent(".download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: download) }
        let code = try run("/usr/bin/curl", [
            "-q", "--fail", "--silent", "--show-error", "--proto", "=https",
            "--max-time", "30", "--max-filesize", "1048576", "--output", download.path, "--", url.absoluteString,
        ], quiet: true)
        guard code == 0 else { throw SyncError("The converter download failed.") }
        return try Data(contentsOf: download)
    }

    static func install(_ data: Data, sha256: String, to store: Store) throws {
        guard data.count <= 1_048_576, validDigest(sha256), digest(data) == sha256 else {
            throw SyncError("The converter pack failed SHA-256 verification.")
        }
        let manager = FileManager.default
        let path = store.root.appendingPathComponent("converters")
        let target = path.appendingPathComponent(sha256)
        let staging = path.appendingPathComponent(".update-\(UUID().uuidString)")
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }

        let files = try JSONDecoder().decode([String: String].self, from: data)
        let required: Set<String> = ["manifest.json", "common.xsd", "master.xsd",
            "day-one.xsd", "apple-journal.xsd", "day-one-to-master.xsl", "apple-journal-to-master.xsl",
            "master-to-day-one.xsl", "master-to-apple-journal.xsl", "day-one-json-v1.xsl", "apple-journal-html-v1.xsl", "day-one-account-v1.xsl"]
        guard required.isSubset(of: files.keys), files.keys.allSatisfy({
            $0.range(of: "^[a-zA-Z0-9_-]+\\.(xsd|xsl|json)$", options: .regularExpression) != nil
        }) else {
            throw SyncError("The converter pack is incomplete or contains an unsupported filename.")
        }
        for (filename, content) in files {
            try Data(content.utf8).write(to: staging.appendingPathComponent(filename))
        }
        let candidate = try ConverterPack(staging)
        let verifier = XML(work: store.root, formats: staging)
        try verifier.validate(try store.load(), as: "master")
        for mapping in candidate.mappings {
            switch mapping.decoder {
            case .dayOneJSON2026_24:
                let fixture = XMLElement(name: "jsonEntries")
                let object = fixture.append("object")
                object.append("field", "test-id").set("name", "uuid")
                object.append("field", "test body").set("name", "text")
                let result = try verifier.transform(fixture, using: mapping.exportStylesheet)
                try verifier.validate(result, as: mapping.platform.rawValue)
                guard result.rootElement()?.first("entry")?.attribute("id") == "test-id" else {
                    throw SyncError("Day One converter failed its smoke test.")
                }
            case .appleHTML2_0:
                // Apple export selectors can change between app builds, so only check that this layer loads.
                _ = try verifier.transform(XMLElement(name: "htmlEntries"), using: mapping.exportStylesheet)
            }
        }
        let accountFixture = XMLElement(name: "jsonEntries")
        let accountEntry = accountFixture.append("object")
        accountEntry.append("field", "test-id").set("name", "id")
        accountEntry.append("field", "test body").set("name", "body")
        let accountResult = try verifier.transform(accountFixture, using: "day-one-account-v1")
        try verifier.validate(accountResult, as: Platform.dayOne.rawValue)
        guard accountResult.rootElement()?.first("entry")?.first("text")?.stringValue == "test body" else {
            throw SyncError("Day One account converter failed its smoke test.")
        }
        for platform in Platform.allCases {
            let input = XMLElement(name: platform.root)
            let entry = input.append("entry")
            entry.set("id", "test-id")
            entry.append(platform == .apple ? "message" : "text", "test body")
            try verifier.validate(XMLDocument(rootElement: input.duplicate()), as: platform.rawValue)
            let records = try verifier.transform(input, using: platform.rawValue + "-to-master")
            guard records.rootElement()?.name == "records",
                  records.rootElement()?.first("record")?.first("body")?.stringValue == "test body" else {
                throw SyncError("Invalid master transform output.")
            }
            let output = try verifier.transform(records.rootElement()!, using: "master-to-" + platform.rawValue)
            try verifier.validate(output, as: platform.rawValue)
            guard output.rootElement()?.first("entry")?.first(platform == .apple ? "message" : "text")?.stringValue == "test body" else {
                throw SyncError("Invalid platform transform output.")
            }
        }
        if manager.fileExists(atPath: target.path) {
            for (filename, content) in files {
                guard try Data(contentsOf: target.appendingPathComponent(filename)) == Data(content.utf8) else {
                    throw SyncError("An existing converter pack differs from the verified download.")
                }
            }
        } else {
            try manager.moveItem(at: staging, to: target)
        }
        try Data(sha256.utf8).write(to: path.appendingPathComponent("active"), options: .atomic)
    }
}
