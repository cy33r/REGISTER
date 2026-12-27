import Perception
import SwiftUI
import TetherCore
import UIKit

// REGISTER 1.6: the look both phones share (the Android phone's is in ui/Look.kt and colors.xml): deep teal, mint for what
// is on, rounded squares, and the bridge between the two phones.

enum Look {
    private static func ui(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    private static func c(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }

    static let bg = c(0xEDF2F1, 0x061214)
    static let card = c(0xFFFFFF, 0x0F2023)
    static let ink = c(0x0C1F22, 0xEAF4F3)
    static let muted = c(0x4C6064, 0x93A9AC)
    static let fill = c(0xDCE5E5, 0x1B3034)
    static let soft = c(0xD5EAE6, 0x143A3A)
    static let softInk = c(0x07504C, 0x9FF0E1)
    static let accent = c(0x0A6F69, 0x9FF0E1)
    static let onAccent = c(0xFFFFFF, 0x06302D)
    static let mint = c(0x9FF0E1, 0x9FF0E1)
    static let mintInk = c(0x06302D, 0x06302D)
    static let missed = c(0xB3301F, 0xFF9E8E)
    static let hero = c(0x0A2427, 0x0F2023)
    static let heroMuted = c(0xB9D3D5, 0xB9D3D5)
    static let dock = c(0x0A2427, 0x16292D)
    static let dockIcon = c(0xA9C2C4, 0xA9C2C4)
    /// The call screen (always dark) and what stands on it.
    static let call = c(0x0A2427, 0x0A2427)
    static let panel = c(0x12323A, 0x12323A)
    static let key = c(0x1D3F43, 0x1D3F43)
    static let end = c(0xDB3D2D, 0xDB3D2D)
    static let answer = c(0x0F857C, 0x0F857C)
    /// A sent text, a switch that is on: white stands on it in both themes.
    /// Under the white sign of iOS's paste button.
    static let paste = c(0x0A6F69, 0x1B3034)
    static let bubble = c(0x0A6F69, 0x0A6F69)
    static let on = c(0x0F857C, 0x0F857C)

    /// Avatar grounds with their letters; a name always gets the same one.
    private static let pairs: [(Color, Color)] = [
        (c(0xCDEBE5, 0x17474A), c(0x07504C, 0x9FF0E1)), (c(0xDCE2FA, 0x28335F), c(0x33439A, 0xC3CCFF)),
        (c(0xF7E6BE, 0x4A3911), c(0x6E4A00, 0xF6D68F)), (c(0xFAD9D2, 0x4F241D), c(0x96281A, 0xFFB9AC)),
        (c(0xE9DDF7, 0x3C2A57), c(0x5B348A, 0xDCC2FF)),
    ]
    static func avatar(_ name: String) -> (ground: Color, letter: Color) {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF }
        return pairs[sum % pairs.count]
    }

    static func square(_ size: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.36, style: .continuous) }
    static func round(_ r: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: r, style: .continuous) }

    /// Digits as the reader's language writes them (keys only; numbers themselves keep their own digits).
    static func digit(_ d: String) -> String {
        guard AppLang.isFa, let v = d.unicodeScalars.first?.value, d.count == 1, (48...57).contains(v) else { return d }
        return String(UnicodeScalar(v - 48 + 0x06F0)!)
    }
}

extension View {
    /// A list on the app's ground instead of the system's grey.
    func lookList() -> some View { scrollContentBackground(.hidden).background(Look.bg.ignoresSafeArea()) }

    /// A row as a card of its own.
    func cardRow() -> some View {
        listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 13, leading: 30, bottom: 13, trailing: 30))
            .listRowBackground(Look.round(24).fill(Look.card).padding(.horizontal, 16).padding(.vertical, 4))
    }
}

/// The sign of REGISTER: two phones and the bridge of dots between them. A brighter dot walks over it while they are
/// linked; without a link the middle is missing.
struct BridgeView: View {
    var linked = true
    /// Off while its screen is not the one on view.
    var moving = true
    var color = Look.mint
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 16) {
            phone
            TimelineView(.animation(minimumInterval: 0.16, paused: !linked || !moving || still)) { ctx in
                dots(walker: linked && !still ? Int(ctx.date.timeIntervalSinceReferenceDate / 0.16) % 14 : -1)
            }
            phone
        }
        .frame(height: 38)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private var phone: some View {
        Look.round(6).strokeBorder(color, lineWidth: 2.4).frame(width: 24, height: 36)
            .overlay(alignment: .bottom) { Capsule().fill(color).frame(width: 7, height: 2.2).padding(.bottom, 5) }
    }

    private func dots(walker: Int) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<9, id: \.self) { i in
                let off = abs(i - 4)
                let size: CGFloat = off < 2 ? 7 : off < 4 ? 6 : 5
                Circle().fill(color).frame(width: size, height: size)
                    .scaleEffect(i == walker ? 1.5 : 1)
                    .opacity(linked ? 1 : off < 2 ? 0 : 0.45)
                    .offset(y: CGFloat(off * off) * 1.5)
                if i < 8 { Spacer(minLength: 0) }
            }
        }
        .frame(height: 34, alignment: .top)
    }
}

/// The face of a dial key: its sign exactly in the middle. Vazirmatn's digits stand 0.09 em above the middle of their
/// line (the zero does not), and "*" and "#" are symbols, not letters hanging at the top of a line.
struct KeyFace: View {
    let key: String
    var size: CGFloat = 32

    var body: some View {
        switch key {
        case "*": Image(systemName: "asterisk").font(.system(size: size * 0.7, weight: .semibold))
        case "#": Image(systemName: "number").font(.system(size: size * 0.75, weight: .semibold))
        default:
            Text(verbatim: Look.digit(key)).font(.custom(AppFont.family, fixedSize: size).weight(.semibold))
                .offset(y: key == "0" && AppLang.isFa ? 0 : size * 0.09)
        }
    }
}

/// The floating bar at the bottom: five places; the open one is lit and says its name.
struct Dock: View {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router
    let linkNews: Bool

    private struct Place: Identifiable { let tab: Router.Tab; let title: LocalizedStringKey; let icon: String; var id: Router.Tab { tab } }
    private let places = [
        Place(tab: .recents, title: "Recents", icon: "clock"),
        Place(tab: .contacts, title: "Contacts", icon: "person"),
        Place(tab: .keypad, title: "Keypad", icon: "circle.grid.3x3.fill"),
        Place(tab: .messages, title: "Messages", icon: "message"),
        Place(tab: .link, title: "Link", icon: "antenna.radiowaves.left.and.right"),
    ]

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 0) {
                ForEach(places) { p in
                    item(p, on: router.tab == p.tab, count: count(p.tab))
                    if p.tab != .link { Spacer(minLength: 0) }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 68)
            .background(Look.dock, in: Capsule())
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 4)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .background(Look.bg.ignoresSafeArea())
        }
    }

    private func count(_ t: Router.Tab) -> Int {
        switch t {
        case .recents: model.missedCount
        case .messages: model.unreadTotal
        case .link: linkNews ? 1 : 0
        default: 0
        }
    }

    private func item(_ p: Place, on: Bool, count: Int) -> some View {
        Button { withAnimation(.snappyCompat) { router.tab = p.tab } } label: {
            HStack(spacing: 8) {
                Image(systemName: p.icon).font(.system(size: 20, weight: .semibold)).frame(width: 26, height: 26)
                    .overlay(alignment: .topTrailing) {
                        if count > 0 && !on {
                            Text(verbatim: count > 99 ? "+" + Fa.number(99) : Fa.number(count))
                                .font(.custom(AppFont.family, fixedSize: 11).weight(.bold)).foregroundStyle(Look.mintInk)
                                .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                                .background(Look.mint, in: Capsule()).fixedSize().offset(x: 11, y: -9)
                        }
                    }
                if on { Text(p.title).font(.custom(AppFont.family, fixedSize: 14).weight(.bold)).lineLimit(1).fixedSize() }
            }
            .foregroundStyle(on ? Look.mintInk : Look.dockIcon)
            .padding(.horizontal, on ? 16 : 0)
            .frame(minWidth: 52, minHeight: 52)
            .background(on ? Look.mint : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(p.title))
        .accessibilityValue(count > 0 ? Text(verbatim: Fa.number(count)) : Text(verbatim: ""))
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityIdentifier("dock.\(p.tab)")
    }
}

extension Animation {
    static var snappyCompat: Animation { .spring(response: 0.3, dampingFraction: 0.85) }
}

/// How loud the call is, both sides together: written by the audio queue, read by the wave on the call screen.
final class CallLevel: @unchecked Sendable {
    static let shared = CallLevel()
    private let lock = NSLock()
    private var peak: Double = 0

    func note(_ pcm: [Int16]) {
        guard !pcm.isEmpty else { return }
        var sum = 0.0
        for v in pcm { sum += Double(v) * Double(v) }
        let rms = (sum / Double(pcm.count)).squareRoot()
        lock.lock(); peak = max(peak, rms); lock.unlock()
    }

    /// 0…1 since the last look.
    func take() -> CGFloat {
        lock.lock(); let v = peak; peak = 0; lock.unlock()
        return CGFloat(min(1, max(0, (v - 60) / 5000)).squareRoot())
    }
}

/// The voices of the call as they are heard and spoken, not a decoration: flat when nothing comes through.
struct CallWave: View {
    @State private var levels = [CGFloat](repeating: 0, count: 21)

    var body: some View {
        HStack(spacing: 5) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule().fill(Look.mint.opacity(0.35 + 0.65 * Double(i) / Double(levels.count - 1))).frame(width: 5, height: 6 + 40 * levels[i])
            }
        }
        .frame(height: 48)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 110_000_000)
                withAnimation(.linear(duration: 0.1)) { levels = Array(levels.dropFirst()) + [CallLevel.shared.take()] }
            }
        }
    }
}
