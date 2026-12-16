import XCTest

final class PracticeFlowTests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()

    @MainActor private func tap(_ identifier: String) {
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

    @MainActor private func capture(_ title: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = title
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testPracticeRoundAndRematch() {
        continueAfterFailure = false
        app.launch()

        XCTAssertTrue(app.buttons["home.practice"].waitForExistence(timeout: 8))
        capture("Home")
        tap("home.practice")
        XCTAssertTrue(app.buttons["lobby.ready"].waitForExistence(timeout: 5))
        capture("Practice lobby")
        // A cold MapKit launch can keep XCTest waiting for idle longer than
        // Sprint's ten seconds. Exercise both phases with the real Classic clock.
        tap("lobby.rules")
        let sprint = app.buttons["rules.preset.sprint"]
        XCTAssertTrue(sprint.waitForExistence(timeout: 12))
        XCTAssertTrue(sprint.isSelected)
        tap("rules.preset.classic")
        tap("rules.save")
        tap("lobby.ready")
        tap("lobby.start")
        XCTAssertTrue(app.staticTexts["Wait here"].waitForExistence(timeout: 18))
        let firstHider = app.buttons["chase.player.bot-1"]
        XCTAssertFalse(firstHider.exists)
        XCTAssertFalse(app.buttons["chase.player.bot-2"].exists)
        capture("Seeker head start")
        XCTAssertTrue(firstHider.waitForExistence(timeout: 80))
        XCTAssertFalse(app.staticTexts["Wait here"].exists)
        capture("Seeker clues")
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
        XCTAssertTrue(app.buttons["practice.role.hider"].isSelected)
    }

    @MainActor
    func testHiderRulesChatAndSteering() {
        continueAfterFailure = false
        app.launch()
        tap("home.practice")
        tap("practice.role.hider")
        XCTAssertTrue(app.buttons["practice.role.hider"].isSelected)
        tap("lobby.rules")
        tap("rules.preset.classic")
        XCTAssertTrue(app.buttons["rules.preset.classic"].isSelected)
        capture("Classic rules")
        tap("rules.save")
        tap("room.chat")
        tap("chat.reply.0")
        XCTAssertTrue(app.buttons["chat.send"].isEnabled)
        tap("chat.send")
        XCTAssertTrue(app.staticTexts["On my way!"].waitForExistence(timeout: 5))
        capture("Room chat")
        tap("chat.close")
        tap("lobby.ready")
        tap("lobby.start")
        XCTAssertTrue(app.staticTexts["Go hide!"].waitForExistence(timeout: 8))
        tap("practice.north")
        XCTAssertTrue(app.staticTexts["Steering"].waitForExistence(timeout: 5))
        capture("Hider steering")
    }

    @MainActor
    func testInviteOpensForReview() {
        continueAfterFailure = false
        app.launch()
        XCTAssertTrue(app.buttons["home.join"].waitForExistence(timeout: 10))
        app.open(URL(string: "cityhideandseek://join/ABC234")!)
        let field = app.textFields["entry.code"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        XCTAssertEqual(field.value as? String, "ABC234")
        XCTAssertTrue(app.buttons["entry.submit"].exists)
        capture("Review invitation")
        // A second link should replace the code even while the sheet is open.
        app.open(URL(string: "cityhideandseek://join/XYZ789")!)
        let updated = app.textFields.matching(NSPredicate(format: "value == %@", "XYZ789")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 8))
        tap("entry.cancel")
        XCTAssertTrue(app.buttons["home.join"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testHostPlansAndDiscardsZoneBeforeConnecting() {
        continueAfterFailure = false
        app.launch()
        tap("home.host")
        tap("entry.zone")
        let save = app.buttons["zone.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 12))
        XCTAssertFalse(save.isEnabled)
        let center = app.buttons["zone.center"]
        XCTAssertTrue(center.wait(for: \.isEnabled, toEqual: true, timeout: 12))
        center.tap()
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        capture("Play zone editor")
        tap("zone.save")
        XCTAssertTrue(app.buttons["entry.removeZone"].waitForExistence(timeout: 8))
        capture("Host plan")
        tap("entry.zone")
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertTrue(save.isEnabled)
        tap("zone.cancel")
        tap("entry.removeZone")
        XCTAssertTrue(app.buttons["entry.removeZone"].waitForNonExistence(timeout: 5))
        tap("entry.cancel")
        XCTAssertTrue(app.buttons["home.host"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testLargeTextPracticeAndExit() {
        continueAfterFailure = false
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM",
            "-AppleInterfaceStyle", "Dark",
        ]
        app.launch()
        XCTAssertTrue(app.buttons["home.host"].waitForExistence(timeout: 12))
        capture("Large text home")
        tap("home.practice")
        XCTAssertTrue(app.buttons["practice.role.seeker"].waitForExistence(timeout: 8))
        capture("Large text practice")
        tap("practice.role.hider")
        XCTAssertTrue(app.buttons["practice.role.hider"].isSelected)
        tap("room.exit")
        tap("End practice")
        XCTAssertTrue(app.buttons["home.host"].waitForExistence(timeout: 8))
    }
}
