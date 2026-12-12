import XCTest

final class PracticeFlowTests: XCTestCase {
    @MainActor
    func testPracticeRoundAndRematch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        func tap(_ identifier: String) {
            let button = app.buttons[identifier].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 18), "Missing \(identifier)")
            for _ in 0..<4 where !button.isHittable {
                // Pan beside the interactive map, which has its own gestures.
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.8))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.3))
                start.press(forDuration: 0.1, thenDragTo: end)
            }
            button.tap()
        }

        func capture(_ title: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = title
            shot.lifetime = .keepAlways
            add(shot)
        }

        XCTAssertTrue(app.buttons["home.practice"].waitForExistence(timeout: 8))
        capture("Home")
        tap("home.practice")
        XCTAssertTrue(app.buttons["lobby.ready"].waitForExistence(timeout: 5))
        capture("Practice lobby")
        tap("lobby.ready")
        tap("lobby.start")
        XCTAssertTrue(app.staticTexts["Wait here"].waitForExistence(timeout: 5))
        capture("Seeker head start")
        for id in ["bot-1", "bot-2"] {
            tap("chase.player.\(id)")
            let confirmation = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mark '")).firstMatch
            XCTAssertTrue(confirmation.waitForExistence(timeout: 4))
            confirmation.tap()
        }
        XCTAssertTrue(app.staticTexts["Seekers win!"].waitForExistence(timeout: 5))
        capture("Round result")
        tap("results.rematch")
        XCTAssertTrue(app.buttons["lobby.ready"].waitForExistence(timeout: 5))
    }
}
