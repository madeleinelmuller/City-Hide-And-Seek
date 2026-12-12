import XCTest

@testable import SeekCore

final class RoundTemplateTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testDefaultsAndCustomSelection() {
        XCTAssertEqual(Practice(name: "Alex", now: now).room.rules.template, .sprint)
        XCTAssertEqual(Rules().template, .classic)
        for preset in RoundTemplate.allCases {
            var rules = preset.rules
            XCTAssertTrue(rules.valid)
            XCTAssertEqual(rules.template, preset)
            rules.ping += 1
            XCTAssertNil(rules.template)
            rules.ping -= 1
            XCTAssertEqual(rules.template, preset)
        }
    }

    func testPreviewMatchesHostClockAcrossPresetsAndLimits() {
        let custom = [
            Rules(minutes: 1, headStart: 0, ping: 5),
            Rules(minutes: 7, headStart: 43, ping: 17),
            Rules(minutes: 120, headStart: 300, ping: 60),
        ]
        for rules in RoundTemplate.allCases.map(\.rules) + custom {
            var game = Practice(name: "Alex", now: now)
            XCTAssertNil(game.submit(.rules(rules), now: now))
            XCTAssertNil(game.submit(.ready(true), now: now))
            XCTAssertNil(game.submit(.start, now: now))
            XCTAssertEqual(game.room.searchAt, now.addingTimeInterval(Double(rules.headStart)))
            XCTAssertEqual(game.room.endsAt, now.addingTimeInterval(Double(rules.totalSeconds)))
        }
    }
}
