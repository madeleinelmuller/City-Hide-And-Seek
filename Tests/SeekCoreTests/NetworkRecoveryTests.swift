import XCTest

@testable import SeekCore

final class NetworkRecoveryTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let code = "ABC234"

    private func phone(_ id: String) -> Relay {
        Relay(me: id, name: id.capitalized, canChat: true, code: code, hosting: id == "host", now: now)
    }

    private func exchange(_ a: inout Relay, _ b: inout Relay, at date: Date) throws {
        for _ in 0..<8 {
            let fromA = a.drain().filter { $0.to == b.me }
            let fromB = b.drain().filter { $0.to == a.me }
            if fromA.isEmpty && fromB.isEmpty { return }
            for delivery in fromA {
                b.receive(try XCTUnwrap(Wire.decode(try Wire.encode(delivery.packet))), from: a.me, now: date)
            }
            for delivery in fromB {
                a.receive(try XCTUnwrap(Wire.decode(try Wire.encode(delivery.packet))), from: b.me, now: date)
            }
        }
        XCTFail("Packets did not settle")
    }

    private func lobby() throws -> (Relay, Relay) {
        var host = phone("host")
        var bo = phone("bo")
        bo.updatePeers(["host"], now: now)
        host.updatePeers(["bo"], now: now)
        try exchange(&host, &bo, at: now)
        XCTAssertEqual(host.receipts, ["host", "bo"])
        return (host, bo)
    }

    func testHandoffAfterMissingNewHostsAdmission() throws {
        var (host, bo) = try lobby()
        var amy = phone("amy")
        let ids: Set<String> = ["host", "amy", "bo"]
        host.updatePeers(ids, now: now)
        amy.updatePeers(ids, now: now)
        bo.updatePeers(ids, now: now)
        // Deliver Amy's admission only to Amy. Bo misses the roster update.
        try exchange(&host, &amy, at: now)
        XCTAssertNil(bo.room?.player("amy"))
        host.leave(now: now)
        for delivery in host.drain() {
            if delivery.to == "amy" { amy.receive(delivery.packet, from: "host", now: now) }
            if delivery.to == "bo" { bo.receive(delivery.packet, from: "host", now: now) }
        }
        let remaining: Set<String> = ["amy", "bo"]
        amy.updatePeers(remaining, now: now)
        bo.updatePeers(remaining, now: now)
        try exchange(&amy, &bo, at: now)
        XCTAssertTrue(amy.hosting)
        XCTAssertTrue(bo.connected)
        XCTAssertEqual(bo.room, amy.room?.projected(for: "bo"))
        XCTAssertEqual(amy.receipts, remaining)
    }

    func testLostReadyCannotRetryAfterWithdrawal() throws {
        var (host, bo) = try lobby()
        bo.submit(.ready(true), now: now)
        _ = bo.drain()
        bo.submit(.ready(false), now: now)
        try exchange(&host, &bo, at: now)
        let later = now.addingTimeInterval(4)
        bo.tick(now: later)
        try exchange(&host, &bo, at: later)
        XCTAssertEqual(host.room?.player("bo")?.ready, false)
        XCTAssertEqual(bo.room?.player("bo")?.ready, false)
        XCTAssertTrue(bo.pending.isEmpty)
    }

    func testOfflineChatCannotCrowdOutReadinessWithdrawal() throws {
        var (host, bo) = try lobby()
        bo.submit(.ready(true), now: now)
        try exchange(&host, &bo, at: now)
        XCTAssertEqual(host.room?.player("bo")?.ready, true)
        bo.updatePeers([], now: now)
        for _ in 0..<20 { bo.submit(.post("hello", teamOnly: false), now: now) }
        bo.submit(.ready(false), now: now)
        XCTAssertEqual(bo.pending.count, 20)
        XCTAssertEqual(bo.pending.last?.action, .ready(false))
        bo.updatePeers(["host"], now: now)
        try exchange(&host, &bo, at: now)
        let later = now.addingTimeInterval(4)
        bo.tick(now: later)
        try exchange(&host, &bo, at: later)
        XCTAssertEqual(host.room?.player("bo")?.ready, false)
        XCTAssertTrue(bo.pending.isEmpty)
    }

    func testGuestCanRegainChatWhenHostMissesRestriction() throws {
        var (host, bo) = try lobby()
        host.submit(.post("hello", teamOnly: false), now: now)
        try exchange(&host, &bo, at: now)
        bo.updatePeers([], now: now)
        bo.permissions(false)
        XCTAssertEqual(bo.room?.posts, [])
        bo.permissions(true)
        bo.updatePeers(["host"], now: now)
        // The permission change does not permit unrelated edits at the same revision.
        var conflicting = try XCTUnwrap(host.room)
        conflicting.players[0].ready = true
        bo.receive(.state(conflicting), from: "host", now: now)
        XCTAssertEqual(bo.room?.player("host")?.ready, false)
        XCTAssertEqual(bo.room?.posts, [])
        try exchange(&host, &bo, at: now)
        XCTAssertTrue(bo.connected)
        XCTAssertEqual(bo.room?.player("bo")?.canChat, true)
        XCTAssertEqual(bo.room?.posts.map(\.text), ["hello"])
    }

    func testFreshReceiptsKeepAnUninterruptedHostInCharge() throws {
        var (host, bo) = try lobby()
        var competing = try XCTUnwrap(host.room)
        competing.host = "bo"
        competing.epoch += 1
        competing.revision += 1
        for second in [0.0, 16.0, 32.0] {
            let date = now.addingTimeInterval(second)
            host.receive(.state(competing), from: "bo", now: date)
            try exchange(&host, &bo, at: date)
            XCTAssertTrue(host.hosting)
            XCTAssertEqual(host.receipts, ["host", "bo"])
            XCTAssertEqual(host.room, bo.room)
        }
    }

    func testUnidirectionalLossDoesNotLeaveTwoHosts() throws {
        var (host, bo) = try lobby()
        for second in stride(from: 4, through: 64, by: 4) {
            let date = now.addingTimeInterval(Double(second))
            bo.tick(now: date)
            host.tick(now: date)
            if second <= 36 {
                for delivery in bo.drain() { host.receive(delivery.packet, from: "bo", now: date) }
                _ = host.drain()
            } else {
                try exchange(&host, &bo, at: date)
            }
        }
        XCTAssertNotEqual(host.hosting, bo.hosting)
        XCTAssertEqual(host.room, bo.room)
        XCTAssertTrue(host.connected && bo.connected)
    }
}
