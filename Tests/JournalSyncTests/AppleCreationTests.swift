import Foundation
import XCTest
@testable import JournalSync

final class AppleCreationTests: XCTestCase {
    func testMarkdownPayloadSeparatesTitleAndBody() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try Store(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try Engine(store)
        let snapshot = #"""
        <dayOne><entry id="markdown"><text># Field **notes**

        A **bold** word and an *italic* word\.

        - First
        - [Second](https://example.com)</text></entry></dayOne>
        """#
        try engine.ingest(store.xml.parse(Data(snapshot.utf8)), platform: .dayOne)
        let proposal = try XCTUnwrap(engine.proposals(for: .apple).rootElement()?.first("entry"))
        let payload = try JSONDecoder().decode(Engine.AppleShortcutInput.self,
                                              from: engine.appleCreateInput(for: XCTUnwrap(proposal.attribute("syncID"))))
        XCTAssertEqual(payload.title, "Field notes")
        XCTAssertEqual(payload.message, "A bold word and an italic word.\nFirst\nSecond")
        XCTAssertTrue(payload.html.contains("<strong>bold</strong>"))
        XCTAssertTrue(payload.html.contains("<em>italic</em> word."))
        XCTAssertTrue(payload.html.contains("<ul><li>First</li><li><a href=\"https://example.com\">Second</a></li></ul>"))
        XCTAssertFalse(payload.html.contains("Field notes"))
        XCTAssertTrue(proposal.first("message")?.stringValue?.hasPrefix("# Field **notes**") == true)
        let id = try XCTUnwrap(proposal.attribute("syncID"))
        try engine.prepareAppleCreation(for: id, payload: root.appendingPathComponent("fixture.json"))
        try engine.publishReview(issues: [], supported: [.apple])
        let review = try XCTUnwrap(ReviewState.load(from: root))
        XCTAssertEqual(review.items.first?.kind, .checkApple)
        XCTAssertEqual(review.items.first?.title, "Field notes")
    }

    func testNativeHeadingAndExplicitTitlePrecedence() throws {
        let native = XMLElement(name: "native", stringValue: #"""
        {"richText":{"contents":[{"attributes":{"line":{"header":1}},"text":"Another Entry\n"},{"text":"Section\n","attributes":{"line":{"header":5}}},{"text":"Bold","attributes":{"bold":true,"line":{"listStyle":"bulleted"}}},{"text":" details.\n"},{"text":"Link","attributes":{"linkURL":"https://example.com/?a=1&b=2"}}]}}
        """#)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try Store(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let xml = try store.xml
        // Stores seeded by an earlier release can still use the bundled renderer.
        try FileManager.default.removeItem(at: xml.formats.appendingPathComponent("apple-journal-rich-body.xsl"))
        let inferred = AppleJournalText(title: nil, body: #"Another Entry"# + "\n" + #"Details\."#, native: native)
        XCTAssertEqual(inferred.title, "Another Entry")
        XCTAssertEqual(inferred.plain, "Section\nBold details.\nLink")
        let html = try inferred.html(using: xml)
        XCTAssertTrue(html.contains("<h5>Section</h5><ul><li><strong>Bold</strong> details.</li></ul>"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/?a=1&amp;b=2\">Link</a>"))
        XCTAssertFalse(html.contains("Another Entry"))
        let explicit = AppleJournalText(title: "My title", body: "# Different heading\n\nDetails", native: nil)
        XCTAssertEqual(explicit.title, "My title")
        XCTAssertTrue(try explicit.html(using: xml).contains("<h1>Different heading</h1>"))
        let untitled = AppleJournalText(title: nil, body: "Opening line\nMore text", native: nil)
        XCTAssertEqual(untitled.title, "")
        XCTAssertTrue(untitled.plain.hasPrefix("Opening line"))
    }

    func testReadbackLinksOnlyAnUnambiguousNewEntry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try Store(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try Engine(store)

        func ingest(_ snapshot: String, as platform: Platform, into engine: Engine) throws {
            try engine.ingest(store.xml.parse(Data(snapshot.utf8)), platform: platform)
        }
        func apple(_ id: String, title: String, body: String) -> String {
            "<entry id=\"\(id)\" date=\"2025-11-03\"><title>\(title)</title><message>\(body)</message></entry>"
        }
        try ingest("""
        <dayOne>
          <entry id="unique" date="2025-11-03"><title>Trail</title><text>Exact body</text></entry>
          <entry id="ambiguous" date="2025-11-03"><title>Garden</title><text>Same body</text></entry>
          <entry id="existing" date="2025-11-03"><title>Lake</title><text>Already there</text></entry>
        </dayOne>
        """, as: .dayOne, into: engine)
        let known = apple("known", title: "Lake", body: "Already there")
        try ingest("<appleJournal>\(known)</appleJournal>", as: .apple, into: engine)
        let proposals = try XCTUnwrap(engine.proposals(for: .apple).rootElement()).elements(forName: "entry")
        for proposal in proposals {
            let id = try XCTUnwrap(proposal.attribute("syncID"))
            try engine.prepareAppleCreation(for: id, payload: root.appendingPathComponent("fixture.json"))
        }
        try engine.publishReview(issues: [], supported: [.apple])
        let pending = try XCTUnwrap(ReviewState.load(from: root))
        XCTAssertEqual(pending.items.map(\.kind), [.checkApple, .checkApple, .checkApple])
        try store.save(engine.document)

        let readback = try Engine(store)
        let new = apple("new", title: "Trail", body: "Exact body")
        let first = apple("first", title: "Garden", body: "Same body")
        let second = apple("second", title: "Garden", body: "Same body")
        try ingest("<appleJournal>\(known)\(new)\(first)\(second)</appleJournal>", as: .apple, into: readback)
        XCTAssertEqual(readback.unlinkedEntries(for: .dayOne).map(\.id).sorted(), ["ambiguous", "existing"])
        XCTAssertEqual(readback.unlinkedEntries(for: .apple).map(\.id).sorted(), ["first", "known", "second"])
        try readback.publishReview(issues: [], supported: [.apple])
        let remaining = try XCTUnwrap(ReviewState.load(from: root))
        XCTAssertEqual(remaining.items.filter { $0.kind == .checkApple }.map(\.title).sorted(), ["Garden", "Lake"])
    }
}
