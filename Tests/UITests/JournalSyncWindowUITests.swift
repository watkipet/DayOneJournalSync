import XCTest

final class JournalSyncWindowUITests: XCTestCase {
    func testWindowCanResizeHorizontallyAndVertically() throws {
        let app = XCUIApplication(bundleIdentifier: "com.dayonejournalsync.app")
        app.launch()
        addTeardownBlock {
            if app.state == .runningForeground {
                app.terminate()
            }
        }

        let window = app.windows["Journal Sync"].firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let initialFrame = window.frame
        XCTAssertGreaterThanOrEqual(initialFrame.width, 880)

        let rightEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -0.5, dy: 0))
        rightEdge.press(forDuration: 0.1,
                        thenDragTo: rightEdge.withOffset(CGVector(dx: 200, dy: 0)))
        let widenedFrame = waitForFrame(window) { $0.width > initialFrame.width + 100 }
        XCTAssertGreaterThan(widenedFrame.width, initialFrame.width + 100)

        let bottomEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
            .withOffset(CGVector(dx: 0, dy: -0.5))
        bottomEdge.press(forDuration: 0.1,
                         thenDragTo: bottomEdge.withOffset(CGVector(dx: 0, dy: 100)))
        let tallerFrame = waitForFrame(window) { $0.height > widenedFrame.height + 50 }
        XCTAssertGreaterThan(tallerFrame.height, widenedFrame.height + 50)

        let resizedRightEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -0.5, dy: 0))
        resizedRightEdge.press(forDuration: 0.1,
                               thenDragTo: resizedRightEdge.withOffset(CGVector(dx: -100, dy: 0)))
        let narrowedFrame = waitForFrame(window) { $0.width < widenedFrame.width }
        XCTAssertLessThan(narrowedFrame.width, widenedFrame.width)
        XCTAssertGreaterThanOrEqual(narrowedFrame.width, 680)
    }

    private func waitForFrame(_ window: XCUIElement, matching predicate: (CGRect) -> Bool) -> CGRect {
        let deadline = Date().addingTimeInterval(2)
        var frame = window.frame
        while !predicate(frame), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            frame = window.frame
        }
        return frame
    }
}
