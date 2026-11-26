// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DayOneJournalSync",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "journal-sync", targets: ["JournalSync"])],
    targets: [
        .executableTarget(name: "JournalSync", resources: [.copy("Formats"), .copy("open-apple-export.applescript")]),
        .testTarget(name: "JournalSyncTests", dependencies: ["JournalSync"]),
    ]
)
