import SwiftUI
import TetherCore
import UIKit

// REGISTER 1.7: the iPhone's own look. System colours, circles and the system typeface, so the app stands next to Phone and
// Messages without a style of its own. (The Android phone keeps the teal look of 1.6: ui/Look.kt and colors.xml.)

enum Look {
    /// Behind grouped lists (Link and its pages), and their rows.
    static let bg = Color(.systemGroupedBackground)
    static let card = Color(.secondarySystemGroupedBackground)
    static let ink = Color(.label)
    static let muted = Color(.secondaryLabel)
    /// The keypad's keys, a received text.
    static let fill = Color(.systemGray5)
    static let accent = Color("AccentColor")
    static let onAccent = Color.white
    /// A sent SMS, a switch that is on, the call button: the iPhone's green.
    static let bubble = Color(.systemGreen)
    static let on = Color(.systemGreen)
    static let end = Color(.systemRed)
    static let missed = Color(.systemRed)
    /// Round controls on the call screen.
    static let key = Color.white.opacity(0.18)
    /// Under the white sign of iOS's paste button.
    static let paste = Color(.systemGray)

    /// Behind a contact's initials.
    static let avatar = LinearGradient(colors: [Color(red: 0.65, green: 0.68, blue: 0.75), Color(red: 0.50, green: 0.53, blue: 0.60)],
                                       startPoint: .top, endPoint: .bottom)

    /// Digits as the reader's language writes them (keys only; numbers themselves keep their own digits).
    static func digit(_ d: String) -> String {
        guard AppLang.isFa, let v = d.unicodeScalars.first?.value, d.count == 1, (48...57).contains(v) else { return d }
        return String(UnicodeScalar(v - 48 + 0x06F0)!)
    }

    /// The letters under a digit: the ones that spell a contact's name on the keypad (KeypadMatch).
    static func letters(_ d: String) -> String {
        let fa = ["2": "ب پ ت ث", "3": "ا", "4": "س ش ص ض", "5": "د ذ ر ز ژ", "6": "ج چ ح خ", "7": "ن و ه ی", "8": "ف ق ک گ ل م", "9": "ط ظ ع غ"]
        let en = ["2": "ABC", "3": "DEF", "4": "GHI", "5": "JKL", "6": "MNO", "7": "PQRS", "8": "TUV", "9": "WXYZ"]
        if d == "0" { return "+" }
        return (AppLang.isFa ? fa : en)[d] ?? " "
    }
}

extension View {
    /// The system's grouped ground, said once for every page of Link.
    func lookList() -> some View { scrollContentBackground(.hidden).background(Look.bg.ignoresSafeArea()) }
}

/// The face of a dial key: the digit with its letters under it, as on the iPhone's keypad.
struct KeyFace: View {
    let key: String
    var size: CGFloat = 36

    var body: some View {
        switch key {
        case "*": Image(systemName: "asterisk").font(.system(size: size * 0.72, weight: .regular))
        case "#": Image(systemName: "number").font(.system(size: size * 0.76, weight: .regular))
        default:
            VStack(spacing: 0) {
                Text(verbatim: Look.digit(key)).font(.system(size: size, weight: .regular))
                Text(verbatim: Look.letters(key)).font(.system(size: size * 0.29, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 7)
        }
    }
}
