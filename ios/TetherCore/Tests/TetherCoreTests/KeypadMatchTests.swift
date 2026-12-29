import XCTest
@testable import TetherCore

/// The same examples as the Android client's KeypadMatchTest: both keypads must suggest the same contacts.
final class KeypadMatchTests: XCTestCase {
    func testKeysOfLatinAndPersianLetters() {
        XCTAssertEqual(KeypadMatch.key("s"), "7")
        XCTAssertEqual(KeypadMatch.key("S"), "7")
        XCTAssertEqual(KeypadMatch.key("é"), "3")
        XCTAssertEqual(KeypadMatch.key("ن"), "7")
        XCTAssertEqual(KeypadMatch.key("ي"), "7")      // Arabic yeh, as ی
        XCTAssertEqual(KeypadMatch.key("ك"), "8")      // Arabic kaf, as ک
        XCTAssertEqual(KeypadMatch.key("آ"), "3")
        XCTAssertEqual(KeypadMatch.key("پ"), "2")
        XCTAssertEqual(KeypadMatch.key("ژ"), "5")
        XCTAssertEqual(KeypadMatch.key("غ"), "9")
        XCTAssertEqual(KeypadMatch.key("۵"), "5")
        XCTAssertNil(KeypadMatch.key("-"))
    }

    func testNamesMatchFromTheStartOfAWord() {
        XCTAssertEqual(KeypadMatch.nameRange("72", in: "Sara Ahmadi"), 0..<2)
        XCTAssertEqual(KeypadMatch.nameRange("24", in: "Sara Ahmadi"), 5..<7)
        XCTAssertEqual(KeypadMatch.nameRange("72722", in: "Sara Ahmadi"), 0..<6, "runs on into the next word")
        XCTAssertNil(KeypadMatch.nameRange("27", in: "Sara Ahmadi"), "never from the middle of a word")
        XCTAssertNil(KeypadMatch.nameRange("7", in: "Sara"), "two keys at least")
        XCTAssertNil(KeypadMatch.nameRange("+7", in: "Sara"))
    }

    func testPersianNamesMatch() {
        XCTAssertEqual(KeypadMatch.nameRange("987", in: "علی"), 0..<3)
        XCTAssertEqual(KeypadMatch.nameRange("987", in: "علي"), 0..<3, "Arabic yeh in the contact")
        XCTAssertEqual(KeypadMatch.nameRange("543", in: "محمد رضا"), 5..<8)
        XCTAssertEqual(KeypadMatch.nameRange("77873", in: "نیک\u{200C}نام"), 0..<6, "a zero-width non-joiner is not a break")
    }

    private let contacts = [
        Contact(id: 1, name: "Sara Ahmadi", phones: [Phone(n: "+10000000001", type: "mobile")]),
        Contact(id: 2, name: "Ali Sarabi", phones: [Phone(n: "+10000000002", type: "mobile")]),
        Contact(id: 3, name: "علی", phones: [Phone(n: "+10000000003", type: "mobile")]),
        Contact(id: 4, name: "Sam", phones: []),
        Contact(id: 5, name: "Bob", phones: [Phone(n: "+10000000005", type: "mobile"), Phone(n: "+10000007272", type: "work")]),
        Contact(id: 6, name: "Zed", phones: [Phone(n: "+10000000006", type: "mobile")], starred: true),
    ]

    func testSuggestionsRankNamesBeforeNumbers() {
        let s = KeypadMatch.suggestions("7272", contacts: contacts)
        XCTAssertEqual(s.map(\.contactId), [1, 2, 5])
        XCTAssertEqual(s.map(\.kind), [.name, .name, .number])
        XCTAssertEqual(s[0].number, "+10000000001")
        XCTAssertEqual(s[1].nameRange, 4..<8)
        XCTAssertEqual(s[2].number, "+10000007272", "the number that matched")
        XCTAssertNil(s[2].nameRange)
    }

    func testSuggestionsByNumberPutFavouritesFirst() {
        let s = KeypadMatch.suggestions("100", contacts: contacts)
        XCTAssertEqual(s.map(\.contactId), [6, 2, 5, 1, 3])
        XCTAssertEqual(s[2].number, "+10000000005")
    }

    func testSuggestionsForPersianAndTooFewKeys() {
        XCTAssertEqual(KeypadMatch.suggestions("987", contacts: contacts).map(\.contactId), [3])
        XCTAssertTrue(KeypadMatch.suggestions("2", contacts: contacts).isEmpty)
        XCTAssertTrue(KeypadMatch.suggestions("", contacts: contacts).isEmpty)
    }
}
