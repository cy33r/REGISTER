import XCTest
@testable import TetherCore

/// REGISTER: a bulk text's Android thread is one conversation per person on the iPhone (2026-12-11: a reply meant for
/// Hassan went to Reza, the newest address of the thread they shared).
final class SharedThreadsTests: XCTestCase {
    private func sms(_ id: Int64, _ thread: Int64, _ addr: String, box: Int = 2) -> Sms {
        Sms(id: id, thread: thread, addr: addr, body: "x", date: id, box: box, read: true)
    }

    func testVirtualRoundTrip() {
        for real: Int64 in [0, 1, 291, 2490, 999_999] {
            let v = SharedThreads.virtual(real: real, number: "+98 918 876 0469")
            XCTAssertTrue(SharedThreads.isVirtual(v))
            XCTAssertEqual(SharedThreads.real(v), real)
            XCTAssertEqual(v, SharedThreads.virtual(real: real, number: "09188760469"), "any notation, same conversation")
        }
        XCTAssertFalse(SharedThreads.isVirtual(2490)); XCTAssertEqual(SharedThreads.real(2490), 2490)
        XCTAssertFalse(SharedThreads.isVirtual(-123_456), "a local placeholder thread is not virtual")
        XCTAssertNotEqual(SharedThreads.virtual(real: 7, number: "09121111111"), SharedThreads.virtual(real: 7, number: "09122222222"))
    }

    func testSharedThreadSplitsByNumber() {
        let out = SharedThreads.split([sms(1, 50, "09121111111"), sms(2, 50, "+989122222222"), sms(3, 50, "0912 222 2222", box: 1),
                                       sms(4, 60, "09123333333")])
        XCTAssertEqual(out[0].thread, SharedThreads.virtual(real: 50, number: "09121111111"))
        XCTAssertEqual(out[1].thread, out[2].thread, "one person's texts stay together")
        XCTAssertNotEqual(out[0].thread, out[1].thread, "two people: two conversations")
        XCTAssertEqual(out[3].thread, 60, "a one-person thread keeps its Android id")
        XCTAssertEqual(SharedThreads.split(out), out, "splitting again changes nothing")
    }

    func testSplitJoinsBackWhenOnlyOneNumberIsLeft() {
        let split = SharedThreads.split([sms(1, 50, "09121111111"), sms(2, 50, "09122222222")])
        XCTAssertEqual(SharedThreads.split([split[1]]).map(\.thread), [50])
    }

    func testPlaceholdersAreLeftAlone() {
        let p = Sms(id: -5, thread: -4242, addr: "09121111111", body: "x", date: 5, box: 4, read: true)
        XCTAssertEqual(SharedThreads.split([p, sms(1, 50, "09122222222")])[0].thread, -4242)
    }
}
