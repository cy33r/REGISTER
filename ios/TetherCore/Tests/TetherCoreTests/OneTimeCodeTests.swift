import XCTest
@testable import TetherCore

final class OneTimeCodeTests: XCTestCase {
    func testPersianAndEnglishCodes() {
        XCTAssertEqual(OneTimeCode.extract(from: "کد ورود شما: ۴۸۲۹۱۵"), "482915")
        XCTAssertEqual(OneTimeCode.extract(from: "رمز یکبار مصرف 73914 \nبانک"), "73914")
        XCTAssertEqual(OneTimeCode.extract(from: "Your verification code is 482-915"), "482915")
        XCTAssertEqual(OneTimeCode.extract(from: "G-482915 is your Google verification code."), "482915")
        XCTAssertEqual(OneTimeCode.extract(from: "Code: 5521"), "5521")
    }

    func testNoCodeWithoutACueOrANumber() {
        XCTAssertNil(OneTimeCode.extract(from: "See you at 18:30, room 4021"))
        XCTAssertNil(OneTimeCode.extract(from: "کد تخفیف شما فعال شد"))
        XCTAssertNil(OneTimeCode.extract(from: "Call me on 09121234567 about the code"))
    }

    func testPrefersTheCodeOverAmountsAndDates() {
        XCTAssertEqual(OneTimeCode.extract(from: "مبلغ 250,000 ریال در 1403/09/20. رمز پویا: 618204"), "618204")
        XCTAssertEqual(OneTimeCode.extract(from: "1404 کد تایید 3381"), "3381")
    }
}
