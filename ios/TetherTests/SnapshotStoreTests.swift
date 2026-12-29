import XCTest
import TetherCore
@testable import Tether

final class SnapshotStoreTests: XCTestCase {
    /// A snapshot written by today's released app must decode in every later build (the owner's synced data).
    func testDecodesReleasedFormatFixture() throws {
        let d = try Data(contentsOf: fixtureURL("snapshot-v1.json"))
        let s = try JSONDecoder().decode(Snapshot.self, from: d)
        XCTAssertEqual(s.sms.count, 4)
        XCTAssertEqual(s.sms[0], Sms(id: 101, thread: 7, addr: "+10000000001", body: "Test text one", date: 1763800000000, box: 1, read: false, sub: 3))
        XCTAssertNil(s.sms[2].sub)
        XCTAssertEqual(s.contacts.map(\.name), ["Test Person", "Other Person"])
        XCTAssertEqual(s.contacts[1].phones[0].label, "Desk")
        XCTAssertEqual(s.contacts[1].photo, "AAAA")
        XCTAssertTrue(s.contacts[0].starred)
        XCTAssertEqual(s.recents.map(\.id), [201, 200])
        XCTAssertNil(s.recents[1].name)
        XCTAssertEqual(s.contactsVersion, "v-test-1")
        XCTAssertEqual(s.readUpTo, [7: 101, 8: 103])
        XCTAssertEqual(s.drafts, ["000000002": "draft text"])
        XCTAssertEqual(s.threadSim, ["000000001": 2])
        XCTAssertEqual(s.lastStatus?.sims.count, 2)
        XCTAssertEqual(s.lastStatus?.sims[0].country, "us")
        XCTAssertEqual(s.lastStatus?.tools?.ussd, true)
        XCTAssertEqual(s.lastStatus?.clients?.first?.isSelf, true)
        XCTAssertNil(s.firstCallChecks)
        XCTAssertEqual(s.lists?.blocked, ["+10000000009"])
        XCTAssertEqual(s.lists?.muted, [8])
        XCTAssertEqual(s.smsSyncedUpTo, 103)
        XCTAssertEqual(s.outbox?.first?.placeholder, -1763800180000)
        XCTAssertEqual(s.recentsSeenUpTo, 200)
    }

    /// Encoding and decoding gives back the same data (what the app writes it can read).
    func testRoundTrip() throws {
        let s = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fixtureURL("snapshot-v1.json")))
        let again = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(s))
        // (Not compared byte for byte: readUpTo's Int64 keys encode as a pair list in hash order.)
        XCTAssertEqual(again.contacts, s.contacts); XCTAssertEqual(again.recents, s.recents); XCTAssertEqual(again.lists, s.lists)
        XCTAssertEqual(again.drafts, s.drafts); XCTAssertEqual(again.threadSim, s.threadSim)
        XCTAssertEqual(again.outbox?.map(\.placeholder), s.outbox?.map(\.placeholder))
        XCTAssertEqual(again.smsSyncedUpTo, s.smsSyncedUpTo); XCTAssertEqual(again.recentsSeenUpTo, s.recentsSeenUpTo)
        XCTAssertEqual(again.sms, s.sms); XCTAssertEqual(again.readUpTo, s.readUpTo); XCTAssertEqual(again.lastStatus, s.lastStatus)
    }

    /// The oldest files have only the first fields; the optional ones added later must not be required.
    func testOldFileWithoutOptionalFields() throws {
        let old = #"{"sms":[],"contacts":[],"recents":[],"contactsVersion":"","readUpTo":[],"drafts":{},"threadSim":{}}"#
        let s = try JSONDecoder().decode(Snapshot.self, from: Data(old.utf8))
        XCTAssertNil(s.lists); XCTAssertNil(s.smsSyncedUpTo); XCTAssertNil(s.outbox); XCTAssertNil(s.recentsSeenUpTo); XCTAssertNil(s.lastStatus); XCTAssertNil(s.textSim)
    }

    /// A file from a newer build (unknown keys) still opens in an older one.
    func testUnknownFieldsIgnored() throws {
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL("snapshot-v1.json"))) as! [String: Any]
        obj["somethingNew"] = ["x": 1]
        var sms0 = (obj["sms"] as! [[String: Any]])[0]; sms0["future"] = true
        obj["sms"] = [sms0]
        let s = try JSONDecoder().decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(s.sms.count, 1)
    }

    /// saveNow writes to disk before returning and load reads it back.
    func testStoreSaveNowAndLoad() throws {
        let url = tempDir().appendingPathComponent("tether-data.json")
        let store = SnapshotStore(url: url)
        var s = Snapshot(); s.sms = [sms(5, thread: 1)]; s.recentsSeenUpTo = 9
        store.saveNow(s)
        let back = SnapshotStore(url: url).load()
        XCTAssertEqual(back.sms, s.sms); XCTAssertEqual(back.recentsSeenUpTo, 9)
    }

    /// Every field the app saves, written by the store and read back by a new store (an app relaunch). A field added to
    /// Snapshot without being added here fails the first check.
    func testFullSnapshotSaveAndLoad() throws {
        XCTAssertEqual(Mirror(reflecting: Snapshot()).children.compactMap(\.label).sorted(),
                       ["contacts", "contactsVersion", "drafts", "firstCallChecks", "lastStatus", "lists", "outbox", "pendingRead", "pendingUnread", "readUpTo",
                        "recents", "recentsSeenUpTo", "sms", "smsSyncedUpTo", "textSim", "threadSim"], "a new saved field: add it to this test")
        var s = Snapshot()
        s.sms = [sms(5, thread: 1, read: true, date: 1_763_800_000_000, body: "Hi *there* 123456", sub: 3),
                 sms(6, thread: 2, incoming: false, read: true, date: 1_763_800_060_000, body: "سلام", sub: nil),
                 Sms(id: -1_763_800_120_000, thread: -4, addr: "+10000000004", body: "sending", date: 1_763_800_120_000, box: 4, read: true, sub: 2)]
        s.contacts = [Contact(id: 11, name: "Test Person", phones: [Phone(n: "+10000000001", type: "custom", label: "Satellite"), Phone(n: "+10000000002")],
                              emails: ["test@example.com"], photo: "AAAA", starred: true)]
        s.recents = [CallEntry(id: 201, num: "+10000000001", name: "Test Person", date: 1_763_800_000_000, dur: 61, type: 3, sub: 2)]
        s.contactsVersion = "v-9"
        s.firstCallChecks = 5
        s.readUpTo = [1: 5, 2: 6]
        s.drafts = ["0000000003": "draft"]
        s.threadSim = ["0000000001": 3]
        s.textSim = ["0000000001": 2]
        s.lastStatus = StatusBody(device: "Test Android", battery: 50, charging: true,
                                  sims: [SimInfo(slot: 0, sub: 3, name: "Line A", carrier: "C", signal: 4, net: "LTE", service: "in", roaming: false, country: "us")],
                                  defaultSub: 3, dialer: true,
                                  helper: HelperInfo(state: "running", method: "intercept", up: true, down: true, mic: "auto", audio: "full"),
                                  wifi: true, adbWifi: true, clients: [ClientInfo(name: "iPhone", kind: "iphone", isSelf: true, audio: true)],
                                  tools: .init(ussd: true, find: true, ringer: true, schedule: true), ringer: "normal", dnd: true,
                                  caps: ["x.tether.echo/1"], ext: ["x.tether.echo": .object(["n": .number(1)])])
        s.lists = BlockLists(blocked: ["+10000000009"], muted: [2], system: true)
        s.smsSyncedUpTo = 6
        s.outbox = [OutboxItem(to: "+10000000004", body: "sending", sub: 2, placeholder: -1_763_800_120_000)]
        s.recentsSeenUpTo = 201

        let url = tempDir().appendingPathComponent("tether-data.json")
        SnapshotStore(url: url).saveNow(s)
        let b = SnapshotStore(url: url).load()
        XCTAssertEqual(b.sms, s.sms)
        XCTAssertEqual(b.contacts, s.contacts)
        XCTAssertEqual(b.recents, s.recents)
        XCTAssertEqual(b.contactsVersion, "v-9")
        XCTAssertEqual(b.firstCallChecks, 5)
        XCTAssertEqual(b.readUpTo, s.readUpTo)
        XCTAssertEqual(b.drafts, s.drafts)
        XCTAssertEqual(b.threadSim, s.threadSim)
        XCTAssertEqual(b.textSim, s.textSim)
        XCTAssertEqual(b.lastStatus, s.lastStatus)
        XCTAssertEqual(b.lists, s.lists)
        XCTAssertEqual(b.smsSyncedUpTo, 6)
        XCTAssertEqual(b.outbox?.count, 1)
        XCTAssertEqual(b.outbox?.first?.to, "+10000000004"); XCTAssertEqual(b.outbox?.first?.body, "sending")
        XCTAssertEqual(b.outbox?.first?.sub, 2); XCTAssertEqual(b.outbox?.first?.placeholder, -1_763_800_120_000)
        XCTAssertEqual(b.recentsSeenUpTo, 201)
    }

    /// The first-call-sync marker (Int64.max, saved while a first sync is cut off) survives a relaunch.
    func testFirstSyncMarkerSurvivesRelaunch() {
        let url = tempDir().appendingPathComponent("tether-data.json")
        var s = Snapshot(); s.recentsSeenUpTo = Int64.max
        SnapshotStore(url: url).saveNow(s)
        XCTAssertEqual(SnapshotStore(url: url).load().recentsSeenUpTo, Int64.max)
    }

    /// A pending debounced save must not bring wiped data back (unpair / new pairing).
    func testWipeCancelsPendingSave() throws {
        let url = tempDir().appendingPathComponent("tether-data.json")
        let store = SnapshotStore(url: url)
        var s = Snapshot(); s.sms = [sms(5, thread: 1)]
        store.save(s)
        store.wipe()
        Thread.sleep(forTimeInterval: 1.3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(store.load().sms.isEmpty)
    }

    /// A missing file is a fresh install: an empty snapshot.
    func testMissingFileIsEmpty() {
        XCTAssertTrue(SnapshotStore(url: tempDir().appendingPathComponent("none.json")).load().sms.isEmpty)
    }

    /// A file that cannot be decoded loads as empty without crashing, and is kept aside, not overwritten by the
    /// next save (the data would otherwise be lost silently).
    func testCorruptFileIsKeptAside() throws {
        let dir = tempDir()
        let url = dir.appendingPathComponent("tether-data.json")
        try Data("{\"sms\": [ truncated".utf8).write(to: url)
        let store = SnapshotStore(url: url)
        XCTAssertTrue(store.load().sms.isEmpty)
        store.saveNow(Snapshot())
        let aside = dir.appendingPathComponent("tether-data.corrupt.json")
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "{\"sms\": [ truncated")
    }
}
