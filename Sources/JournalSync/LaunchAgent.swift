import Darwin
import Foundation

struct LaunchAgent {
    let home: URL
    private let label = "com.dayonejournalsync.agent"
    private let legacyMenuLabel = "com.dayonejournalsync.menu"
    private var domain: String { "gui/\(getuid())" }

    private func plist(_ name: String) -> URL {
        home.appendingPathComponent("Library/LaunchAgents").appendingPathComponent(name + ".plist")
    }

    func enable(store: Store) throws {
        guard getuid() != 0 else { throw SyncError("Enable the agent from the intended user's macOS login session without sudo.") }
        try FileManager.default.createDirectory(at: plist(label).deletingLastPathComponent(), withIntermediateDirectories: true)
        try store.locked {
            _ = try store.pack
            try FileManager.default.createDirectory(at: store.root.appendingPathComponent("inbox"), withIntermediateDirectories: true)
        }
        try register(store: store)
    }

    func migrate() throws {
        for name in [label, legacyMenuLabel] where FileManager.default.fileExists(atPath: plist(name).path) {
            let data = try Data(contentsOf: plist(name))
            let options = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            guard let arguments = options?["ProgramArguments"] as? [String],
                  arguments.count == 4, arguments[1] == "--root", arguments[2].hasPrefix("/") else {
                throw SyncError("Could not read the existing Journal Sync login job.")
            }
            try enable(store: Store(root: URL(fileURLWithPath: arguments[2])))
            return
        }
    }

    private func register(store: Store) throws {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let options: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable.path, "--root", store.root.path, "service"],
            "RunAtLoad": true,
            "Umask": 63,
            "StandardErrorPath": store.root.appendingPathComponent("agent.log").path,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: options, format: .xml, options: 0)
        let previous = try? Data(contentsOf: plist(label))
        let legacyFile = plist(legacyMenuLabel)
        let legacy = FileManager.default.fileExists(atPath: legacyFile.path) ? try Data(contentsOf: legacyFile) : nil
        let loaded = try [legacyMenuLabel, label].filter {
            try run("/bin/launchctl", ["print", domain + "/" + $0], quiet: true) == 0
        }
        do {
            for name in loaded { try unload(name) }
            try data.write(to: plist(label), options: .atomic)
            if legacy != nil { try FileManager.default.removeItem(at: legacyFile) }
            guard try run("/bin/launchctl", ["bootstrap", domain, plist(label).path]) == 0 else {
                throw SyncError("Could not register \(label). Run enable from the intended user's macOS login session.")
            }
        } catch {
            if let previous { try? previous.write(to: plist(label), options: .atomic) }
            else { try? FileManager.default.removeItem(at: plist(label)) }
            if let legacy { try? legacy.write(to: legacyFile, options: .atomic) }
            for name in loaded {
                _ = try? run("/bin/launchctl", ["bootstrap", domain, plist(name).path], quiet: true)
            }
            throw error
        }
    }

    func disable() throws {
        for name in [legacyMenuLabel, label] {
            try unload(name)
            if FileManager.default.fileExists(atPath: plist(name).path) {
                try FileManager.default.removeItem(at: plist(name))
            }
        }
    }

    private func unload(_ name: String) throws {
        if try run("/bin/launchctl", ["print", domain + "/" + name], quiet: true) == 0 {
            guard try run("/bin/launchctl", ["bootout", domain + "/" + name]) == 0 else {
                throw SyncError("Could not stop \(name).")
            }
        }
    }
}
