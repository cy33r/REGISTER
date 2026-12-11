import XCTest
import TetherCore
@testable import Tether

/// What the iPhone sends to the Android phone (protocol §5, C→P): each body exactly as PROTOCOL.md gives it, sent only
/// while linked where the app says so, and the answers (`re`) matched to the request.
@MainActor
final class AppModelSendTests: XCTestCase {
    var m: AppModel { AppModel.shared }
    private var sent: SentRecorder!

    override func setUp() async throws {
        await MainActor.run {
            AppModel.shared.resetForTests()
            sent = SentRecorder(AppModel.shared)
        }
    }

    override func tearDown() async throws {
        await MainActor.run { AppModel.shared.resetForTests() }
    }

    private var codecsJSON: String { "[" + CallAudio.supportedCodecs.map { "\"\($0)\"" }.joined(separator: ",") + "]" }

    // MARK: sync

    /// The link comes up: one sync from the last completed sync point, the newest call, the contacts version, the codecs,
    /// who this client is and its extensions.
    func testSyncOnLinkUp() {
        var s = Snapshot()
        s.sms = [sms(4, thread: 1), sms(6, thread: 1)]   // 6 came in live after the last completed sync
        s.smsSyncedUpTo = 4
        s.recents = [CallEntry(id: 9, num: "+10000000001", date: 1, dur: 0, type: 1), CallEntry(id: 3, num: "+10000000001", date: 0, dur: 0, type: 1)]
        s.contactsVersion = "v7"
        m.resetForTests(s)
        sent = SentRecorder(m)
        linkUp(m)
        XCTAssertEqual(sent.of(MsgType.sync).count, 1)
        let sync = sent.last(MsgType.sync)!
        XCTAssertFalse(sync.expectReply)
        sync.body(is: #"{"sms":4,"calls":9,"contacts":"v7","codecs":\#(codecsJSON),"client":{"kind":"iphone","name":"iPhone"},"caps":["x.tether.echo/1"]}"#)
        XCTAssertTrue(m.syncing)
    }

    /// A fresh pairing (nothing here yet) asks for everything.
    func testFirstSyncAsksForEverything() {
        linkUp(m)
        sent.last(MsgType.sync)!.body(is: #"{"sms":0,"calls":0,"contacts":"","codecs":\#(codecsJSON),"client":{"kind":"iphone","name":"iPhone"},"caps":["x.tether.echo/1"]}"#)
    }

    /// A refused delete asks for a full sync, so what the Android phone still has comes back.
    func testRefusedDeleteAsksForAFullSync() {
        feed(m, wire(MsgType.smsBatch, SmsBatchW(items: [sms(1, thread: 1)], more: false)))
        m.resetForTests(m.data)
        sent = SentRecorder(m)
        linkUp(m)
        sent.clear()
        feed(m, wire(MsgType.smsDeleted, SmsDeleted(ok: false, ids: [1], err: "busy")))
        let sync = sent.last(MsgType.sync)!
        XCTAssertEqual(sync.b["sms"] as? Int, 0)
        XCTAssertEqual(sync.b["calls"] as? Int, 0)
        XCTAssertEqual(sync.b["contacts"] as? String, "")
        sent.clear()
        feed(m, wire(MsgType.callsDeleted, CallsDeleted(ok: false, ids: [2], err: "busy")))
        XCTAssertEqual(sent.last(MsgType.sync)?.b["calls"] as? Int, 0)
        XCTAssertTrue(m.lastError?.contains("busy") == true)
    }

    /// Not linked: nothing is sent and no sync is pretended.
    func testNoSyncWhileNotLinked() {
        m.requestSync()
        XCTAssertTrue(sent.all.isEmpty)
        XCTAssertFalse(m.syncing)
    }

    // MARK: sms.send → sms.result

    /// sms.send carries the trimmed text; "sent" then "delivered" mark the placeholder sent; a failure marks it Not
    /// Delivered and says why.
    func testSmsSendAndResult() {
        linkUp(m)
        m.sendSms(to: "+10000000003", body: "  on my way \n", sub: 2)
        let s1 = sent.last(MsgType.smsSend)!
        XCTAssertTrue(s1.expectReply)
        s1.body(is: #"{"to":"+10000000003","body":"on my way","sub":2}"#)
        XCTAssertEqual(m.data.sms.first?.box, 4, "sending")
        feed(m, wireJSON(MsgType.smsResult, #"{"ok":true,"state":"sent"}"#, re: s1.id))
        XCTAssertEqual(m.data.sms.first?.box, 2)
        feed(m, wireJSON(MsgType.smsResult, #"{"ok":true,"state":"delivered"}"#, re: s1.id))
        XCTAssertEqual(m.data.sms.first?.box, 2)
        XCTAssertNil(m.lastError)

        m.sendSms(to: "+10000000004", body: "second", sub: nil)
        let s2 = sent.last(MsgType.smsSend)!
        s2.body(is: #"{"to":"+10000000004","body":"second"}"#)
        feed(m, wireJSON(MsgType.smsResult, #"{"ok":false,"state":"failed","err":"no service"}"#, re: s2.id))
        XCTAssertEqual(m.data.sms.first { $0.body == "second" }?.box, 5, "Not Delivered")
        XCTAssertTrue(m.lastError?.contains("no service") == true)
    }

    /// An answer to a request this app did not make (or no `re`) changes no text.
    func testSmsResultForAnotherRequestIgnored() {
        linkUp(m)
        m.sendSms(to: "+10000000003", body: "hi", sub: nil)
        let id = sent.last(MsgType.smsSend)!.id
        feed(m, wireJSON(MsgType.smsResult, #"{"ok":false,"state":"failed","err":"x"}"#, re: id + 1000))
        feed(m, wireJSON(MsgType.smsResult, #"{"ok":false,"state":"failed","err":"x"}"#))
        XCTAssertEqual(m.data.sms.first?.box, 4)
        XCTAssertNil(m.lastError)
    }

    /// Empty or over-long texts never leave the iPhone.
    func testEmptyAndOverlongTextsNotSent() {
        linkUp(m)
        m.sendSms(to: "+10000000003", body: "  \n ", sub: nil)
        m.sendSms(to: "+10000000003", body: String(repeating: "a", count: 12_001), sub: nil)
        XCTAssertTrue(sent.of(MsgType.smsSend).isEmpty)
        XCTAssertTrue(m.data.sms.isEmpty)
        XCTAssertNotNil(m.lastError)
    }

    /// A text written while out of reach is sent once the link is back, and its answer reaches the placeholder.
    func testOutboxSentOnLinkUp() {
        m.sendSms(to: "+10000000003", body: "later", sub: 3)
        XCTAssertTrue(sent.of(MsgType.smsSend).isEmpty)
        XCTAssertEqual(m.data.outbox?.count, 1)
        linkUp(m)
        let s = sent.last(MsgType.smsSend)!
        s.body(is: #"{"to":"+10000000003","body":"later","sub":3}"#)
        XCTAssertNil(m.data.outbox)
        XCTAssertEqual(sent.types.firstIndex(of: MsgType.sync).map { $0 < sent.types.firstIndex(of: MsgType.smsSend)! }, true, "sync first")
        feed(m, wireJSON(MsgType.smsResult, #"{"ok":true,"state":"sent"}"#, re: s.id))
        XCTAssertEqual(m.data.sms.first?.box, 2)
    }

    // MARK: sms.read, sms.delete, calls.delete, lists.set

    /// Opening a conversation sends sms.read up to its newest id; read while out of reach, it goes with the next link.
    func testMarkReadSendsSmsRead() {
        feed(m, wire(MsgType.smsBatch, SmsBatchW(items: [sms(1, thread: 1), sms(2, thread: 1), sms(3, thread: 2)], more: false)))
        m.markRead(thread: 2)   // not linked
        XCTAssertTrue(sent.of(MsgType.smsRead).isEmpty)
        linkUp(m)
        XCTAssertTrue(sent.of(MsgType.smsRead).contains { $0.b["thread"] as? Int == 2 && $0.b["upTo"] as? Int == 3 })
        sent.clear()
        m.markRead(thread: 1)
        XCTAssertEqual(sent.of(MsgType.smsRead).count, 1)
        sent.last(MsgType.smsRead)!.body(is: #"{"thread":1,"upTo":2,"ids":[1,2]}"#)
        m.markRead(thread: 1)
        XCTAssertEqual(sent.of(MsgType.smsRead).count, 1, "already read: nothing new to say")
    }

    /// REGISTER: a bulk text's Android thread is one conversation per person; reading, deleting and replying touch that
    /// person only (2026-12-11: a reply meant for one person went to another).
    func testSharedThreadIsOneConversationPerPerson() {
        linkUp(m)
        feed(m, wire(MsgType.smsBatch, SmsBatchW(items: [sms(1, thread: 50, addr: "+10000000001"), sms(2, thread: 50, addr: "+10000000002"),
                                                         sms(3, thread: 50, addr: "+10000000001", incoming: false, read: true)], more: false)))
        XCTAssertEqual(m.conversations.count, 2)
        let one = m.thread(for: "+10000000001")!, two = m.thread(for: "+10000000002")!
        XCTAssertNotEqual(one, two)
        XCTAssertEqual(Set(m.messages(thread: one).map(\.addr)), ["+10000000001"])
        XCTAssertEqual(m.messages(thread: two).map(\.addr), ["+10000000002"])
        sent.clear()
        m.markRead(thread: two)
        sent.last(MsgType.smsRead)!.body(is: #"{"thread":50,"upTo":2,"ids":[2]}"#)
        XCTAssertEqual(m.unreadTotal, 1, "the other person's text stays unread")
        m.deleteConversation(one)
        sent.last(MsgType.smsDelete)!.body(is: #"{"ids":[1,3]}"#)
        XCTAssertEqual(m.data.sms.map(\.id), [2])
        XCTAssertEqual(m.conversations.map(\.thread), [50], "one person left: the Android thread again")
    }

    /// sms.delete by ids or by conversation; a conversation only on this iPhone (texts still waiting) needs no message.
    func testSmsDeleteBodies() {
        feed(m, wire(MsgType.smsBatch, SmsBatchW(items: [sms(1, thread: 1), sms(2, thread: 1), sms(3, thread: 2)], more: false)))
        linkUp(m)
        m.deleteMessages([1, -5])
        let byIds = sent.last(MsgType.smsDelete)!
        XCTAssertTrue(byIds.expectReply)
        byIds.body(is: #"{"ids":[1]}"#)
        m.deleteConversation(2)
        sent.last(MsgType.smsDelete)!.body(is: #"{"thread":2}"#)
        XCTAssertEqual(m.data.sms.map(\.id), [2], "removed here at once")
        m.sendSms(to: "+10000000007", body: "pending", sub: nil)
        let local = m.data.sms.first { $0.id < 0 }!.thread
        sent.clear()
        m.deleteConversation(local)
        XCTAssertTrue(sent.of(MsgType.smsDelete).isEmpty)
        XCTAssertFalse(m.data.sms.contains { $0.thread == local })
    }

    func testCallsDeleteBodies() {
        feed(m, wire(MsgType.callsBatch, CallsBatchW(items: (1...3).map { CallEntry(id: $0, num: "+10000000001", date: $0, dur: 0, type: 1) }, more: false)))
        linkUp(m)
        m.deleteRecents([2])
        sent.last(MsgType.callsDelete)!.body(is: #"{"ids":[2]}"#)
        XCTAssertEqual(m.data.recents.map(\.id), [3, 1])
        m.clearRecents()
        sent.last(MsgType.callsDelete)!.body(is: #"{"all":true}"#)
        XCTAssertTrue(m.data.recents.isEmpty)
        m.deleteRecents([])
        XCTAssertEqual(sent.of(MsgType.callsDelete).count, 2, "an empty selection sends nothing")
    }

    /// Recents can only be deleted on the Android phone: not linked, nothing goes and nothing is removed here.
    func testCallsDeleteNeedsTheLink() {
        feed(m, wire(MsgType.callsBatch, CallsBatchW(items: [CallEntry(id: 1, num: "+10000000001", date: 1, dur: 0, type: 1)], more: false)))
        m.deleteRecents([1]); m.clearRecents()
        XCTAssertTrue(sent.all.isEmpty)
        XCTAssertEqual(m.data.recents.count, 1)
        XCTAssertNotNil(m.lastError)
    }

    /// lists.set for block (by number) and mute (by conversation); shown here at once.
    func testListsSetBodies() {
        linkUp(m)
        m.setBlocked("+10000000009", true)
        sent.last(MsgType.listsSet)!.body(is: #"{"what":"block","num":"+10000000009","on":true}"#)
        XCTAssertTrue(m.isBlocked("+1 000 000 0009"))
        m.setBlocked("+10000000009", false)
        sent.last(MsgType.listsSet)!.body(is: #"{"what":"block","num":"+10000000009","on":false}"#)
        XCTAssertFalse(m.isBlocked("+10000000009"))
        m.setMuted(4, true)
        sent.last(MsgType.listsSet)!.body(is: #"{"what":"mute","thread":4,"on":true}"#)
        XCTAssertTrue(m.isMuted(4))
        XCTAssertTrue(sent.of(MsgType.listsSet).allSatisfy(\.expectReply))
    }

    func testListsSetNeedsTheLink() {
        m.setBlocked("+10000000009", true); m.setMuted(4, true)
        XCTAssertTrue(sent.all.isEmpty)
        XCTAssertFalse(m.isBlocked("+10000000009"))
        XCTAssertFalse(m.isMuted(4))
    }

    // MARK: contacts

    func testContactAddUpdateStarBodies() {
        feed(m, wireJSON(MsgType.contactsBatch, #"{"items":[{"id":3,"name":"Old Name","phones":[{"n":"+10000000001","type":"mobile"}],"emails":[],"starred":false}],"more":false,"version":"v1","full":true}"#))
        linkUp(m)
        m.addContact(name: "New Test", phones: [Phone(n: "+10000000002", type: "work", label: "Desk")], emails: ["new@example.com"])
        let add = sent.last(MsgType.contactAdd)!
        XCTAssertTrue(add.expectReply)
        add.body(is: #"{"name":"New Test","phones":[{"n":"+10000000002","type":"work","label":"Desk"}],"emails":["new@example.com"]}"#)

        m.updateContact(id: 3, name: "New Name", phones: [Phone(n: "+10000000001")], emails: [])
        sent.last(MsgType.contactUpdate)!.body(is: #"{"id":3,"name":"New Name","phones":[{"n":"+10000000001","type":"mobile"}],"emails":[]}"#)
        XCTAssertEqual(m.name(for: "+10000000001"), "New Name", "shown at once")

        m.setStarred(3, true)
        sent.last(MsgType.contactStar)!.body(is: #"{"id":3,"on":true}"#)
        XCTAssertEqual(m.favourites.map(\.id), [3])
    }

    /// contact.result: a refusal is shown; either way the contacts are fetched again so both sides agree.
    func testContactResult() {
        linkUp(m)
        sent.clear()
        feed(m, wireJSON(MsgType.contactResult, #"{"ok":true,"id":12}"#, re: 5))
        XCTAssertEqual(sent.of(MsgType.sync).count, 1)
        XCTAssertNil(m.lastError)
        feed(m, wireJSON(MsgType.contactResult, #"{"ok":false,"err":"read-only account"}"#, re: 6))
        XCTAssertEqual(sent.of(MsgType.sync).count, 2)
        XCTAssertTrue(m.lastError?.contains("read-only account") == true)
    }

    /// Import from iPhone: one contact.add at a time, the next only after the answer to the one in flight; at the end
    /// one sync.
    func testContactImportRunOverTheLink() {
        linkUp(m)
        sent.clear()
        m.importContacts([ImportContact(id: "a", name: "Test A", phones: [Phone(n: "+10000000001")], emails: []),
                          ImportContact(id: "b", name: "Test B", phones: [Phone(n: "+10000000002")], emails: [])])
        XCTAssertEqual(sent.of(MsgType.contactAdd).count, 1)
        let first = sent.last(MsgType.contactAdd)!
        XCTAssertEqual(first.b["name"] as? String, "Test A")
        feed(m, wireJSON(MsgType.contactResult, #"{"ok":true,"id":1}"#, re: first.id))
        let second = sent.last(MsgType.contactAdd)!
        XCTAssertEqual(second.b["name"] as? String, "Test B")
        XCTAssertTrue(sent.of(MsgType.sync).isEmpty, "no sync in the middle of the import")
        feed(m, wireJSON(MsgType.contactResult, #"{"ok":false,"err":"x"}"#, re: second.id))
        XCTAssertEqual(sent.of(MsgType.sync).count, 1)
        XCTAssertEqual(m.contactImport?.finished, true)
        XCTAssertEqual(m.contactImport?.imported, 1)
        XCTAssertEqual(m.contactImport?.unsaved, 1)
    }

    // MARK: net.get / net.set

    func testNetBodiesAndPending() {
        linkUp(m)
        m.refreshNet()
        let get = sent.last(MsgType.netGet)!
        XCTAssertTrue(get.expectReply)
        get.body(is: "{}")
        m.setNet("hotspot", on: true)
        sent.last(MsgType.netSet)!.body(is: #"{"what":"hotspot","on":true}"#)
        XCTAssertEqual(m.netPending, "hotspot")
        // A state pushed because another client flipped something does not clear our pending switch.
        feed(m, wire(MsgType.netState, NetState(data: true, hotspot: false, bt: false)))
        XCTAssertEqual(m.netPending, "hotspot")
        feed(m, wire(MsgType.netState, NetState(data: true, hotspot: true, bt: false), re: sent.last(MsgType.netSet)!.id))
        XCTAssertNil(m.netPending)
        XCTAssertEqual(m.net?.hotspot, true)

        m.setDataSim(2)
        sent.last(MsgType.netSet)!.body(is: #"{"what":"dataSub","on":true,"sub":2}"#)
        XCTAssertEqual(m.netPending, "dataSub")
        m.setNetworkMode(slot: 1, "4G")
        sent.last(MsgType.netSet)!.body(is: #"{"what":"rat","on":true,"slot":1,"mode":"4G"}"#)
        XCTAssertEqual(m.netPending, "rat1")
        m.setNet("airplane", on: false)
        sent.last(MsgType.netSet)!.body(is: #"{"what":"airplane","on":false}"#)
        XCTAssertTrue(sent.of(MsgType.netSet).allSatisfy(\.expectReply))
    }

    func testNetNeedsTheLink() {
        m.refreshNet(); m.setNet("data", on: true); m.setDataSim(2); m.setNetworkMode(slot: 0, "5G")
        XCTAssertTrue(sent.all.isEmpty)
        XCTAssertNil(m.netPending)
    }

    // MARK: phone tools

    /// ussd.send with the trimmed code and SIM; one at a time; an invalid code is refused here.
    func testUssdSend() {
        linkUp(m)
        m.sendUssd(" *123# ", sub: 3)
        let u = sent.last(MsgType.ussdSend)!
        XCTAssertTrue(u.expectReply)
        u.body(is: #"{"code":"*123#","sub":3}"#)
        XCTAssertTrue(m.ussdPending)
        m.sendUssd("*124#", sub: nil)
        XCTAssertEqual(sent.of(MsgType.ussdSend).count, 1, "one code at a time")
        feed(m, wireJSON(MsgType.ussdResult, #"{"ok":true,"text":"1 Balance\n2 Packages","session":true}"#, re: u.id))
        XCTAssertFalse(m.ussdPending)
        XCTAssertEqual(m.ussdResult?.session, true)
        XCTAssertEqual(m.ussdResult?.text, "1 Balance\n2 Packages")
        m.sendUssd("123", sub: nil)
        XCTAssertEqual(sent.of(MsgType.ussdSend).count, 1, "not a carrier code: never sent")
        XCTAssertEqual(m.ussdResult?.ok, false)
        XCTAssertNotNil(m.ussdResult?.err)
        m.sendUssd("*125#", sub: nil)
        sent.last(MsgType.ussdSend)!.body(is: #"{"code":"*125#"}"#)
    }

    /// The carrier's menu (owner, 2026-12-01: *100# showed no options): the code, the menu, a reply into it, the
    /// answer; Cancel / closing the sheet closes an open menu on the Android phone, never a finished one.
    func testUssdMenuConversation() {
        linkUp(m)
        m.startUssd("*100#", sub: 2)
        XCTAssertTrue(m.showUssd)
        let u = sent.last(MsgType.ussdSend)!
        u.body(is: #"{"code":"*100#","sub":2}"#)
        feed(m, wireJSON(MsgType.ussdResult, #"{"ok":true,"text":"1 Balance\n2 Packages","session":true}"#, re: u.id))
        XCTAssertTrue(m.ussdSessionOpen)
        XCTAssertEqual(m.ussdLines.map(\.fromMe), [true, false])
        XCTAssertEqual(m.ussdLines.last?.text, "1 Balance\n2 Packages")
        m.replyUssd("abc")
        XCTAssertTrue(sent.of(MsgType.ussdReply).isEmpty, "not a menu choice: never sent")
        m.replyUssd(" 1 ")
        let r = sent.last(MsgType.ussdReply)!
        XCTAssertTrue(r.expectReply)
        r.body(is: #"{"text":"1"}"#)
        XCTAssertTrue(m.ussdPending)
        m.replyUssd("2")
        XCTAssertEqual(sent.of(MsgType.ussdReply).count, 1, "one reply at a time")
        feed(m, wireJSON(MsgType.ussdResult, #"{"ok":true,"text":"Balance 12.40"}"#, re: r.id))
        XCTAssertFalse(m.ussdSessionOpen, "the menu ended")
        XCTAssertEqual(m.ussdLines.map(\.text), ["*100#", "1 Balance\n2 Packages", "1", "Balance 12.40"])
        m.closeUssd()
        XCTAssertFalse(m.showUssd)
        XCTAssertTrue(sent.of(MsgType.ussdCancel).isEmpty, "a finished menu is not cancelled")
        // A menu left open: closing the sheet closes it on the Android phone.
        m.startUssd("*140#", sub: nil)
        XCTAssertEqual(m.ussdLines.map(\.text), ["*140#"], "a new code starts a new conversation")
        feed(m, wireJSON(MsgType.ussdResult, #"{"ok":true,"text":"1 Yes","session":true}"#, re: sent.last(MsgType.ussdSend)!.id))
        m.closeUssd()
        sent.last(MsgType.ussdCancel)!.body(is: "{}")
        XCTAssertFalse(m.ussdSessionOpen)
    }

    /// A refused code: the Android phone's reason is shown.
    func testUssdResultError() {
        feed(m, wireJSON(MsgType.ussdResult, #"{"ok":false,"err":"carrier refused"}"#))
        XCTAssertEqual(m.ussdResult?.ok, false)
        XCTAssertEqual(m.ussdResult?.err, "carrier refused")
        XCTAssertNil(m.ussdResult?.session)
    }

    func testPhoneFindAndRingerBodies() {
        linkUp(m)
        m.setFinding(true)
        sent.last(MsgType.phoneFind)!.body(is: #"{"on":true}"#)
        m.setFinding(false)
        sent.last(MsgType.phoneFind)!.body(is: #"{"on":false}"#)
        m.setRinger("vibrate")
        sent.last(MsgType.ringerSet)!.body(is: #"{"mode":"vibrate"}"#)
        XCTAssertTrue((sent.of(MsgType.phoneFind) + sent.of(MsgType.ringerSet)).allSatisfy(\.expectReply))
    }

    func testPhoneToolsNeedTheLink() {
        m.setFinding(true); m.setRinger("silent"); m.sendUssd("*123#", sub: nil)
        XCTAssertTrue(sent.all.isEmpty)
    }

    /// ringer.result with an error (no Do Not Disturb access for silent) keeps the mode and shows why.
    func testRingerResultError() {
        feed(m, wire(MsgType.status, status(tools: .init(ringer: true), ringer: "normal")))
        feed(m, wireJSON(MsgType.ringerResult, #"{"ok":false,"err":"Do Not Disturb access missing"}"#))
        XCTAssertEqual(m.status?.ringer, "normal")
        XCTAssertEqual(m.phoneToolError, "Do Not Disturb access missing")
    }

    // MARK: selftest, audio.set

    /// selftest {} asks for a fresh result (the old one is cleared); selftest.result fills it in.
    func testSelftestRequestAndResult() {
        feed(m, wireJSON(MsgType.selftestResult, #"{"methods":[{"name":"old","ok":false}]}"#))
        XCTAssertNotNil(m.selftest)
        m.runSelftest()
        XCTAssertNil(m.selftest)
        let st = sent.last(MsgType.selftest)!
        XCTAssertTrue(st.expectReply)
        st.body(is: "{}")
        feed(m, wireJSON(MsgType.selftestResult, #"{"methods":[{"name":"call-audio","ok":true,"note":"intercept","delayMs":40},{"name":"mic:call_redirect","ok":false,"note":"refused","verdict":"refused"}],"chosen":"intercept","silence":"full","micByTelecom":false,"redirect":{"call_redirect":"refused"}}"#, re: st.id))
        XCTAssertEqual(m.selftest?.methods.map(\.name), ["call-audio", "mic:call_redirect"])
        XCTAssertEqual(m.selftest?.methods.first?.note, "intercept")
        XCTAssertEqual(m.selftest?.chosen, "intercept")
    }

    /// audio.set: `mic` to builds that report helper.mic, `micMute` to older ones; shown at once.
    func testAudioSetBodies() {
        linkUp(m)
        feed(m, wireJSON(MsgType.status, #"{"device":"A","battery":10,"charging":false,"sims":[],"dialer":true,"helper":{"state":"running","up":true,"down":true,"micMute":false,"mic":"auto"},"wifi":true,"adbWifi":true}"#))
        m.setPhoneMic("mute")
        sent.last(MsgType.audioSet)!.body(is: #"{"mic":"mute"}"#)
        XCTAssertEqual(m.status?.helper.mic, "mute")
        XCTAssertEqual(m.status?.helper.micMute, true)
        feed(m, wireJSON(MsgType.status, #"{"device":"A","battery":10,"charging":false,"sims":[],"dialer":true,"helper":{"state":"running","up":true,"down":true,"micMute":false},"wifi":true,"adbWifi":true}"#))
        m.setPhoneMic("open")
        XCTAssertEqual(sent.of(MsgType.audioSet).count, 1, "a build without helper.mic gets no mic setting")
        m.setPhoneMicMute(true)
        sent.last(MsgType.audioSet)!.body(is: #"{"micMute":true}"#)
        XCTAssertEqual(m.status?.helper.micMute, true)
    }

    // MARK: unpair

    /// Unpairing forgets everything synced (the `unpair` message itself is sent by TetherLink inside the session).
    func testUnpairForgetsEverything() {
        feed(m, wire(MsgType.smsBatch, SmsBatchW(items: [sms(1, thread: 1)], more: false)))
        feed(m, wire(MsgType.callsBatch, CallsBatchW(items: [CallEntry(id: 1, num: "+10000000001", date: 1, dur: 0, type: 1)], more: false)))
        feed(m, wire(MsgType.status, status()))
        m.unpair()
        XCTAssertTrue(m.data.sms.isEmpty)
        XCTAssertTrue(m.data.recents.isEmpty)
        XCTAssertNil(m.status)
        XCTAssertTrue(m.conversations.isEmpty)
    }
}
