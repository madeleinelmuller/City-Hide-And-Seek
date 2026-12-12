import XCTest

@testable import SeekCore

final class StorageTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let zone = Zone.circle(center: Point(latitude: 37.79, longitude: -122.42), radius: 500)

    // GameLink uses base64-encoded SHA-256 digests as player IDs.
    private func id(_ index: Int) -> String {
        Data((0..<32).map { UInt8(truncatingIfNeeded: index * 31 + $0 * 17) }).base64EncodedString()
    }

    private func lobby() -> Room {
        Room(code: "ABC234", owner: id(0), name: "Alex", canChat: true)
    }

    private func started() -> Room {
        var room = lobby()
        XCTAssertNil(room.admit(id(1), name: "Bo", canChat: true))
        XCTAssertNil(room.apply(.zone(zone), from: room.host, at: now))
        for player in room.players {
            XCTAssertNil(room.apply(.ready(true), from: player.id, at: now))
        }
        XCTAssertNil(room.apply(.start, from: room.host, at: now))
        return room
    }

    func testWireRoundTripsRequestAsBinaryPropertyList() throws {
        let session = UUID()
        let command = Command(token: UUID(), round: 3, action: .post("Hi 👋", teamOnly: true), setupID: UUID())
        let data = try Wire.encode(.request(session, command))
        XCTAssertTrue(data.starts(with: "bplist00".utf8))
        guard case .request(let decodedID, let decodedCommand) = Wire.decode(data) else {
            return XCTFail("Expected a request packet")
        }
        XCTAssertEqual(decodedID, session)
        XCTAssertEqual(decodedCommand, command)
    }

    func testWireRejectsMalformedTruncatedAndNonBinaryInput() throws {
        let packet = Packet.hello("ABC234", "Bo", true, nil)
        let valid = try Wire.encode(packet)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        XCTAssertNil(Wire.decode(try encoder.encode(packet)))
        encoder.outputFormat = .binary
        XCTAssertNil(Wire.decode(try encoder.encode(["unexpected": "schema"])))
        XCTAssertNil(Wire.decode(Data()))
        XCTAssertNil(Wire.decode(Data("bplist00broken".utf8)))
        XCTAssertNil(Wire.decode(valid.dropLast()))
    }

    func testWireRejectsOversizedButOtherwiseDecodablePacketInBothDirections() throws {
        let packet = Packet.rejected("ABC234", String(repeating: "x", count: 65_536))
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let oversized = try encoder.encode(packet)
        XCTAssertGreaterThan(oversized.count, 65_536)
        XCTAssertNil(Wire.decode(oversized))
        XCTAssertThrowsError(try Wire.encode(packet)) { error in
            guard case Wire.Failure.tooLarge = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testSavePointRestoresIdentityRoomAndLocalBlocks() throws {
        let room = started()
        let save = SavePoint(me: id(1), room: room, blocked: [id(0), id(2)], savedAt: now)
        let data = try PropertyListEncoder().encode(save)
        let restored = try PropertyListDecoder().decode(SavePoint.self, from: data)
        XCTAssertTrue(restored.usable(at: now))
        XCTAssertEqual(restored.me, save.me)
        XCTAssertEqual(restored.savedAt, now)
        XCTAssertEqual(restored.room, room)
        XCTAssertEqual(restored.blocked, save.blocked)
    }

    func testSavedLobbyChecksAgeClockSkewMembershipAndRoomValidity() {
        let room = lobby()
        let save = SavePoint(me: id(0), room: room, blocked: [], savedAt: now)
        XCTAssertFalse(save.usable(at: now.addingTimeInterval(-61)))
        XCTAssertTrue(save.usable(at: now.addingTimeInterval(-60)))
        XCTAssertTrue(save.usable(at: now.addingTimeInterval(21_599)))
        XCTAssertFalse(save.usable(at: now.addingTimeInterval(21_600)))
        XCTAssertFalse(SavePoint(me: id(1), room: room, blocked: [], savedAt: now).usable(at: now))
        var invalid = room
        invalid.rules.minutes = 0
        XCTAssertFalse(SavePoint(me: id(0), room: invalid, blocked: [], savedAt: now).usable(at: now))
        invalid = room
        invalid.recentPosts = [id(1): [now]]
        XCTAssertFalse(SavePoint(me: id(0), room: invalid, blocked: [], savedAt: now).usable(at: now))
        invalid.recentPosts = [id(0): Array(repeating: now, count: 6)]
        XCTAssertFalse(SavePoint(me: id(0), room: invalid, blocked: [], savedAt: now).usable(at: now))
    }

    func testRoundRecoveryExpiresThirtyMinutesAfterTheActualEnd() throws {
        var room = started()
        let deadline = try XCTUnwrap(room.endsAt)
        let active = SavePoint(me: id(0), room: room, blocked: [], savedAt: now)
        XCTAssertTrue(active.usable(at: deadline.addingTimeInterval(1_799)))
        XCTAssertFalse(active.usable(at: deadline.addingTimeInterval(1_800)))
        let early = now.addingTimeInterval(90)
        XCTAssertNil(room.apply(.finish, from: room.host, at: early))
        let finished = SavePoint(me: id(0), room: room, blocked: [], savedAt: early)
        XCTAssertTrue(finished.usable(at: early.addingTimeInterval(1_799)))
        XCTAssertFalse(finished.usable(at: early.addingTimeInterval(1_800)))
    }

    // Distinct strings avoid binary property list deduplication. Each name has
    // 24 characters and 96 UTF-8 bytes. Combining marks exercise chat's 280
    // character and 560 UTF-8 byte limits while also expanding UTF-16 storage.
    private func name(_ index: Int) -> String {
        String(repeating: String(Unicode.Scalar(0x20000 + index)!), count: 24)
    }

    private func message(_ index: Int) -> String {
        let label = String(index)
        return label + String(repeating: "x\u{301}", count: 140) + String(repeating: "x", count: 140 - label.count)
    }

    private func busyRoom() -> Room {
        var room = Room(code: "ABC234", owner: id(0), name: name(0), canChat: true)
        let earlier = now.addingTimeInterval(-3_600)
        for index in 8..<72 {
            XCTAssertNil(room.admit(id(index), name: name(index), canChat: true))
            XCTAssertNil(room.apply(.remove(id(index)), from: room.host, at: earlier))
        }
        // Prior players' reports still contain text after the original posts
        // roll out of the chat window. Later posts use other names and IDs.
        for index in 72..<84 {
            let author = id(index)
            let reporter = id(index + 44)
            let sentAt = earlier.addingTimeInterval(Double(index))
            XCTAssertNil(room.admit(author, name: name(index), canChat: true))
            XCTAssertNil(room.admit(reporter, name: name(index + 44), canChat: true))
            XCTAssertNil(room.apply(.post(message(index), teamOnly: false), from: author, at: sentAt))
            XCTAssertNil(room.apply(.report(author, room.posts.last?.id), from: reporter, at: sentAt))
            XCTAssertNil(room.apply(.leave, from: reporter, at: sentAt))
            XCTAssertNil(room.apply(.leave, from: author, at: sentAt))
        }
        // Fill the remaining members' per-sender rate histories. Cycle visitors
        // through the eighth seat to retain 32 unique authors in recent chat.
        for index in 0..<7 {
            XCTAssertNil(room.admit(id(index), name: name(index), canChat: true))
            for offset in 0..<5 {
                let sentAt = earlier.addingTimeInterval(90 + Double(index * 5 + offset) / 2)
                XCTAssertNil(room.apply(.post("hi", teamOnly: false), from: id(index), at: sentAt))
            }
        }
        for index in 84..<116 {
            let author = id(index)
            let sentAt = earlier.addingTimeInterval(Double(index + 40))
            XCTAssertNil(room.admit(author, name: name(index), canChat: true))
            XCTAssertNil(room.apply(.post(message(index), teamOnly: false), from: author, at: sentAt))
            XCTAssertNil(room.apply(.leave, from: author, at: sentAt))
        }
        XCTAssertNil(room.admit(id(7), name: name(7), canChat: true))
        room.processed = (0..<64).map { _ in UUID() }
        XCTAssertNil(room.apply(.zone(zone), from: room.host, at: now))
        XCTAssertNil(room.apply(.team(id(1), .seeker), from: room.host, at: now))
        for player in room.players {
            XCTAssertNil(room.apply(.ready(true), from: player.id, at: now))
        }
        XCTAssertNil(room.apply(.start, from: room.host, at: now))
        for index in 2..<7 {
            let foundAt = now.addingTimeInterval(Double(60 + index))
            XCTAssertNil(room.apply(.catchPlayer(id(index)), from: id(1), at: foundAt))
        }
        return room
    }

    func testFullRoomStateAndHandoffFitIn64KiB() throws {
        let room = busyRoom()
        XCTAssertTrue(room.valid(for: id(1)))
        XCTAssertEqual(room.players.count, 8)
        XCTAssertTrue(room.players.allSatisfy { $0.id.count == 44 && $0.name.utf8.count == 96 })
        XCTAssertEqual(room.zone?.points.count, Zone.maximumPointCount)
        XCTAssertEqual(room.banned.count, 64)
        XCTAssertEqual(room.processed.count, 64)
        XCTAssertEqual(room.posts.count, 32)
        XCTAssertTrue(room.posts.allSatisfy { $0.text.count == 280 && $0.text.utf8.count == 560 })
        XCTAssertEqual(room.reports.count, 12)
        XCTAssertTrue(room.reports.allSatisfy { $0.excerpt.utf8.count == 560 })
        XCTAssertEqual(room.recentPosts.count, 7)
        XCTAssertTrue(room.recentPosts.values.allSatisfy { $0.count == 5 })

        let guest = room.projected(for: id(1))
        XCTAssertTrue(guest.recentPosts.isEmpty)
        XCTAssertTrue(guest.reports.isEmpty)
        let state = try Wire.encode(.state(guest))
        XCTAssertLessThanOrEqual(state.count, 65_536)
        guard case .state(let decoded) = Wire.decode(state) else { return XCTFail("Expected room state") }
        XCTAssertEqual(decoded, guest)

        var next = room
        next.host = id(1)
        next.epoch += 1
        XCTAssertNil(next.apply(.leave, from: room.host, at: now.addingTimeInterval(70)))
        XCTAssertTrue(next.valid(for: next.host))
        let handoff = try Wire.encode(.handoff(next))
        XCTAssertLessThanOrEqual(handoff.count, 65_536)
        guard case .handoff(let successor) = Wire.decode(handoff) else { return XCTFail("Expected handoff") }
        XCTAssertEqual(successor, next)
    }
}
