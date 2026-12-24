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
