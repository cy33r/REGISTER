import XCTest
@testable import TetherCore

final class RegisterExtrasTests: XCTestCase {
    func testAdvertsAreFiltered() {
        for (body, from) in [
            ("جشنواره تابستانه! ۵۰٪ تخفیف روی همه محصولات\nلغو۱۱", "10008000"),
            ("کلینیک زیبایی رز، لیزر با قیمت استثنایی\nلغو 11", "+985000123"),
            ("وام فوری بدون ضامن، فقط امروز! کلیک کنید: vam.ir", "3000123456"),
            ("Special offer: 30% discount, shop now www.example.com", "SHOP"),
            ("با کد تخفیف 12345 خرید کنید، ۲۰ درصد ارزان تر", "20001234"),
        ] { XCTAssertEqual(SpamFilter.judge(body: body, sender: from), .advert, body) }
    }

    func testCodesBanksAndParcelsAreNeverFiltered() {
        for (body, from) in [
            ("دیجی کالا\nکد: 48291\nلغو11", "20001234"),
            ("کد ورود شما: ۴۸۲۹۱۵ لغو۱۱", "10008000"),
            ("بانک ملت\nبرداشت 1,500,000\nمانده: 2,300,000", "BANKMELLAT"),
            ("مرسوله شما تحویل پیک شد. لغو11", "10001"),
            ("نوبت شما در کلینیک فردا ساعت ۱۰ است. لغو 11", "5000123"),
            ("رمز پویا: 739142 تخفیف", "98200088"),
        ] { XCTAssertEqual(SpamFilter.judge(body: body, sender: from), .kept, body) }
    }

    func testOrdinaryTextsStay() {
        XCTAssertEqual(SpamFilter.judge(body: "سلام خوبی؟ فردا میای؟", sender: "+989121234567"), .normal)
        XCTAssertEqual(SpamFilter.judge(body: "این مغازه حراج گذاشته، تخفیف خوبیه", sender: "09121234567"), .normal)
        XCTAssertEqual(SpamFilter.judge(body: "جلسه لغو شد", sender: "10008000"), .normal)
        XCTAssertFalse(SpamFilter.isBulk("0912 123 4567"))
        XCTAssertTrue(SpamFilter.isBulk("10008000"))
        XCTAssertFalse(SpamFilter.isBulk("+44 7700 900123"))
    }

    func testPastedNumbers() {
        XCTAssertEqual(PastedNumber.find(in: " ۰۹۱۲ ۳۴۵ ۶۷ ۸۹ "), "09123456789")
        XCTAssertEqual(PastedNumber.find(in: "\u{202A}+98 912 345 6789\u{202C}"), "+989123456789")
        XCTAssertEqual(PastedNumber.find(in: "*140*1#"), "*140*1#")
        XCTAssertEqual(PastedNumber.find(in: "شماره دفتر: 021-12345678 داخلی"), "02112345678")
        XCTAssertNil(PastedNumber.find(in: "سلام"))
        XCTAssertNil(PastedNumber.find(in: "ساعت 10"))
    }

    func testTheTypedNumberIsEditedAtTheCursor() {
        var t = DialText("0912 345 6789")
        XCTAssertEqual(t.text, "09123456789")
        t.select(4, 4); t.insert("۷")
        XCTAssertEqual(t.text, "091273456789"); XCTAssertEqual(t.start, 5)
        t.deleteBack()
        XCTAssertEqual(t.text, "09123456789"); XCTAssertEqual(t.start, 4)
        t.select(0, 4); XCTAssertEqual(t.selected, "0912")
        t.insert("+98935"); XCTAssertEqual(t.text, "+989353456789")
        t.select(0, 0); t.deleteBack(); XCTAssertEqual(t.text, "+989353456789")
        t.select(2, 99); t.deleteBack(); XCTAssertEqual(t.text, "+9")
    }

    func testTheCursorFollowsTheGroupedNumber() {
        let shown = DialText.shown("09123456789", formatted: "0912 345 6789")
        XCTAssertEqual(shown, "0912 345 6789")
        XCTAssertEqual(DialText.plainOffset(in: shown, at: 5), 4)
        XCTAssertEqual(DialText.shownOffset(in: shown, of: 4), 4)
        XCTAssertEqual(DialText.shownOffset(in: shown, of: 5), 6)
        XCTAssertEqual(DialText.shownOffset(in: shown, of: 11), 13)
        for n in 0...11 { XCTAssertEqual(DialText.plainOffset(in: shown, at: DialText.shownOffset(in: shown, of: n)), n) }
        XCTAssertEqual(DialText.shown("00989123", formatted: "+98 9123"), "00989123")
    }

    func testContactsThatFitTheTypedNumber() {
        let list = [("A", "0912 345 6789"), ("B", "+98 935 000 1234"), ("C", "02112345678")].enumerated()
            .map { DialMatches.Entry(id: $0.offset, name: $0.element.0, number: $0.element.1) }
        XCTAssertEqual(DialMatches.find("0912", in: list).map(\.name), ["A"])
        XCTAssertEqual(DialMatches.find("+9893", in: list).map(\.name), ["B"])
        XCTAssertEqual(DialMatches.find("0935", in: list).map(\.name), ["B"])
        XCTAssertEqual(DialMatches.find("234", in: list).map(\.name), ["A", "B", "C"])
        XCTAssertEqual(DialMatches.find("0", in: list).count, 0)
        XCTAssertEqual(DialMatches.find("*100#", in: list).count, 0)
        XCTAssertEqual(DialMatches.find("09123456789", in: list).count, 0, "complete: its name stands under it")
    }

    func testEmergencyNumbers() {
        XCTAssertTrue(EmergencyNumber.matches("۱۱۰"))
        XCTAssertTrue(EmergencyNumber.matches("112"))
        XCTAssertFalse(EmergencyNumber.matches("118"))
        XCTAssertFalse(EmergencyNumber.matches("02110"))
    }

    func testACallAndroidRefusesToEndIsToldOnceAndNotAskedAgain() throws {
        var s = StillOpen()
        var r = s.note(cid: "a", stays: false, late: false)
        XCTAssertFalse(r.ask); XCTAssertFalse(r.tell)
        r = s.note(cid: "a", stays: true, late: true)
        XCTAssertFalse(r.ask); XCTAssertTrue(r.tell)
        r = s.note(cid: "a", stays: true, late: true)
        XCTAssertFalse(r.ask); XCTAssertFalse(r.tell)
        XCTAssertTrue(s.ended("a"))
        XCTAssertFalse(s.ended("a"))
        let c = try JSONDecoder().decode(CallInfo.self, from: Data(#"{"cid":"a","num":"1","state":"active","dir":"out","hold":false,"stays":true}"#.utf8))
        XCTAssertEqual(c.stays, true)
    }

    func testALostHangUpIsAskedAgainAFewTimes() {
        var s = StillOpen()
        let r = (1...5).map { _ in s.note(cid: "b", stays: false, late: true) }
        XCTAssertEqual(r.map(\.ask), [true, true, true, false, false])
        XCTAssertEqual(r.map(\.tell), [false, true, false, false, false])
    }

    func testSpamFilterIsQuickEnoughForAWholePhone() {
        let body = "مشتری گرامی، با ۵۰ درصد تخفیف خرید کنید و در قرعه کشی شرکت کنید: https://example.ir/a لغو11"
        let t = Date()
        for _ in 0..<500 { XCTAssertEqual(SpamFilter.judge(body: body, sender: "10008000"), .advert) }
        XCTAssertLessThan(Date().timeIntervalSince(t), 5, "500 conversations, debug build")
    }

    func testInternationalNumbers() {
        XCTAssertEqual(PhoneNumber.international("0912 345 6789"), "+989123456789")
        XCTAssertEqual(PhoneNumber.international("+44 7700 900123"), "+447700900123")
    }

    func testMixerAddsBothSidesAfterItsLead() {
        var m = CallMixer()
        m.pushFar([Int16](repeating: 100, count: 1600), rate: 16000)
        XCTAssertEqual(m.pull(160), [Int16](repeating: 0, count: 160), "waits for its lead")
        m.pushFar([Int16](repeating: 100, count: 3200), rate: 16000)
        m.pushNear([Int16](repeating: 20, count: 2400), rate: 8000)
        XCTAssertEqual(m.pull(1600), [Int16](repeating: 120, count: 1600))
        XCTAssertEqual(m.pull(4800).suffix(1600), [Int16](repeating: 0, count: 1600)[...], "ran dry: silence")
    }
}
