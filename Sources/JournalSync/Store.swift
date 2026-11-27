import CryptoKit
import Darwin
import Foundation

struct Store {
    let root: URL
    var pack: ConverterPack { get throws { try ConverterPack.active(in: root) } }
    var xml: XML { get throws { XML(work: root, formats: try pack.directory) } }
    private var master: URL { root.appendingPathComponent("master.xml") }

    init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        guard values.isDirectory == true, values.isSymbolicLink != true,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let mode = attributes[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0 else {
            throw SyncError("Use a private app data directory owned by the current user with permissions 0700.")
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("blobs"), withIntermediateDirectories: true)
    }

    func creationMarker(_ id: String, platform: Platform) -> URL {
        root.appendingPathComponent(".create-" + platform.rawValue + "-" + digest(Data(id.utf8)))
    }

    func locked<T>(_ work: () throws -> T) throws -> T {
        let descriptor = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw SyncError("Could not open the app data lock.") }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw SyncError("Could not acquire the app data lock.") }
        }
        return try work()
    }

    func load() throws -> XMLDocument {
        do {
            let document = try xml.parse(Data(contentsOf: master))
            let obsoleteWatches = document.rootElement()?.elements(forName: "watch") ?? []
            obsoleteWatches.forEach { $0.detach() }
            try xml.validate(document, as: "master")
            if !obsoleteWatches.isEmpty { try save(document) }
            return document
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let database = XMLElement(name: "database")
            database.set("version", "1")
            database.append("archives")
            database.append("entries")
            let document = XMLDocument(rootElement: database)
            document.version = "1.0"
            document.characterEncoding = "UTF-8"
            document.isStandalone = true
            return document
        }
    }

    func save(_ document: XMLDocument) throws {
        try xml.validate(document, as: "master")
        let data = document.xmlData
        if (try? Data(contentsOf: master)) != data {
            try data.write(to: master, options: .atomic)
        }
    }

    func archive(_ files: [URL], from base: URL, platform: Platform, into database: XMLElement) throws {
        let archive = XMLElement(name: "archive")
        archive.set("platform", platform.rawValue)
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        for url in files.sorted(by: { $0.path < $1.path }) {
            guard url.path.hasPrefix(prefix) else { throw SyncError("Invalid export path.") }
            let file = archive.append("file")
            file.set("path", String(url.path.dropFirst(prefix.count)))
            file.set("sha256", try storeBlob(url))
        }

        let archives = database.first("archives")!
        if !archives.elements(forName: "archive").contains(where: { $0.xmlString == archive.xmlString }) {
            archives.addChild(archive)
        }
    }

    private func storeBlob(_ source: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        let temporary = root.appendingPathComponent(".blob-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw SyncError("Could not stage an export file.")
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }

        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hash.update(data: chunk)
            try output.write(contentsOf: chunk)
        }
        try output.close()
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let target = root.appendingPathComponent("blobs").appendingPathComponent(digest)
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.moveItem(at: temporary, to: target)
        }
        return digest
    }
}
