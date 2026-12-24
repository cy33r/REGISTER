import Foundation
import TetherCore

/// Link › SIM for texts: the SIM a text takes when its conversation has no SIM of its own. Stored on this iPhone as
/// "default" (the Android phone's own default for texts, as before the setting) or the SIM's subscription id.
///
/// A conversation has its own SIM: the one chosen with the SIM button in it, or the one its other side last wrote to,
/// so a reply goes out on the SIM the text came in on (Snapshot.textSim; a SIM picked before this setting existed is
/// in threadSim). That wins over the setting. Calls are not moved by texts: with SIM for calls on Phone's default
/// they take only a SIM picked in the conversation (threadSim), as before. The setting decides where a
/// conversation has none: a new message to a number nobody has written to or from yet.
enum TextSim {
    static let key = "textSim"
    static let phoneDefault = "default"

    /// The SIM a stored setting names (nil: the Android phone's default).
    static func setting(stored: String?) -> Int? { stored.flatMap { Int($0) } }

    static var saved: Int? { setting(stored: UserDefaults.standard.string(forKey: key)) }

    /// A SIM that is not in the Android phone (any more) is not used: the next choice applies, and the stored one
    /// applies again if the SIM comes back. With no SIM list yet (before the first status) every choice stands.
    private static func usable(_ sub: Int?, in sims: [Int]) -> Int? {
        guard let sub, sub >= 0, sims.isEmpty || sims.contains(sub) else { return nil }
        return sub
    }

    /// The SIM a text takes: the conversation's, else the setting's, else the Android phone's default.
    static func resolve(conversation: Int?, setting: Int?, phoneDefault: Int?, sims: [Int]) -> Int? {
        usable(conversation, in: sims) ?? usable(setting, in: sims) ?? phoneDefault
    }

    /// The SIM the newest text the other side sent in this conversation came in on (nil: none, or it names none).
    static func lastIncoming(_ texts: [Sms], address: String) -> Int? {
        let key = PhoneNumber.matchKey(address)
        guard !key.isEmpty else { return nil }
        return texts.lazy
            .filter { $0.incoming && ($0.sub ?? -1) >= 0 && PhoneNumber.matchKey($0.addr) == key }
            .max { $0.date < $1.date }?.sub
    }
}

extension AppModel {
    /// The SIM a text to this number takes (the SIM button starts on it).
    func preferredSim(for address: String) -> Int? {
        let key = PhoneNumber.matchKey(address)
        let conversation = key.isEmpty ? nil
            : (data.textSim?[key] ?? data.threadSim[key] ?? TextSim.lastIncoming(
                conversations.filter { PhoneNumber.matchKey($0.address) == key }.flatMap { messages(thread: $0.thread) }, address: address))
        return TextSim.resolve(conversation: conversation, setting: TextSim.saved,
                               phoneDefault: status?.defaultSub, sims: sims.map(\.sub))
    }
}
