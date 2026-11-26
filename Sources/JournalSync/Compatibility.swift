import Foundation

enum Converter: String, Decodable {
    case dayOneJSON2026_24 = "day-one-json-v1"
    case appleHTML2_0 = "apple-journal-html-v1"

    var platform: Platform {
        switch self {
        case .dayOneJSON2026_24: .dayOne
        case .appleHTML2_0: .apple
        }
    }
}

struct Compatibility {
    let platform: Platform
    let message: String
    let converter: ConverterPack.Mapping?

    static func check(_ platform: Platform, pack: ConverterPack, app: URL? = nil) -> Compatibility {
        let defaultPath: String
        let expectedIdentifier: String
        switch platform {
        case .dayOne:
            (defaultPath, expectedIdentifier) = ("/Applications/Day One.app", "com.bloombuilt.dayone-mac")
        case .apple:
            (defaultPath, expectedIdentifier) = ("/System/Applications/Journal.app", "com.apple.journal")
        }
        let installedURL = URL(fileURLWithPath: defaultPath)
        let bundleURL: URL
        #if DEBUG
        if app == nil, let fixtures = ProcessInfo.processInfo.environment["JOURNALSYNC_FIXTURE_APPS"] {
            bundleURL = URL(fileURLWithPath: fixtures).appendingPathComponent(installedURL.lastPathComponent)
        } else {
            bundleURL = app ?? installedURL
        }
        #else
        bundleURL = app ?? installedURL
        #endif
        let path = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: path),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == expectedIdentifier,
              let version = plist["CFBundleShortVersionString"] as? String,
              let build = plist["CFBundleVersion"] as? String else {
            return Compatibility(platform: platform, message: "\(platform.rawValue) app or version could not be identified.", converter: nil)
        }

        let installed = "\(platform.rawValue) \(version) (build \(build))"
        let available = pack.mappings.filter { $0.platform == platform }
        guard let match = available.first(where: { $0.version == version && $0.build == build }) else {
            let builds = available.map { "\($0.version) (\($0.build))" }.joined(separator: ", ")
            return Compatibility(
                platform: platform,
                message: "\(installed) is unsupported. Recognized builds: \(builds.isEmpty ? "none" : builds). Export processing is paused.",
                converter: nil
            )
        }
        return Compatibility(platform: platform, message: "\(installed): \(match.exportStylesheet).", converter: match)
    }

    func reportIfNeeded(store: Store, persistent: Bool) throws {
        let marker = store.root.appendingPathComponent(".compatibility-\(platform.rawValue)")
        guard converter == nil else {
            if FileManager.default.fileExists(atPath: marker.path) {
                try FileManager.default.removeItem(at: marker)
            }
            return
        }
        if persistent && (try? String(contentsOf: marker, encoding: .utf8)) == message { return }
        FileHandle.standardError.write(Data((message + "\n").utf8))
        if persistent { try Data(message.utf8).write(to: marker, options: .atomic) }
    }
}
