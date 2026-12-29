import SwiftUI
import UIKit

/// REGISTER 1.7: the iPhone's own typeface everywhere (San Francisco, and its Persian letters), in the system text
/// styles, so every screen reads like the iPhone's own apps and follows Settings › Text Size.
extension Font {
    static func v(_ style: Font.TextStyle) -> Font { .system(style) }
}

/// REGISTER: numbers and dates as a Persian reader expects them: Persian digits and the Persian (Solar Hijri) calendar.
/// Phone numbers, codes and the version are plain strings and are not touched.
enum Fa {
    static var locale: Locale { AppLang.current.locale }
    static var calendar: Calendar { AppLang.isFa ? persian : gregorian }
    private static let persian: Calendar = { var c = Calendar(identifier: .persian); c.locale = AppLang.fa.locale; return c }()
    private static let gregorian: Calendar = { var c = Calendar(identifier: .gregorian); c.locale = AppLang.en.locale; return c }()

    /// Like `Date.formatted(date:time:)`, in Persian.
    static func style(date: Date.FormatStyle.DateStyle? = nil, time: Date.FormatStyle.TimeStyle? = nil) -> Date.FormatStyle {
        Date.FormatStyle(date: date, time: time, locale: locale, calendar: calendar)
    }

    /// Like `.dateTime`, in Persian: add the fields (`.day().month(.abbreviated)`).
    static var dateTime: Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar) }

    /// A call or recording duration (`m:ss`) in Persian digits.
    static func duration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond).locale(locale))
    }

    static func percent(_ n: Int) -> String { number(n) + (AppLang.isFa ? "٪" : "%") }

    /// A number or code inside a Persian sentence keeps its own order ("+98 912…", "*21#").
    static func ltr(_ s: String) -> String { AppLang.isFa ? "\u{2066}\(s)\u{2069}" : s }

    /// An integer in Persian digits.
    static func number(_ n: Int) -> String { n.formatted(.number.locale(locale)) }
}
