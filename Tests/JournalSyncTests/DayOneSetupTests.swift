import Foundation
import XCTest
@testable import JournalSync

final class DayOneSetupTests: XCTestCase {
    func testCredentialsUseStdinAndKeychainSession() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(root: root)
        let helper = root.appendingPathComponent("mock-dayone")
        let script = """
        #!/bin/sh
        set -eu
        if [ "$1" = "--api-host" ]; then
            [ "$#" = 6 ] && [ "$2" = "https://dayone.me" ] && [ "$3" = auth ] && [ "$4" = login ]
            [ "$5" = "--email=fixture@example.invalid" ] && [ "$6" = --password-stdin ]
            IFS= read -r value
            [ "$value" = fixture-password ]
            exit 0
        fi
        if [ "$1" = auth ]; then
            [ "$#" = 3 ] && [ "$2" = key-set ] && [ "$3" = --key-stdin ]
            [ -t 2 ] && [ ! -t 0 ]
            IFS= read -r value
            [ "$value" = fixture-key ]
            printf '{"ok":true,"storage":"keychain"}'
            exit 0
        fi
        if [ "$1" = sync ]; then
            [ -t 2 ]
            printf '{"ok":true}'
            exit 0
        fi
        if [ "$1" = list ]; then
            [ "$2" = journals ]
            printf '{"ok":true,"items":[{"id":"fixture-journal","name":"Fixture"}],"has_more":false}'
            exit 0
        fi
        exit 1
        """
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let account = DayOneAccount(executable: helper.path, journal: "", profile: nil)
        try account.signIn(email: "fixture@example.invalid", password: "fixture-password")
        try account.saveEncryptionKey("fixture-key", store: store)
        let journals = try account.journals(store: store)
        XCTAssertEqual(journals.map(\.id), ["fixture-journal"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["blobs", "mock-dayone"])
    }
}
