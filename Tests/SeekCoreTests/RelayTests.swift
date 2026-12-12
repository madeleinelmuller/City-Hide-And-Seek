import XCTest

@testable import SeekCore

final class RelayTests: XCTestCase {
    private typealias Network = [String: Relay]
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let code = "ABC234"
    private let origin = Point(latitude: 0, longitude: 0)

    private func device(_ id: String, restore: Room? = nil, chat: Bool = true, at date: Date? = nil) -> Relay {
        Relay(
            me: id, name: id.capitalized, canChat: chat, code: code,
            hosting: id == "host", restore: restore, now: date ?? now)
    }

    // Deliver a batch at a time so all devices act on their current observations
    // before any responses arrive. Keep time fixed while the network settles.
    private func exchange(_ devices: inout Network, at date: Date? = nil) throws {
        for _ in 0..<12 {
            var batch: [(String, Delivery)] = []
            for id in devices.keys.sorted() {
                batch += devices[id]!.drain().map { (id, $0) }
            }
            if batch.isEmpty { return }
            for (sender, delivery) in batch {
                let data = try Wire.encode(delivery.packet)
                let decoded = try XCTUnwrap(Wire.decode(data))
                devices[delivery.to]?.receive(decoded, from: sender, now: date ?? now)
            }
        }
        XCTFail("Packet exchange did not settle")
    }

    private func connect(_ devices: inout Network, at date: Date) throws {
        let ids = Set(devices.keys)
        for id in ids { devices[id]!.updatePeers(ids, now: date) }
        try exchange(&devices, at: date)
    }

    private func network(_ ids: [String] = ["host", "ada"], headStart: Int? = nil) throws -> Network {
        var devices = Dictionary(uniqueKeysWithValues: ids.map { ($0, device($0)) })
        try connect(&devices, at: now)
        XCTAssertEqual(devices["host"]?.receipts, Set(ids))
        if let headStart {
            devices["host"]!.submit(.zone(.circle(center: origin, radius: 200)), now: now)
            devices["host"]!.submit(.rules(Rules(minutes: 1, headStart: headStart, ping: 10)), now: now)
            try exchange(&devices)  // Deliver the configuration being accepted.
            for id in ids { devices[id]!.submit(.ready(true), now: now) }
            try exchange(&devices)
            devices["host"]!.submit(.start, now: now)
            try exchange(&devices)
            XCTAssertTrue(devices.values.allSatisfy { $0.room?.active == true })
        }
        return devices
    }

    private func fix(_ north: Double, accuracy: Double = 5, age: Double = 0) -> Fix {
        Fix(
            point: Point(latitude: north / 111_195, longitude: 0),
            accuracy: accuracy, time: now.addingTimeInterval(-age))
    }

    func testRestoringALobbyRequiresANewCheckIn() throws {
        var devices = try network()
        devices["host"]!.submit(.zone(.circle(center: origin, radius: 300)), now: now)
        try exchange(&devices)
        for id in devices.keys.sorted() { devices[id]!.submit(.ready(true), now: now) }
        try exchange(&devices)
        let saved = try XCTUnwrap(devices["host"]?.room)
        XCTAssertNil(saved.startProblem)
        let restoredHost = device("host", restore: saved)
        XCTAssertFalse(try XCTUnwrap(restoredHost.room?.player("host")).ready)
        devices["ada"] = device("ada", restore: saved.projected(for: "ada"))
        try connect(&devices, at: now)
        try tick(&devices, after: 1)
        XCTAssertFalse(try XCTUnwrap(devices["host"]?.room?.player("ada")).ready)
        XCTAssertTrue(devices["ada"]!.pending.isEmpty)
    }

    func testReadyIsBoundToTheApprovedSetup() throws {
        var devices = try network()
        devices["ada"]!.submit(.ready(true), now: now)
        devices["host"]!.submit(.zone(.circle(center: origin, radius: 300)), now: now)
        try exchange(&devices)
        XCTAssertFalse(try XCTUnwrap(devices["host"]?.room?.player("ada")).ready)
        XCTAssertNotNil(devices["ada"]?.notice)
        devices["ada"]!.submit(.ready(true), now: now)
        try exchange(&devices)
        XCTAssertTrue(try XCTUnwrap(devices["host"]?.room?.player("ada")).ready)
    }

    func testUnadmittedPeersDoNotGetRosterGreetings() throws {
        var devices = try network()
        for id in devices.keys {
            devices[id]!.updatePeers(["host", "ada", "stranger"], now: now)
            XCTAssertFalse(devices[id]!.drain().contains { $0.to == "stranger" })
        }
    }

    func testAdmissionChecksTransportPeerRoomCodeAndSession() throws {
        var host = device("host")
        host.updatePeers(["ada", "host"], now: now)
        XCTAssertEqual(host.peers, ["ada"])
        _ = host.drain()
        host.receive(.hello(code, "Bo", true, nil), from: "bo", now: now)
        host.receive(.hello("DEF567", "Ada", true, nil), from: "ada", now: now)
        host.receive(.hello(code, "Ada", true, UUID()), from: "ada", now: now)
        XCTAssertEqual(host.room?.players.count, 1)
        XCTAssertTrue(host.drain().isEmpty)
        let longName = String(repeating: "a", count: 23) + " b"
        host.receive(.hello(code, longName, true, nil), from: "ada", now: now)
        let room = try XCTUnwrap(host.room)
        XCTAssertTrue(room.valid(for: "ada"))
        XCTAssertEqual(room.player("ada")?.name, String(repeating: "a", count: 23))
        XCTAssertEqual(host.receipts, ["host"])
    }

    func testRetryAfterLostRepliesAppliesCommandOnceAndResendsUnacknowledgedState() throws {
        let devices = try network()
        var host = try XCTUnwrap(devices["host"])
        var guest = try XCTUnwrap(devices["ada"])
        guest.submit(.post("hello", teamOnly: false), now: now)
        let command = try XCTUnwrap(guest.pending.first)
        _ = guest.drain()  // Drop the first request completely.
        let firstRetry = now.addingTimeInterval(3)
        guest.tick(now: firstRetry)
        for packet in guest.drain() { host.receive(packet.packet, from: "ada", now: firstRetry) }
        XCTAssertEqual(host.room?.posts.map(\.id), [command.token])
        let revision = host.room?.revision
        _ = host.drain()  // Drop both the reply and the new state.
        let secondRetry = now.addingTimeInterval(7)
        guest.tick(now: secondRetry)
        for delivery in guest.drain() { host.receive(delivery.packet, from: "ada", now: secondRetry) }
        XCTAssertEqual(host.room?.revision, revision)
        XCTAssertEqual(host.room?.posts.count, 1)
        for delivery in host.drain() {
            if case .state = delivery.packet { guest.receive(delivery.packet, from: "host", now: secondRetry) }
        }
        XCTAssertTrue(guest.pending.isEmpty)
        XCTAssertEqual(guest.room?.posts, host.room?.posts)
        XCTAssertEqual(host.receipts, ["host"])
        for delivery in guest.drain() { host.receive(delivery.packet, from: "ada", now: secondRetry) }
        XCTAssertEqual(host.receipts, ["host", "ada"])
    }

    func testOnlyCurrentHostCanAcknowledgeRejectOrChangeAuthority() throws {
        let devices = try network(["host", "ada", "bo"])
        var guest = try XCTUnwrap(devices["bo"])
        let initial = try XCTUnwrap(guest.room)
        guest.submit(.ready(true), now: now)
        let token = try XCTUnwrap(guest.pending.first?.token)
        guest.receive(.reply(initial.id, token, nil), from: "ada", now: now)
        guest.receive(.reply(UUID(), token, nil), from: "host", now: now)
        guest.receive(.rejected(code, "removed"), from: "ada", now: now)
        var forged = initial
        forged.host = "ada"
        forged.epoch += 1
        guest.receive(.state(forged), from: "ada", now: now)
        guest.receive(.handoff(forged), from: "ada", now: now)
        XCTAssertEqual(guest.room, initial)
        XCTAssertNil(guest.rejection)
        XCTAssertEqual(guest.pending.map(\.token), [token])
        guest.receive(.reply(initial.id, token, "denied"), from: "host", now: now)
        XCTAssertEqual(guest.notice, "denied")
        XCTAssertTrue(guest.pending.isEmpty)
    }

    func testGuestCannotReuseHostPostOrReportIDsAsCommandTokens() throws {
        var host = try XCTUnwrap(network(["host", "ada", "bo"])["host"])
        host.submit(.post("original", teamOnly: false), now: now)
        host.submit(.report("bo", nil), now: now)
        _ = host.drain()
        let original = try XCTUnwrap(host.room)
        let collisions: [(UUID, Action)] = [
            (try XCTUnwrap(original.posts.first?.id), .post("duplicate", teamOnly: false)),
            (try XCTUnwrap(original.reports.first?.id), .report("bo", nil)),
        ]
        for (id, action) in collisions {
            let command = Command(token: id, round: original.round, action: action, setupID: original.setupID)
            host.receive(.request(original.id, command), from: "ada", now: now)
            XCTAssertEqual(host.room, original)
            let response = try XCTUnwrap(host.drain().first)
            guard case .reply(_, let token, let error) = response.packet else { return XCTFail("Expected reply") }
            XCTAssertEqual(token, id)
            XCTAssertNotNil(error)
        }
    }

    func testRequestDeduplicationIsBoundedAndRejectsEarlierRounds() throws {
        var host = try XCTUnwrap(network()["host"])
        let original = try XCTUnwrap(host.room)
        let commands = (0..<70).map { index in
            Command(
                token: UUID(), round: original.round, action: .ready(index.isMultiple(of: 2)),
                setupID: original.setupID)
        }
        for command in commands {
            host.receive(.request(original.id, command), from: "ada", now: now)
            _ = host.drain()
        }
        let latest = try XCTUnwrap(host.room)
        XCTAssertEqual(latest.processed, commands.suffix(64).map(\.token))
        XCTAssertTrue(latest.valid(for: "ada"))
        let stale = Command(token: UUID(), round: original.round - 1, action: .ready(true), setupID: original.setupID)
        host.receive(.request(original.id, stale), from: "ada", now: now)
        host.receive(.request(UUID(), commands[0]), from: "ada", now: now)
        host.receive(.request(original.id, commands[6]), from: "ada", now: now)
        XCTAssertEqual(host.room, latest)
    }

    func testRejectsMalformedStaleAndUnrelatedSnapshots() throws {
        let devices = try network(headStart: 0)
        var guest = try XCTUnwrap(devices["ada"])
        let initial = try XCTUnwrap(guest.room)
        let invalid: [(inout Room) -> Void] = [
            { $0.epoch = -1 }, { $0.revision = Int.max }, { $0.round = 0 },
            { $0.banned.insert("ada") }, { $0.players.append($0.players[0]) },
            { $0.zone = Zone(points: []) }, { $0.rules.minutes = Int.max },
            { $0.endsAt = nil }, { $0.endsAt = Date.distantFuture },
        ]
        for corrupt in invalid {
            var copy = initial
            copy.revision += 1
            corrupt(&copy)
            XCTAssertFalse(copy.valid(for: "ada"))
            guest.receive(.state(copy), from: "host", now: now)
        }
        var stale = initial
        stale.revision -= 1
        guest.receive(.state(stale), from: "host", now: now)
        let unrelated = try XCTUnwrap(network()["host"]?.room)
        guest.receive(.state(unrelated), from: "host", now: now)
        XCTAssertEqual(guest.room, initial)
        XCTAssertTrue(guest.drain().isEmpty)
    }

    func testPendingCommandsAreBoundedAndDiscardedOnRematch() throws {
        var devices = try network(headStart: 0)
        devices["ada"]!.updatePeers([], now: now)
        devices["host"]!.updatePeers([], now: now)
        for _ in 0..<21 { devices["ada"]!.submit(.post("old round", teamOnly: true), now: now) }
        XCTAssertEqual(devices["ada"]?.pending.count, 20)
        XCTAssertNotNil(devices["ada"]?.notice)
        devices["host"]!.submit(.finish, now: now)
        devices["host"]!.submit(.rematch, now: now)
        try connect(&devices, at: now.addingTimeInterval(5))
        XCTAssertEqual(devices["ada"]?.room?.round, 2)
        XCTAssertEqual(devices["ada"]?.pending.count, 0)
        XCTAssertEqual(devices["host"]?.room?.posts.count, 0)
    }

    func testHostRemovalRejectsGuestAndPreventsReentry() throws {
        var devices = try network()
        devices["host"]!.submit(.remove("ada"), now: now)
        try exchange(&devices)
        XCTAssertNotNil(devices["ada"]?.rejection)
        XCTAssertNil(devices["host"]?.room?.player("ada"))
        devices["ada"] = device("ada")
        try connect(&devices, at: now)
        XCTAssertNotNil(devices["ada"]?.rejection)
        XCTAssertNil(devices["ada"]?.room)
    }

    func testRevokedPermissionImmediatelyHidesSavedChatAndCancelsQueuedPosts() throws {
        var devices = try network()
        devices["host"]!.submit(.post("earlier", teamOnly: false), now: now)
        try exchange(&devices)
        var guest = try XCTUnwrap(devices["ada"])
        let snapshot = try XCTUnwrap(guest.room)
        XCTAssertEqual(snapshot.posts.count, 1)
        guest.updatePeers([], now: now)
        guest.submit(.post("queued", teamOnly: false), now: now)
        guest.submit(.ready(true), now: now)
        guest.permissions(false)
        XCTAssertEqual(guest.pending.map(\.action), [.ready(true)])
        XCTAssertEqual(guest.room?.posts.count, 0)
        guest.updatePeers(["host"], now: now)
        guest.receive(.state(snapshot), from: "host", now: now)
        XCTAssertEqual(guest.room?.posts.count, 0)
        XCTAssertEqual(guest.room?.player("ada")?.canChat, false)
        let restored = device("ada", restore: snapshot, chat: false)
        XCTAssertEqual(restored.room?.posts.count, 0)
        XCTAssertFalse(restored.connected)
    }

    func testFinishedRoomNeedsAcknowledgementOfLatestRevisionAfterReconnect() throws {
        var devices = try network(headStart: 0)
        devices["host"]!.updatePeers([], now: now)
        devices["ada"]!.updatePeers([], now: now)
        devices["host"]!.submit(.finish, now: now)
        let finished = try XCTUnwrap(devices["host"]?.room)
        XCTAssertEqual(finished.outcome, .stopped)
        devices["host"]!.updatePeers(["ada"], now: now)
        for receipt in [
            Packet.receipt(finished.id, finished.epoch, finished.revision - 1),
            .receipt(finished.id, finished.epoch + 1, finished.revision),
            .receipt(UUID(), finished.epoch, finished.revision),
        ] {
            devices["host"]!.receive(receipt, from: "ada", now: now)
        }
        XCTAssertEqual(devices["host"]?.receipts, ["host"])
        devices["ada"]!.updatePeers(["host"], now: now)
        try exchange(&devices)
        XCTAssertEqual(devices["ada"]?.room?.outcome, .stopped)
        XCTAssertEqual(devices["ada"]?.room?.revision, devices["host"]?.room?.revision)
        XCTAssertEqual(devices["host"]?.receipts, ["host", "ada"])
    }

    func testRestoredHostExpiresRoundAndRequiresPeersToReconnect() throws {
        let devices = try network(headStart: 10)
        let saved = try XCTUnwrap(devices["host"]?.room)
        let restored = device("host", restore: saved, at: now.addingTimeInterval(70))
        XCTAssertTrue(restored.hosting)
        XCTAssertEqual(restored.room?.id, saved.id)
        XCTAssertEqual(restored.room?.outcome, .escaped)
        XCTAssertEqual(restored.room?.player("ada")?.online, false)
        XCTAssertEqual(restored.radar, Radar())
        var invalid = saved
        invalid.players.removeAll()
        XCTAssertNil(device("ada", restore: invalid).room)
        XCTAssertNil(device("outsider", restore: saved).room)
    }

    private func tick(_ devices: inout Network, after seconds: TimeInterval) throws {
        let date = now.addingTimeInterval(seconds)
        for id in devices.keys.sorted() { devices[id]!.tick(now: date) }
        try exchange(&devices, at: date)
    }

    func testOneSidedPeerLossRecoversByHeartbeatWithoutElection() throws {
        var devices = try network()
        devices["ada"]!.updatePeers([], now: now)
        XCTAssertNotNil(devices["ada"]?.waitingSince)
        devices["ada"]!.updatePeers(["host"], now: now)
        try exchange(&devices)
        XCTAssertNil(devices["ada"]?.waitingSince)
        for second in stride(from: 4, through: 36, by: 4) {
            try tick(&devices, after: Double(second))
            XCTAssertTrue(devices.values.allSatisfy { $0.connected && $0.room?.epoch == 0 })
        }
    }

    func testSurvivorsChooseOneHostRetryChatAndAcceptReturningOriginalOwner() throws {
        var devices = try network(["host", "ada", "bo"], headStart: 0)
        let saved = try XCTUnwrap(devices.removeValue(forKey: "host")?.room)
        try connect(&devices, at: now)
        for id in ["ada", "bo"] {
            devices[id]!.submit(.post(id, teamOnly: false), now: now)
        }
        for second in [4, 8, 12, 14] {
            try tick(&devices, after: Double(second))
            XCTAssertFalse(devices.values.contains(where: \.hosting))
        }
        try tick(&devices, after: 15)
        XCTAssertEqual(devices.values.filter(\.hosting).map(\.me), ["ada"])
        XCTAssertEqual(devices["ada"]?.room?.player("host")?.online, false)
        try tick(&devices, after: 18)
        let later = now.addingTimeInterval(19)
        devices["host"] = device("host", restore: saved, at: later)
        try connect(&devices, at: later)
        for device in devices.values {
            let room = try XCTUnwrap(device.room)
            XCTAssertEqual(room.id, saved.id)
            XCTAssertEqual(room.epoch, 1)
            XCTAssertEqual(room.host, "ada")
            XCTAssertEqual(room.posts.map(\.text).sorted(), ["ada", "bo"])
            XCTAssertTrue(room.players.allSatisfy(\.online))
            XCTAssertTrue(device.pending.isEmpty)
        }
    }

    func testPartitionedHostsAndUninterruptedThirdPeerConverge() throws {
        var devices = try network(["host", "ada", "bo"])
        devices["ada"]!.updatePeers([], now: now)
        devices["bo"]!.updatePeers(["host"], now: now)
        devices["host"]!.updatePeers(["bo"], now: now)
        try exchange(&devices)
        for second in [4, 8, 12, 15] { try tick(&devices, after: Double(second)) }
        XCTAssertEqual(devices.values.filter(\.hosting).count, 2)
        try connect(&devices, at: now.addingTimeInterval(16))
        for second in [20, 24, 28, 32, 36] { try tick(&devices, after: Double(second)) }
        XCTAssertEqual(devices.values.filter(\.hosting).map(\.me), ["ada"])
        XCTAssertTrue(devices.values.allSatisfy { $0.connected && $0.room?.host == "ada" })
        XCTAssertEqual(devices["ada"]?.receipts, ["host", "ada", "bo"])
    }

    func testIsolatedSurvivorsBreakEqualEpochTieByPlayerID() throws {
        var devices = try network(["host", "ada", "bo"])
        devices["host"] = nil
        devices["ada"]!.updatePeers([], now: now)
        devices["bo"]!.updatePeers([], now: now)
        try tick(&devices, after: 15)
        XCTAssertTrue(devices.values.allSatisfy { $0.hosting && $0.room?.epoch == 1 })
        try connect(&devices, at: now.addingTimeInterval(16))
        XCTAssertEqual(devices.values.filter(\.hosting).map(\.me), ["ada"])
        XCTAssertEqual(devices["bo"]?.room, devices["ada"]?.room)
    }

    func testExplicitHandoffTransfersReportsOnlyToSuccessor() throws {
        var devices = try network(["host", "ada", "bo"])
        devices["ada"]!.submit(.report("bo", nil), now: now)
        try exchange(&devices)
        var host = try XCTUnwrap(devices.removeValue(forKey: "host"))
        host.leave(now: now)
        let transfers = host.drain()
        XCTAssertEqual(Set(transfers.map(\.to)), ["ada", "bo"])
        for delivery in transfers {
            guard case .handoff(let snapshot) = delivery.packet else { return XCTFail("Missing handoff") }
            XCTAssertEqual(snapshot.reports.count, delivery.to == "ada" ? 1 : 0)
            devices[delivery.to]!.receive(delivery.packet, from: "host", now: now)
        }
        try exchange(&devices)
        XCTAssertTrue(
            devices.values.allSatisfy {
                $0.connected && $0.room?.host == "ada" && $0.room?.epoch == 1 && $0.room?.player("host") == nil
            })
        XCTAssertEqual(devices["ada"]?.room?.reports.first?.subject, "bo")
        XCTAssertEqual(devices["bo"]?.room?.reports.count, 0)
    }

    func testHandoffSkipsSilentPeerStillListedByTransport() throws {
        let devices = try network(["host", "ada", "bo"])
        var host = try XCTUnwrap(devices["host"])
        let later = now.addingTimeInterval(16)
        host.receive(.hello(code, "Bo", true, host.room?.id), from: "bo", now: later)
        host.tick(now: later)
        XCTAssertEqual(host.room?.player("ada")?.online, false)
        _ = host.drain()
        host.leave(now: later)
        let successors = host.drain().compactMap { delivery -> String? in
            guard case .handoff(let room) = delivery.packet else { return nil }
            return room.host
        }
        XCTAssertEqual(Set(successors), ["bo"])
    }

    func testFixAccuracyAgeAndGameLifetimeLimitLocationUploads() throws {
        XCTAssertTrue(fix(0, accuracy: 0, age: -5).usable(at: now))
        XCTAssertTrue(fix(0, accuracy: 50, age: 20).usable(at: now))
        var lobby = try XCTUnwrap(network()["ada"])
        lobby.record(fix(0), now: now)
        XCTAssertTrue(lobby.drain().isEmpty)
        var guest = try XCTUnwrap(network(headStart: 0)["ada"])
        for invalid in [
            fix(0, accuracy: -1), fix(0, accuracy: 51), fix(0, accuracy: .nan),
            fix(0, age: 20.1), fix(0, age: -5.1), fix(.infinity),
        ] {
            XCTAssertFalse(invalid.usable(at: now))
            guest.record(invalid, now: now)
        }
        guest.record(fix(0, age: -60), now: now.addingTimeInterval(60))
        XCTAssertTrue(guest.drain().isEmpty)
        guest.record(fix(5), now: now)
        let output = guest.drain()
        XCTAssertEqual(output.map(\.to), ["host"])
        guard case .fix(let id, let round, let location) = output.first?.packet else {
            return XCTFail("Expected one location update")
        }
        XCTAssertEqual(id, guest.room?.id)
        XCTAssertEqual(round, guest.room?.round)
        XCTAssertEqual(location, fix(5))
    }

    func testRadarSharesAlliesOnlyAndQuantizesOpponentRangeAtPingInterval() throws {
        var devices = try network(["host", "ada", "bo"], headStart: 4)
        devices["host"]!.record(fix(0), now: now)
        devices["ada"]!.record(fix(4), now: now)
        devices["bo"]!.record(fix(26), now: now)
        try exchange(&devices)
        try tick(&devices, after: 0)
        XCTAssertTrue(devices.values.allSatisfy { $0.radar.ranges.isEmpty && $0.radar.pingAt == nil })
        XCTAssertEqual(devices["ada"]?.radar.allies, ["bo": fix(26)])
        XCTAssertEqual(devices["bo"]?.radar.allies, ["ada": fix(4)])
        XCTAssertEqual(devices["host"]?.radar.allies, [:])
        try tick(&devices, after: 4)
        XCTAssertEqual(devices["host"]?.radar.ranges, ["ada": 10, "bo": 30])
        XCTAssertEqual(devices["ada"]?.radar.ranges, ["host": 10])
        XCTAssertEqual(devices["bo"]?.radar.ranges, ["host": 30])

        let moved = now.addingTimeInterval(6)
        devices["bo"]!.record(fix(82, age: -6), now: moved)
        try exchange(&devices, at: moved)
        try tick(&devices, after: 6)
        XCTAssertEqual(devices["ada"]?.radar.allies, ["bo": fix(82, age: -6)])
        XCTAssertEqual(devices["host"]?.radar.ranges["bo"], 30)
        try tick(&devices, after: 14)
        XCTAssertEqual(devices["host"]?.radar.ranges["bo"], 80)
        XCTAssertEqual(devices["bo"]?.radar.pingAt, now.addingTimeInterval(14))
        try tick(&devices, after: 24)
        XCTAssertEqual(devices["host"]?.radar.ranges, [:])
        XCTAssertEqual(devices["bo"]?.radar.allies, [:])
    }

    func testCaptureStopsSharingAndFinishedRoundClearsEveryRadar() throws {
        var devices = try network(["host", "ada", "bo"], headStart: 0)
        for id in devices.keys.sorted() { devices[id]!.record(fix(0), now: now) }
        try exchange(&devices)
        try tick(&devices, after: 0)
        XCTAssertEqual(devices["host"]?.radar.ranges.count, 2)
        devices["host"]!.submit(.catchPlayer("ada"), now: now)
        try exchange(&devices)
        XCTAssertEqual(devices["ada"]?.radar, Radar())
        devices["ada"]!.record(fix(10), now: now)
        XCTAssertTrue(devices["ada"]!.drain().isEmpty)
        try tick(&devices, after: 2)
        XCTAssertEqual(devices["host"]?.radar.ranges, ["bo": 10])
        XCTAssertEqual(devices["bo"]?.radar.allies, [:])
        devices["host"]!.submit(.catchPlayer("bo"), now: now.addingTimeInterval(3))
        try exchange(&devices, at: now.addingTimeInterval(3))
        XCTAssertTrue(devices.values.allSatisfy { $0.radar == Radar() && $0.room?.outcome == .caught })
    }

    func testRejectsReplayedMalformedAndMisaddressedRadar() throws {
        var guest = try XCTUnwrap(network(["host", "ada", "bo"], headStart: 0)["ada"])
        let room = try XCTUnwrap(guest.room)
        let current = Radar(allies: ["bo": fix(1)], ranges: ["host": 20], pingAt: now, sampledAt: now)
        guest.receive(.radar(room.id, room.round, current), from: "bo", now: now)
        guest.receive(.radar(UUID(), room.round, current), from: "host", now: now)
        guest.receive(.radar(room.id, room.round + 1, current), from: "host", now: now)
        XCTAssertEqual(guest.radar, Radar())
        for invalid in [
            Radar(allies: ["host": fix(1)], sampledAt: now),
            Radar(allies: ["ada": fix(1)], sampledAt: now),
            Radar(allies: ["bo": fix(1, accuracy: 100)], sampledAt: now),
            Radar(ranges: ["unknown": 20], sampledAt: now),
            Radar(ranges: ["bo": 20], sampledAt: now),
            Radar(ranges: ["host": -1], sampledAt: now),
            Radar(sampledAt: now.addingTimeInterval(-21)),
            Radar(sampledAt: now.addingTimeInterval(6)),
        ] {
            guest.receive(.radar(room.id, room.round, invalid), from: "host", now: now)
            XCTAssertEqual(guest.radar, Radar())
        }
        guest.receive(.radar(room.id, room.round, current), from: "host", now: now)
        let older = Radar(sampledAt: now.addingTimeInterval(-1))
        guest.receive(.radar(room.id, room.round, older), from: "host", now: now)
        XCTAssertEqual(guest.radar, current)
    }
}
