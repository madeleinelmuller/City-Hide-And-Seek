import XCTest

@testable import SeekCore

/// Keep packet delivery explicit here. Losing a state packet and losing its
/// acknowledgement are different failures, even on a reliable connection.
final class ContinuityTests: XCTestCase {
    private let code = "ABC234"
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let center = Point(latitude: 51, longitude: -1)

    private func host(running: Bool = true, headStart: Int = 0) throws -> Relay {
        var relay = Relay(me: "host", name: "Host", canChat: true, code: code, hosting: true, now: now)
        relay.updatePeers(["amy", "bo"], now: now)
        for id in ["amy", "bo"] {
            relay.receive(.hello(code, id.capitalized, true, nil), from: id, now: now)
        }
        relay.submit(.zone(.circle(center: center, radius: 200)), now: now)
        relay.submit(.rules(Rules(minutes: 1, headStart: headStart, ping: 5)), now: now)
        if running {
            let lobby = try XCTUnwrap(relay.room)
            for id in ["amy", "bo"] {
                let request = Command(token: UUID(), round: lobby.round, action: .ready(true), setupID: lobby.setupID)
                relay.receive(.request(lobby.id, request), from: id, now: now)
            }
            relay.submit(.ready(true), now: now)
            relay.submit(.start, now: now)
            XCTAssertTrue(relay.room?.active == true)
        }
        _ = relay.drain()
        return relay
    }

    private func guest(_ id: String, in room: Room, restoring: Bool = false) -> Relay {
        var relay = Relay(
            me: id, name: id.capitalized, canChat: true, code: code, hosting: false,
            restore: restoring ? room : nil, now: now)
        relay.updatePeers(Set(room.players.map(\.id)), now: now)
        if !restoring { relay.receive(.state(room), from: room.host, now: now) }
        _ = relay.drain()
        return relay
    }

    private func fix(at date: Date) -> Fix {
        Fix(point: center, accuracy: 3, time: date)
    }

    func testSuccessReplyWithoutStateDoesNotLoseReadyOrApplyItTwice() throws {
        var owner = try host(running: false)
        var amy = guest("amy", in: try XCTUnwrap(owner.room))
        amy.submit(.ready(true), now: now)
        let command = try XCTUnwrap(amy.pending.first)
        for delivery in amy.drain() { owner.receive(delivery.packet, from: "amy", now: now) }
        let accepted = try XCTUnwrap(owner.room)
        XCTAssertTrue(accepted.player("amy")?.ready == true)
        for delivery in owner.drain() where delivery.to == "amy" {
            if case .reply = delivery.packet { amy.receive(delivery.packet, from: "host", now: now) }
        }
        XCTAssertEqual(amy.pending, [command])
        XCTAssertEqual(amy.room?.player("amy")?.ready, false)

        let later = now.addingTimeInterval(3)
        amy.tick(now: later)
        for delivery in amy.drain() {
            if case .request = delivery.packet { owner.receive(delivery.packet, from: "amy", now: later) }
        }
        for delivery in owner.drain() where delivery.to == "amy" {
            if case .state = delivery.packet { amy.receive(delivery.packet, from: "host", now: later) }
        }
        XCTAssertEqual(owner.room, accepted)
        XCTAssertEqual(amy.room, accepted.projected(for: "amy"))
        XCTAssertTrue(amy.pending.isEmpty)
    }

    func testLostResultAndLostReceiptAreRetriedUntilAcknowledged() throws {
        var owner = try host()
        var amy = guest("amy", in: try XCTUnwrap(owner.room))
        owner.submit(.finish, now: now)
        _ = owner.drain()
        for seconds in [4.0, 8.0] {
            let later = now.addingTimeInterval(seconds)
            owner.tick(now: later)
            for delivery in owner.drain() where delivery.to == "amy" {
                amy.receive(delivery.packet, from: "host", now: later)
            }
            XCTAssertEqual(amy.room?.outcome, .stopped)
            let receipt = try XCTUnwrap(amy.drain().first)
            XCTAssertFalse(owner.receipts.contains("amy"))
            if seconds == 8 { owner.receive(receipt.packet, from: "amy", now: later) }
        }
        XCTAssertTrue(owner.receipts.contains("amy"))
        owner.tick(now: now.addingTimeInterval(12))
        let destinations = owner.drain().compactMap { delivery -> String? in
            if case .state = delivery.packet { return delivery.to }
            return nil
        }
        XCTAssertEqual(destinations, ["bo"])
    }

    func testRestoredHostAlreadyHasItsOwnResultAndIgnoresUnrelatedDisconnects() throws {
        var owner = try host()
        owner.submit(.finish, now: now)
        let result = try XCTUnwrap(owner.room)
        owner = Relay(me: "host", name: "Host", canChat: true, code: code, hosting: true, restore: result, now: now)
        XCTAssertEqual(owner.receipts, ["host"])
        owner.updatePeers(["amy", "visitor"], now: now)
        owner.receive(.hello(code, "Amy", true, result.id), from: "amy", now: now)
        let latest = try XCTUnwrap(owner.room)
        owner.receive(.receipt(latest.id, latest.epoch, latest.revision), from: "amy", now: now)
        owner.updatePeers(["amy"], now: now)
        XCTAssertEqual(owner.receipts, ["host", "amy"])
    }

    func testOlderSaveRecoversEvenWhenHostAlreadyHasNewerReceipt() throws {
        var owner = try host()
        var old = try XCTUnwrap(owner.room)
        // The same device has since regained authority after an election.
        var reelected = old
        reelected.epoch += 2
        reelected.revision += 2
        owner = Relay(
            me: "host", name: "Host", canChat: true, code: code, hosting: true, restore: reelected, now: now)
        owner.updatePeers(["amy", "bo"], now: now)
        owner.receive(.hello(code, "Amy", true, old.id), from: "amy", now: now)
        owner.submit(.finish, now: now)
        let result = try XCTUnwrap(owner.room)
        _ = owner.drain()
        owner.receive(.receipt(result.id, result.epoch, result.revision), from: "amy", now: now)
        for epoch in [old.epoch, result.epoch] {
            old.epoch = epoch
            var amy = guest("amy", in: old, restoring: true)
            XCTAssertFalse(amy.connected)
            amy.record(fix(at: now), now: now)
            XCTAssertTrue(amy.drain().isEmpty)
            owner.receive(.hello(code, "Amy", true, old.id), from: "amy", now: now)
            for delivery in owner.drain() { amy.receive(delivery.packet, from: "host", now: now) }
            for delivery in amy.drain() { owner.receive(delivery.packet, from: "amy", now: now) }
            for delivery in owner.drain() { amy.receive(delivery.packet, from: "host", now: now) }
            XCTAssertTrue(amy.connected)
            XCTAssertEqual(amy.room?.outcome, .stopped)
            XCTAssertEqual(amy.room?.revision, result.revision)
        }
    }

    func testRestoredGuestsElectOneHostAfterStartingInIsolation() throws {
        let saved = try XCTUnwrap(host().room)
        func restore(_ id: String) -> Relay {
            Relay(
                me: id, name: id.capitalized, canChat: true, code: code, hosting: false,
                restore: saved.projected(for: id), now: now)
        }
        // Neither phone has seen a peer or received a disconnect since relaunch.
        var amy = restore("amy")
        var bo = restore("bo")
        let election = now.addingTimeInterval(15)
        amy.tick(now: election)
        bo.tick(now: election)
        XCTAssertTrue(amy.hosting && bo.hosting)
        XCTAssertEqual(amy.room?.epoch, bo.room?.epoch)

        let reunion = election.addingTimeInterval(1)
        amy.updatePeers(["bo"], now: reunion)
        bo.updatePeers(["amy"], now: reunion)
        // Exchange greetings, competing snapshots and the winning receipt.
        for _ in 0..<3 {
            let fromAmy = amy.drain()
            let fromBo = bo.drain()
            for delivery in fromAmy { bo.receive(delivery.packet, from: "amy", now: reunion) }
            for delivery in fromBo { amy.receive(delivery.packet, from: "bo", now: reunion) }
        }
        XCTAssertTrue(amy.hosting)
        XCTAssertFalse(bo.hosting)
        XCTAssertEqual(bo.room, amy.room?.projected(for: "bo"))
        XCTAssertEqual(amy.receipts, ["amy", "bo"])
    }

    func testReturningHostCannotReopenAPublishedResult() throws {
        try checkReunionAfterFinish(.stopped)
    }

    func testReturningHostCannotRollBackARematch() throws {
        try checkReunionAfterFinish(.rematch)
    }

    func testIsolatedTimeoutCannotOverturnAnEarlierWin() throws {
        try checkReunionAfterFinish(.caughtBeforeTimeout)
    }

    private enum SplitRound { case stopped, rematch, caughtBeforeTimeout }

    private func checkReunionAfterFinish(_ scenario: SplitRound) throws {
        let owner = try host()
        let original = try XCTUnwrap(owner.room)
        var phones = ["host": owner, "amy": guest("amy", in: original), "bo": guest("bo", in: original)]
        let ids = phones.keys.sorted()
        func advance(to second: Int) {
            let date = now.addingTimeInterval(Double(second))
            for id in ids { phones[id]?.tick(now: date) }
            for _ in 0..<8 {
                var batch: [(String, Delivery)] = []
                for id in ids { batch += phones[id]!.drain().map { (id, $0) } }
                if batch.isEmpty { return }
                for (sender, delivery) in batch {
                    phones[delivery.to]?.receive(delivery.packet, from: sender, now: date)
                }
            }
            XCTFail("Packet exchange did not settle")
        }

        // Amy loses connectivity while the host and Bo stay together.
        let split = now.addingTimeInterval(1)
        phones["amy"]?.updatePeers([], now: split)
        phones["host"]?.updatePeers(["bo"], now: split)
        phones["bo"]?.updatePeers(["host"], now: split)
        if scenario == .caughtBeforeTimeout {
            // The seeker can still find both hiders in person while Amy is offline.
            phones["host"]?.submit(.catchPlayer("amy"), now: now.addingTimeInterval(2))
            phones["host"]?.submit(.catchPlayer("bo"), now: now.addingTimeInterval(3))
            advance(to: 3)
            XCTAssertEqual(phones["bo"]?.room?.outcome, .caught)
        } else {
            phones["host"]?.submit(.finish, now: now.addingTimeInterval(2))
            advance(to: 2)
            XCTAssertEqual(phones["bo"]?.room?.outcome, .stopped)
        }
        XCTAssertEqual(phones["host"]?.receipts, ["host", "bo"])
        if scenario == .rematch { phones["host"]?.submit(.rematch, now: now.addingTimeInterval(3)) }
        for second in [4, 8, 12, 16] { advance(to: second) }
        XCTAssertTrue(phones["amy"]?.hosting == true)
        XCTAssertTrue(phones["amy"]?.room?.active == true)
        let published = try XCTUnwrap(phones["host"]?.room)
        XCTAssertGreaterThan(try XCTUnwrap(phones["amy"]?.room?.epoch), published.epoch)

        var reconnectAt = 17
        if scenario == .caughtBeforeTimeout {
            for second in stride(from: 20, through: 60, by: 4) { advance(to: second) }
            XCTAssertEqual(phones["amy"]?.room?.outcome, .escaped)
            XCTAssertEqual(phones["bo"]?.room?.outcome, .caught)
            reconnectAt = 61
        }
        let reunion = now.addingTimeInterval(Double(reconnectAt))
        for id in ids { phones[id]?.updatePeers(Set(ids), now: reunion) }
        for offset in stride(from: 0, through: 20, by: 4) { advance(to: reconnectAt + offset) }
        XCTAssertEqual(phones.values.filter(\.hosting).count, 1)
        let authority = try XCTUnwrap(phones.values.first(where: \.hosting))
        let agreed = try XCTUnwrap(authority.room)
        XCTAssertEqual(agreed.id, original.id)
        XCTAssertEqual(agreed.round, scenario == .rematch ? 2 : 1)
        XCTAssertEqual(agreed.phase(at: reunion), scenario == .rematch ? .lobby : .finished)
        XCTAssertEqual(agreed.setupID, published.setupID)
        XCTAssertEqual(agreed.outcome, published.outcome)
        XCTAssertEqual(agreed.endsAt, published.endsAt)
        XCTAssertEqual(agreed.standings, published.standings)
        XCTAssertEqual(authority.receipts, Set(ids))
        for id in ids { XCTAssertEqual(phones[id]?.room, agreed.projected(for: id)) }
    }

    func testInitialHostCannotLoseAuthorityToAnUnelectedPeer() throws {
        let room = try XCTUnwrap(host().room)
        var bo = guest("bo", in: room)
        bo.updatePeers(["amy"], now: now)
        var pretender = room
        pretender.host = "amy"
        pretender.revision += 1
        bo.receive(.state(pretender), from: "amy", now: now)
        XCTAssertEqual(bo.room, room)
        XCTAssertFalse(bo.connected)
    }

    func testSnapshotCannotKeepConsentAfterChangingTheZoneOrRole() throws {
        let room = try XCTUnwrap(host(running: false).room)
        var amy = guest("amy", in: room)
        var moved = room
        moved.revision += 1
        moved.zone = .circle(center: center, radius: 800)
        amy.receive(.state(moved), from: "host", now: now)
        XCTAssertEqual(amy.room, room)
        var reassigned = room
        reassigned.revision += 1
        reassigned.players[1].team = .seeker
        amy.receive(.state(reassigned), from: "host", now: now)
        XCTAssertEqual(amy.room, room)
        reassigned.setupID = UUID()
        amy.receive(.state(reassigned), from: "host", now: now)
        XCTAssertEqual(amy.room, reassigned)
    }

    func testFullQueueAndSilentSeatCannotPreventVoluntaryDeparture() throws {
        var owner = try host(running: false)
        let room = try XCTUnwrap(owner.room)
        var amy = guest("amy", in: room)
        for _ in 0..<20 { amy.submit(.ready(true), now: now) }
        XCTAssertEqual(amy.pending.count, 20)
        let later = now.addingTimeInterval(16)
        owner.tick(now: later)
        XCTAssertEqual(owner.room?.player("amy")?.online, false)
        amy.leave(now: later)
        let departure = amy.drain()
        XCTAssertEqual(departure.count, 1)
        for delivery in departure { owner.receive(delivery.packet, from: "amy", now: later) }
        XCTAssertNil(owner.room?.player("amy"))
        owner.receive(.hello(code, "Amy", true, room.id), from: "amy", now: later)
        XCTAssertNil(owner.room?.player("amy"))
        owner.receive(.hello(code, "Amy", true, nil), from: "amy", now: later)
        XCTAssertEqual(owner.room?.player("amy")?.ready, false)
    }

    func testQueuedActionsCannotGainAuthorityDuringAnElection() throws {
        let room = try XCTUnwrap(host().room)
        var amy = guest("amy", in: room)
        amy.updatePeers([], now: now)
        amy.submit(.finish, now: now)
        amy.submit(.remove("bo"), now: now)
        amy.submit(.post("still here", teamOnly: false), now: now)
        amy.tick(now: now.addingTimeInterval(16))
        XCTAssertTrue(amy.hosting)
        XCTAssertEqual(amy.room?.active, true)
        XCTAssertNotNil(amy.room?.player("bo"))
        XCTAssertEqual(amy.room?.posts.map(\.text), ["still here"])
    }

    func testConflictingSnapshotsCannotUndoACatchOrReopenTheResult() throws {
        var original = try XCTUnwrap(host().room)
        var amy = guest("amy", in: original)
        var conflict = original
        conflict.players[1].name = "Changed"
        amy.receive(.state(conflict), from: "host", now: now)
        XCTAssertEqual(amy.room, original)

        var caught = original
        XCTAssertNil(caught.apply(.catchPlayer("amy"), from: "host", at: now))
        amy.receive(.state(caught), from: "host", now: now)
        original.revision = caught.revision + 1
        amy.receive(.state(original), from: "host", now: now)
        XCTAssertEqual(amy.room, caught)
        var result = caught
        XCTAssertNil(result.apply(.finish, from: "host", at: now))
        amy.receive(.state(result), from: "host", now: now)
        caught.revision = result.revision + 1
        amy.receive(.state(caught), from: "host", now: now)
        XCTAssertEqual(amy.room, result)
    }

    func testGuestRestoreAndHandoffAlwaysProjectPrivateState() throws {
        var room = try XCTUnwrap(host().room)
        XCTAssertNil(room.apply(.post("seekers", teamOnly: true), from: "host", at: now))
        XCTAssertNil(room.apply(.report("amy", nil), from: "bo", at: now))
        var bo = guest("bo", in: room, restoring: true)
        XCTAssertEqual(bo.room, room.projected(for: "bo"))
        room.host = "amy"
        room.epoch += 1
        XCTAssertNil(room.apply(.leave, from: "host", at: now))
        XCTAssertFalse(room.reports.isEmpty)
        XCTAssertFalse(room.posts.isEmpty)
        bo.receive(.handoff(room), from: "host", now: now)
        XCTAssertEqual(bo.room, room.projected(for: "bo"))
        XCTAssertTrue(bo.room?.reports.isEmpty == true)
        XCTAssertTrue(bo.room?.posts.isEmpty == true)
    }

    func testRevokingChatCancelsUnsentPacketsAndNewPosts() throws {
        let room = try XCTUnwrap(host().room)
        var amy = guest("amy", in: room)
        amy.submit(.post("queued", teamOnly: true), now: now)
        amy.permissions(false)
        amy.submit(.post("disabled", teamOnly: false), now: now)
        XCTAssertTrue(amy.pending.isEmpty)
        for delivery in amy.drain() {
            if case .request = delivery.packet { XCTFail("Restricted chat left the device") }
        }
    }

    func testGuestAndHostPausesRetractPinsAndRangesUntilFreshFix() throws {
        var owner = try host()
        let room = try XCTUnwrap(owner.room)
        var amy = guest("amy", in: room)
        var bo = guest("bo", in: room)
        let location = fix(at: now)
        owner.record(location, now: now)
        for id in ["amy", "bo"] { owner.receive(.fix(room.id, 1, location), from: id, now: now) }
        owner.tick(now: now)
        for delivery in owner.drain() {
            if delivery.to == "amy" { amy.receive(delivery.packet, from: "host", now: now) }
            if delivery.to == "bo" { bo.receive(delivery.packet, from: "host", now: now) }
        }
        XCTAssertEqual(owner.radar.ranges, ["amy": 10, "bo": 10])
        XCTAssertEqual(amy.radar.allies, ["bo": location])
        XCTAssertEqual(bo.radar.allies, ["amy": location])
        XCTAssertEqual(bo.radar.ranges, ["host": 10])

        // Neither another seat nor a packet from an old round may opt Amy out.
        owner.receive(.withdraw(room.id, 1, "amy"), from: "bo", now: now)
        owner.receive(.withdraw(room.id, 2, "amy"), from: "amy", now: now)
        owner.receive(.withdraw(UUID(), 1, "amy"), from: "amy", now: now)
        bo.receive(.withdraw(room.id, 1, "amy"), from: "amy", now: now)
        XCTAssertEqual(owner.radar.ranges["amy"], 10)
        XCTAssertEqual(bo.radar.allies["amy"], location)

        amy.record(location, now: now)
        amy.withdrawFix()
        XCTAssertEqual(amy.radar, Radar())
        let withdrawal = amy.drain()
        XCTAssertEqual(withdrawal.count, 1)
        for delivery in withdrawal {
            let packet = try XCTUnwrap(Wire.decode(try Wire.encode(delivery.packet)))
            owner.receive(packet, from: "amy", now: now)
        }
        XCTAssertEqual(owner.radar.ranges, ["bo": 10])
        for delivery in owner.drain() where delivery.to == "bo" {
            bo.receive(delivery.packet, from: "host", now: now)
        }
        XCTAssertTrue(bo.radar.allies.isEmpty)
        XCTAssertEqual(bo.radar.ranges, ["host": 10])

        amy.record(location, now: now)
        XCTAssertTrue(amy.drain().isEmpty)
        owner.receive(.fix(room.id, 1, location), from: "amy", now: now)
        owner.tick(now: now.addingTimeInterval(2))
        for delivery in owner.drain() {
            if case .radar(_, _, let screen) = delivery.packet {
                XCTAssertNotEqual(delivery.to, "amy")
                XCTAssertNil(screen.allies["amy"])
            }
        }
        let later = now.addingTimeInterval(5)
        amy.record(fix(at: later), now: later)
        for delivery in amy.drain() { owner.receive(delivery.packet, from: "amy", now: later) }
        owner.tick(now: later)
        for delivery in owner.drain() where delivery.to == "bo" {
            bo.receive(delivery.packet, from: "host", now: later)
        }
        XCTAssertEqual(bo.radar.allies["amy"], fix(at: later))
        XCTAssertEqual(owner.radar.ranges["amy"], 10)
        owner.withdrawFix()
        XCTAssertEqual(owner.radar, Radar())
        for delivery in owner.drain() where delivery.to == "bo" {
            bo.receive(delivery.packet, from: "host", now: later)
        }
        XCTAssertTrue(bo.radar.ranges.isEmpty)
        XCTAssertEqual(bo.radar.allies["amy"], fix(at: later))
    }

    func testReconnectRequiresCurrentHostConfirmationBeforeSendingGPS() throws {
        let room = try XCTUnwrap(host().room)
        var amy = guest("amy", in: room)
        amy.record(fix(at: now), now: now)
        amy.updatePeers(["bo"], now: now)
        amy.updatePeers(["host", "bo"], now: now)
        amy.receive(.heartbeat(room.id, 0, room.revision - 1), from: "host", now: now)
        amy.record(fix(at: now), now: now)
        XCTAssertFalse(amy.connected)
        for delivery in amy.drain() {
            if case .fix = delivery.packet { XCTFail("Location uploaded before confirmation") }
        }
        amy.receive(.heartbeat(room.id, 0, room.revision), from: "host", now: now)
        amy.record(fix(at: now), now: now)
        XCTAssertEqual(amy.drain().map(\.to), ["host"])
        let later = now.addingTimeInterval(13)
        amy.record(fix(at: later), now: later)
        XCTAssertTrue(amy.drain().isEmpty)
        amy.receive(.heartbeat(room.id, 0, room.revision), from: "host", now: later)
        amy.record(fix(at: later), now: later)
        amy.receive(.rejected(code, "removed"), from: "host", now: later)
        amy.record(fix(at: later), now: later)
        XCTAssertFalse(amy.connected)
        XCTAssertTrue(amy.drain().isEmpty)
    }

    func testRadarHonorsHeadStartQuantizationCaptureAndDeadline() throws {
        var room = try XCTUnwrap(host(headStart: 5).room)
        var amy = guest("amy", in: room)
        let search = try XCTUnwrap(room.searchAt)
        let end = try XCTUnwrap(room.endsAt)
        let invalid = [
            Radar(ranges: ["host": 20], pingAt: now, sampledAt: now),
            Radar(ranges: ["host": 20], sampledAt: search),
            Radar(ranges: ["host": 23], pingAt: search, sampledAt: search),
        ]
        for screen in invalid {
            amy.receive(.radar(room.id, 1, screen), from: "host", now: search)
            XCTAssertEqual(amy.radar, Radar())
        }
        let screen = Radar(allies: ["bo": fix(at: search)], ranges: ["host": 20], pingAt: search, sampledAt: search)
        amy.receive(.radar(room.id, 1, screen), from: "host", now: search)
        XCTAssertEqual(amy.radar, screen)
        XCTAssertNil(room.apply(.catchPlayer("bo"), from: "host", at: search))
        amy.receive(.state(room), from: "host", now: search)
        XCTAssertNil(amy.radar.allies["bo"])
        var replay = screen
        replay.sampledAt = search.addingTimeInterval(1)
        amy.receive(.radar(room.id, 1, replay), from: "host", now: search)
        XCTAssertNil(amy.radar.allies["bo"])
        amy.tick(now: end)
        let late = Radar(ranges: ["host": 20], pingAt: end, sampledAt: end)
        amy.receive(.radar(room.id, 1, late), from: "host", now: end)
        XCTAssertEqual(amy.radar, Radar())
    }
}
