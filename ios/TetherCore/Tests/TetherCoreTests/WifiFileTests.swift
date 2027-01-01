import CryptoKit
import Network
import XCTest
@testable import TetherCore

final class WifiFileTests: XCTestCase {
    private let key = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
    private func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    /// The same values as in WifiFileTest.kt.
    func testFramesReadTheSameOnBothPhones() throws {
        XCTAssertEqual(hex(try WifiFile.seal(key, WifiFile.iPhone, 1, Data("register".utf8))), "67b3d8953780556c0994cbc04abd58351754599e0d46ab6b")
        let ok = try WifiFile.seal(key, WifiFile.android, (1 << 33) + 5, Data("ok".utf8))
        XCTAssertEqual(hex(ok), "f530a5dc235ea2548f8801e4515be674f34a")
        XCTAssertEqual(try WifiFile.open(key, WifiFile.android, (1 << 33) + 5, ok), Data("ok".utf8))
        XCTAssertThrowsError(try WifiFile.open(key, WifiFile.iPhone, (1 << 33) + 5, ok))
    }

    /// Both ends in this process, joined over the loopback.
    func testAFileGoesBothWays() async throws {
        let raw = Data((0..<32).map { UInt8($0) }), key = self.key
        let listener = try NWListener(using: .tcp, on: .any)
        let came = AsyncStream<NWConnection> { s in
            listener.newConnectionHandler = { c in c.start(queue: .global()); s.yield(c) }
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        defer { listener.cancel() }
        let dir = FileManager.default.temporaryDirectory
        let from = dir.appendingPathComponent(UUID().uuidString), there = dir.appendingPathComponent(UUID().uuidString), back = dir.appendingPathComponent(UUID().uuidString)
        let bytes = Data((0..<300_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: from)
        let port = Int(listener.port!.rawValue)
        async let phone: Void = {
            var it = came.makeAsyncIterator()
            guard let c = await it.next() else { return }
            let p = WifiPipe(c, key: key, side: WifiFile.android)
            let f = try await p.read(); XCTAssertEqual(f, Data("f1".utf8))
            try await p.receive(into: there, size: 300_001); try await p.stored()
            try await p.send(there, size: 300_001)
        }()
        let opened = await WifiPipe.meet("f1", door: nil, hosts: ["127.0.0.1"], port: port, key: raw, seconds: 5, headStart: 0, wifiOnly: false)
        let me = try XCTUnwrap(opened)
        try await me.send(from, size: bytes.count)
        try await me.receive(into: back, size: bytes.count); try await me.stored()
        try await phone
        XCTAssertEqual(try Data(contentsOf: there), bytes); XCTAssertEqual(try Data(contentsOf: back), bytes)
    }

    /// This iPhone cannot go out: the Android phone comes to its door, after somebody who does not know the key; and the
    /// file goes on where it stopped.
    func testTheAndroidPhoneComesToTheDoor() async throws {
        let opened = await WifiDoor.open("f1")
        let door = try XCTUnwrap(opened)
        XCTAssertGreaterThan(door.port, 0)
        let bytes = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let from = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let there = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: from); try bytes.prefix(70_000).write(to: there)
        let port = NWEndpoint.Port(rawValue: UInt16(door.port))!, key = SymmetricKey(data: door.key)
        func call(_ k: SymmetricKey) async throws -> WifiPipe {
            let c = NWConnection(host: "127.0.0.1", port: port, using: .tcp); c.start(queue: .global())
            let p = WifiPipe(c, key: k, side: WifiFile.android)
            try await p.write(Data("f1".utf8))
            return p
        }
        async let phone: Void = {
            _ = try await call(SymmetricKey(size: .bits256))
            let p = try await call(key)
            let f = try await p.read(); XCTAssertEqual(f, Data("f1".utf8))
            try await p.receive(into: there, size: 100_000, from: 70_000, sum: true); try await p.stored()
        }()
        let met = await WifiPipe.meet("f1", door: door, hosts: [], port: 1, key: Data(count: 32), seconds: 5, wifiOnly: false)
        let me = try XCTUnwrap(met)
        try await me.send(from, size: 100_000, from: 70_000, sum: true)
        try await phone
        XCTAssertEqual(try Data(contentsOf: there), bytes)
    }

    func testNoWayAtAllEndsInTime() async {
        let none = await WifiPipe.meet("f1", door: nil, hosts: ["127.0.0.1"], port: 1, key: Data(count: 32), seconds: 1, headStart: 0, wifiOnly: false)
        XCTAssertNil(none)
    }
}
