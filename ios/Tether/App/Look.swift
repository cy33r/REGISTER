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
    static let avatar = LinearGradient(colors: [Color(red: 0.34, green: 0.33, blue: 0.44), Color(red: 0.24, green: 0.21, blue: 0.36)],
                                       startPoint: .top, endPoint: .bottom)

    /// The letters under a digit, as on the iPhone's keypad in every language. (Persian names are found by the keys their
    /// letters stand on as well: KeypadMatch.)
    static func letters(_ d: String) -> String {
        ["2": "ABC", "3": "DEF", "4": "GHI", "5": "JKL", "6": "MNO", "7": "PQRS", "8": "TUV", "9": "WXYZ", "0": "+"][d] ?? " "
    }
}

extension View {
    /// The system's grouped ground, said once for every page of Link.
    func lookList() -> some View { scrollContentBackground(.hidden).background(Look.bg.ignoresSafeArea()).edgeBack() }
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
                Text(verbatim: key).font(.system(size: size, weight: .regular))
                Text(verbatim: Look.letters(key)).font(.system(size: size * 0.29, weight: .bold)).tracking(key == "0" ? 0 : 2)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 7)
        }
    }
}
