#if canImport(CryptoKit)
    import CryptoKit
    import XCTest

    @testable import SeekCore

    final class PeerChannelTests: XCTestCase {
        private func key(_ account: String, code: String = "ABC234", secret: Data = Data(0..<32)) throws -> RoomKey {
            try RoomKey(account: account, code: code, secret: SymmetricKey(data: secret))
        }

        private func pair() throws -> (PeerChannel, PeerChannel) {
            let host = PeerChannel(key: try key("host"))
            let guest = PeerChannel(key: try key("guest"))
            XCTAssertEqual(host.establish(guest.hello), true)
            XCTAssertEqual(guest.establish(host.hello), true)
            return (host, guest)
        }

        func testIdentityPreservesSavedSeatsOnlyForTheSameAccountRoomAndDevice() throws {
            let guest = try key("guest")
            // Existing saves use the fingerprint from the original GameLink implementation.
            XCTAssertEqual(guest.id, "7oEobS/mB14R+NloKfI/iPcyCajpeJFj3GUIE+1jSxY=")
            XCTAssertEqual(guest.id, try key("guest").id)
            XCTAssertNotEqual(guest.id, try key("host").id)
            XCTAssertNotEqual(guest.id, try key("guest", code: "ABC235").id)
            XCTAssertNotEqual(guest.id, try key("guest", secret: Data(1...32)).id)
        }

        func testOnlyAuthenticatedPacketsRevealPeerIdentity() throws {
            let (host, guest) = try pair()
            XCTAssertNil(host.id)
            XCTAssertNil(guest.id)
            let proof = try XCTUnwrap(host.seal(Data()))
            XCTAssertNil(host.open(proof))
            XCTAssertNil(host.id)
            XCTAssertEqual(guest.open(proof), Data())
            XCTAssertEqual(guest.id, try key("host").id)
            XCTAssertNil(host.id)
            let reply = try XCTUnwrap(guest.seal(Data()))
            XCTAssertEqual(host.open(reply), Data())
            XCTAssertEqual(host.id, try key("guest").id)
            XCTAssertEqual(host.establish(guest.hello), false)
            XCTAssertEqual(host.id, try key("guest").id)
            XCTAssertNil(host.open(reply))
        }

        func testRejectsInvalidGreetingsAndKeepsTheOriginalPeerPinned() throws {
            let host = PeerChannel(key: try key("host"))
            let guest = PeerChannel(key: try key("guest"))
            var invalid = guest.hello
            invalid[0] = 0
            XCTAssertNil(host.establish(invalid))
            XCTAssertNil(host.establish(guest.hello.dropLast()))
            XCTAssertNil(host.establish(host.hello))
            XCTAssertNil(host.seal(Data()))
            XCTAssertEqual(host.establish(guest.hello), true)
            XCTAssertEqual(guest.establish(host.hello), true)
            XCTAssertNil(host.establish(PeerChannel(key: try key("other")).hello))
            let proof = try XCTUnwrap(guest.seal(Data()))
            XCTAssertEqual(host.open(proof), Data())
            XCTAssertEqual(host.id, try key("guest").id)
        }

        func testPlayersWithDifferentRoomCodesCannotVerifyEachOther() throws {
            let host = PeerChannel(key: try key("host"))
            let guest = PeerChannel(key: try key("guest", code: "ABC235"))
            XCTAssertEqual(host.establish(guest.hello), true)
            XCTAssertEqual(guest.establish(host.hello), true)
            let proof = try XCTUnwrap(host.seal(Data()))
            XCTAssertNil(guest.open(proof))
            XCTAssertNil(guest.id)
        }

        func testPayloadLimitTamperingAndLateDelivery() throws {
            let (host, guest) = try pair()
            let payload = Data(repeating: 42, count: 65_536)
            let earlier = try XCTUnwrap(host.seal(Data([1])))
            let packet = try XCTUnwrap(host.seal(payload))
            XCTAssertNil(host.seal(payload + Data([0])))
            XCTAssertNil(guest.open(packet + Data([0])))
            XCTAssertNil(guest.open(packet.dropLast()))
            var corrupt = packet
            corrupt[20] ^= 1
            XCTAssertNil(guest.open(corrupt))
            XCTAssertNil(guest.id)
            XCTAssertEqual(guest.open(packet), payload)
            XCTAssertNil(guest.open(packet))
            XCTAssertNil(guest.open(earlier))
        }

        func testOneSidedReconnectRequiresFreshProofAndDiscardsInflightPackets() throws {
            let (host, oldGuest) = try pair()
            let proof = try XCTUnwrap(oldGuest.seal(Data()))
            XCTAssertEqual(host.open(proof), Data())
            let stale = try XCTUnwrap(oldGuest.seal(Data([1])))
            let oldHello = host.hello
            let guest = PeerChannel(key: try key("guest"))
            XCTAssertEqual(host.establish(guest.hello), true)
            XCTAssertNotEqual(host.hello, oldHello)
            XCTAssertNil(host.id)
            XCTAssertNil(host.open(stale))
            XCTAssertEqual(guest.establish(host.hello), true)
            let newProof = try XCTUnwrap(guest.seal(Data()))
            XCTAssertEqual(host.open(newProof), Data())
            XCTAssertEqual(host.id, try key("guest").id)
            XCTAssertNil(host.open(stale))
            let response = try XCTUnwrap(host.seal(Data([2])))
            XCTAssertNil(oldGuest.open(response))
            XCTAssertEqual(guest.open(response), Data([2]))
            XCTAssertEqual(guest.id, try key("host").id)
        }
    }
#endif
