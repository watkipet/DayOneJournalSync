import Foundation
import XCTest
@testable import JournalSync

final class ReviewPreviewTests: XCTestCase {
    func testPreviewIncludesLinkedAndUnlinkedEntriesWithSourceModificationTimes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try Store(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try Engine(store)
        let dayOne = """
        <dayOne>
          <entry id="day-shared" modified="2025-11-03T13:00:00Z"><title>Shared</title><text>Same body</text></entry>
          <entry id="day-only" modified="2025-11-04T13:00:00Z"><title>Day One only</title><text>New body</text></entry>
        </dayOne>
        """
        let apple = """
        <appleJournal>
          <entry id="apple-shared" modified="2025-11-06T13:00:00Z"><title>Shared</title><message>Same body</message></entry>
          <entry id="apple-only" date="2025-11-05"><title>Journal only</title><message>Other body</message></entry>
        </appleJournal>
        """
        let dayOneIDs = try engine.ingest(store.xml.parse(Data(dayOne.utf8)), platform: .dayOne)
        let appleIDs = try engine.ingest(store.xml.parse(Data(apple.utf8)), platform: .apple)
        try engine.link(dayOne: "day-shared", apple: "apple-shared")
        try engine.publishReview(issues: [], supported: [.apple], observed: [.dayOne: dayOneIDs, .apple: appleIDs])

        let review = try XCTUnwrap(ReviewState.load(from: root))
        let entries = try XCTUnwrap(review.preview)
        XCTAssertEqual(entries.count, 3)
        let unchanged = try XCTUnwrap(entries.first { $0.title == "Shared" })
        XCTAssertEqual(unchanged.dayOne?.modified, "2025-11-03T13:00:00Z")
        XCTAssertEqual(unchanged.apple?.modified, "2025-11-06T13:00:00Z")
        XCTAssertEqual(unchanged.dayOne?.nativeID, "day-shared")
        XCTAssertEqual(unchanged.apple?.nativeID, "apple-shared")
        XCTAssertEqual(unchanged.dayOne?.seenInRun, true)
        XCTAssertEqual(unchanged.apple?.seenInRun, true)
        XCTAssertFalse(review.items.contains { $0.id == unchanged.id })
        XCTAssertTrue(unchanged.unavailableDestinations.isEmpty)

        let pending = try XCTUnwrap(entries.first { $0.title == "Day One only" })
        XCTAssertNil(pending.apple)
        XCTAssertEqual(review.items.first { $0.id == pending.id }?.kind, .create)
        let staged = try XCTUnwrap(review.batchCreations.first)
        XCTAssertEqual(staged.id, pending.id)
        let revision = try XCTUnwrap(staged.creationRevision)
        XCTAssertNoThrow(try engine.verifyCreationRevision(for: pending.id, expected: revision))

        let blocked = try XCTUnwrap(entries.first { $0.title == "Journal only" })
        XCTAssertNil(blocked.dayOne)
        XCTAssertNil(try XCTUnwrap(blocked.apple).modified)
        XCTAssertEqual(blocked.apple?.entryDate, "2025-11-05")
        XCTAssertEqual(blocked.apple?.seenInRun, true)
        XCTAssertEqual(blocked.unavailableDestinations, [.dayOne])

        let newContent = """
        <dayOne><entry id="day-only" modified="2025-11-07T13:00:00Z"><title>Day One only</title><text>Edited body</text></entry></dayOne>
        """
        try engine.ingest(store.xml.parse(Data(newContent.utf8)), platform: .dayOne)
        XCTAssertThrowsError(try engine.verifyCreationRevision(for: pending.id, expected: revision))
    }

    func testLikelyCopiesShareOneRowAndKeepBothDates() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try Store(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try Engine(store)
        let dayOne = """
        <dayOne>
          <entry id="day" date="2026-11-26T08:00:00Z" modified="2026-11-27T00:35:34Z"><text># First Entry

        A **bold** fixture.</text></entry>
          <entry id="day-ambiguous" date="2026-11-26"><title>Repeat</title><text>Same body</text></entry>
          <entry id="day-other-date" date="2026-11-25"><title>Different date</title><text>Same body</text></entry>
        </dayOne>
        """
        let apple = """
        <appleJournal>
          <entry id="apple" date="2026-11-26"><title>First Entry</title><message>A bold fixture.</message></entry>
          <entry id="apple-ambiguous-1" date="2026-11-26"><title>Repeat</title><message>Same body</message></entry>
          <entry id="apple-ambiguous-2" date="2026-11-26"><title>Repeat</title><message>Same body</message></entry>
          <entry id="apple-other-date" date="2026-11-26"><title>Different date</title><message>Same body</message></entry>
        </appleJournal>
        """
        try engine.ingest(store.xml.parse(Data(dayOne.utf8)), platform: .dayOne)
        try engine.ingest(store.xml.parse(Data(apple.utf8)), platform: .apple)
        XCTAssertTrue(engine.linkLikelyCopies())
        XCTAssertFalse(engine.linkLikelyCopies())
        try store.save(engine.document)
        try Engine(store).publishReview(issues: [], supported: [.dayOne, .apple])

        let review = try XCTUnwrap(ReviewState.load(from: root))
        let entries = try XCTUnwrap(review.preview)
        let matched = entries.filter { $0.title == "First Entry" }
        XCTAssertEqual(matched.count, 1)
        let first = try XCTUnwrap(matched.first)
        XCTAssertEqual(first.dayOne?.modified, "2026-11-27T00:35:34Z")
        XCTAssertEqual(first.apple?.entryDate, "2026-11-26")
        XCTAssertNil(first.apple?.modified)
        XCTAssertFalse(review.items.contains { $0.id == first.id })
        XCTAssertEqual(entries.filter(\.possibleExistingCopy).count, 5)
    }

    func testBatchSkipsPossibleCopiesAndPriorObservationsMissingFromPair() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try Store(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try Engine(store)
        let earlier = """
        <dayOne><entry id="historical"><title>Historical</title><text>Old body</text></entry></dayOne>
        """
        let dayOne = """
        <dayOne><entry id="day-copy"><text># Likely a copy

        A **bold** word.</text></entry></dayOne>
        """
        let apple = """
        <appleJournal><entry id="apple-copy"><title>Likely a copy</title><message>A bold word.</message></entry></appleJournal>
        """
        try engine.ingest(store.xml.parse(Data(earlier.utf8)), platform: .dayOne)
        let dayOneIDs = try engine.ingest(store.xml.parse(Data(dayOne.utf8)), platform: .dayOne)
        let appleIDs = try engine.ingest(store.xml.parse(Data(apple.utf8)), platform: .apple)
        try engine.publishReview(issues: [], supported: [.apple, .dayOne], observed: [.dayOne: dayOneIDs, .apple: appleIDs])

        let review = try XCTUnwrap(ReviewState.load(from: root))
        XCTAssertEqual(review.preview?.filter(\.possibleExistingCopy).count, 2)
        XCTAssertEqual(review.availableCreations.map(\.title), ["Historical"])
        XCTAssertEqual(review.preview?.first { $0.title == "Historical" }?.dayOne?.seenInRun, false)
        XCTAssertTrue(review.batchCreations.isEmpty)
    }

    func testLegacyReviewStillProvidesPendingActions() throws {
        let legacy = #"{"items":[{"id":"123","title":"Test entry","kind":"checkApple"}],"compatibility":[]}"#
        let review = try JSONDecoder().decode(ReviewState.self, from: Data(legacy.utf8))
        XCTAssertEqual(review.items.first?.kind, .checkApple)
        XCTAssertNil(review.preview)
    }
}
