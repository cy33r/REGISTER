import XCTest
@testable import TetherCore

/// The iPhone's sender and receiver joined to each other, as the two phones are; the same cases as the Kotlin test.
final class ShareExtensionTests: XCTestCase {
    final class Port: ExtensionPort {
        let transport = "memory"; var inCall = false; var lose = 0
        var out: (Data) -> Void = { _ in }
        private var next = 10
        func send(_ type: String, _ body: any Encodable, expectReply: Bool, re: Int?) -> Int? {
            let id = expectReply ? { next += 1; return next }() : nil
            if lose > 0 { lose -= 1; return id ?? 0 }
            out(try! Control.encode(type, body, id: id, re: re))
            return id ?? 0
        }
    }

    private var now: TimeInterval = 1
    private var wire: [() -> Void] = []
    private lazy var a = ShareExtension(clock: { [unowned self] in now })
    private lazy var b = ShareExtension(clock: { [unowned self] in now })
    private lazy var ra = ExtensionRegistry(clock: { [unowned self] in now })
    private lazy var rb = ExtensionRegistry(clock: { [unowned self] in now })
    private let pa = Port(), pb = Port()
    private var got: [(ShareExtension.Offer, Data)] = []
    private var sent = 0, error: String?
    private let bytes = Data((0..<50_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    private lazy var offer = ShareExtension.Offer(f: "f1", name: "photo.jpg", size: bytes.count, kind: "file")

    private func join() throws {
        try ra.register(a); try rb.register(b); ra.start(); rb.start()
        func route(_ r: ExtensionRegistry) -> (Data) -> Void { { [unowned self] d in wire.append { _ = r.route(try! Control.header(d), d) } } }
        pa.out = route(rb); pb.out = route(ra)
        b.onFile = { [unowned self] o, d in got.append((o, d)) }
        a.progress = { [unowned self] _, n, e in sent = n; error = e }
        ra.linkUp(pa); rb.linkUp(pb)
        ra.peerCaps(["x.register.share/1"]); rb.peerCaps(["x.register.share/1"])
    }
    private func pass() { var n = 0; while !wire.isEmpty, n < 5000 { n += 1; now += 0.06; wire.removeFirst()() } }

    func testAFileArrivesWhole() throws {
        try join(); a.send(offer, bytes); pass()
        XCTAssertEqual(got.count, 1); XCTAssertEqual(got.first?.1, bytes); XCTAssertEqual(sent, bytes.count); XCTAssertFalse(a.busy)
    }

    func testLostPartsAreSentAgain() throws {
        try join(); a.send(offer, bytes)
        for _ in 0..<3 where !wire.isEmpty { now += 0.06; wire.removeFirst()() }
        pa.lose = 2; pass()
        for _ in 0..<4 { now += ShareExtension.stall + 1; a.tick(); pass() }
        XCTAssertEqual(got.first?.1, bytes)
    }

    func testAFileGoesOnAfterTheLinkDropped() throws {
        try join(); a.send(offer, bytes)
        for _ in 0..<8 where !wire.isEmpty { now += 0.06; wire.removeFirst()() }
        ra.linkDown(); rb.linkDown(); wire = []
        let before = sent
        XCTAssertGreaterThan(before, 0); XCTAssertLessThan(before, bytes.count)
        var least = Int.max
        a.progress = { [unowned self] _, n, e in sent = n; error = e; least = min(least, n) }
        ra.linkUp(pa); rb.linkUp(pb)
        ra.peerCaps(["x.register.share/1"]); rb.peerCaps(["x.register.share/1"])
        pass()
        XCTAssertGreaterThanOrEqual(least, before); XCTAssertEqual(got.count, 1); XCTAssertEqual(got.first?.1, bytes)
    }

    func testARefusedFileSaysWhy() throws {
        try join(); b.accepts = { _ in "full" }; a.send(offer, bytes); pass()
        XCTAssertEqual(error, "full"); XCTAssertFalse(a.busy); XCTAssertTrue(got.isEmpty)
    }

    func testAWifiQuestionIsAnsweredOrGivenUp() throws {
        var heard: ShareExtension.Wifi?, gone = false
        try join(); a.askWifi(.init(f: "f1", dir: "up")) { heard = $0 }; pass()
        XCTAssertEqual(heard?.ok, false); XCTAssertEqual(heard?.f, "f1")
        a.askWifi(.init(f: "f2")) { gone = $0 == nil }; ra.linkDown()
        XCTAssertTrue(gone)
    }

    func testNothingGoesOutDuringACall() throws {
        try join(); pa.inCall = true; a.send(offer, bytes); pass()
        XCTAssertTrue(got.isEmpty)
        pa.inCall = false; a.tick(); pass()
        XCTAssertEqual(got.count, 1)
    }

    func testVoicemailSoundHasAPlayableHeader() {
        let w = PhoneSound.wav(Data(repeating: 0xFF, count: 801))
        XCTAssertEqual(String(decoding: w.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(w.count, 58 + 802)
        XCTAssertEqual(Int(w[4]) | Int(w[5]) << 8, w.count - 8)
    }
}
