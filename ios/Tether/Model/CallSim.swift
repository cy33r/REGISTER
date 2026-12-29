import Foundation
import TetherCore

/// Link › SIM for calls (#81): the SIM a call takes when the screen it starts from has none of its own.
/// Stored on this iPhone as "default", "ask" or the SIM's subscription id.
enum CallSimSetting: Equatable {
    /// What the app did before the setting: the SIM chosen in the conversation with that number, else the Android
    /// phone's own default for calls. The default, so nothing changes until the owner picks something else.
    case phoneDefault
    /// A dialog lists the SIMs by name before every such call.
    case ask
    /// Always this SIM (its subscription id).
    case sim(Int)

    static let key = "callSim"

    init(stored: String?) {
        switch stored {
        case "ask": self = .ask
        case let s? where Int(s) != nil: self = .sim(Int(s)!)
        default: self = .phoneDefault
        }
    }

    var stored: String {
        switch self {
        case .phoneDefault: "default"
        case .ask: "ask"
        case .sim(let s): String(s)
        }
    }

    static var saved: CallSimSetting { CallSimSetting(stored: UserDefaults.standard.string(forKey: key)) }

    /// What the setting means with these SIMs (subscription ids): with one SIM there is nothing to choose, and a SIM
    /// that is no longer in the Android phone reads as the phone's default (it applies again if the SIM comes back).
    func effective(sims: [Int]) -> CallSimSetting {
        guard sims.count > 1 else { return .phoneDefault }
        if case .sim(let s) = self, !sims.contains(s) { return .phoneDefault }
        return self
    }
}

enum CallSimDecision: Equatable {
    /// Dial on this SIM (nil: the Android phone's own default).
    case dial(Int?)
    /// Ask which SIM first.
    case ask
}

/// Which SIM a call takes. A SIM chosen for this one call (the Keypad's SIM button, a Recents entry calling back on
/// the SIM it used) never comes here. Then: "Ask every time", the setting's SIM, the SIM chosen in the conversation
/// with that number, the Android phone's default. The setting is the owner's explicit choice for calls, so it wins
/// over a SIM picked for texts in one conversation; with "Phone's default" calls behave as before the setting.
enum CallSim {
    static func decide(_ setting: CallSimSetting, remembered: Int?, phoneDefault: Int?, sims: [Int]) -> CallSimDecision {
        switch setting.effective(sims: sims) {
        case .ask: return .ask
        case .sim(let s): return .dial(s)
        case .phoneDefault:
            if let r = remembered, sims.isEmpty || sims.contains(r) { return .dial(r) }
            return .dial(phoneDefault)
        }
    }

    /// The SIM the Keypad's SIM button starts on: the setting's SIM, else the Android phone's default ("Ask every
    /// time" too: the Keypad shows its SIM, which is already the choice).
    static func keypadStart(_ setting: CallSimSetting, phoneDefault: Int?, sims: [Int]) -> Int? {
        if case .sim(let s) = setting.effective(sims: sims) { return s }
        return phoneDefault
    }
}

extension AppModel {
    /// A call started where no SIM was chosen: Contacts, Favourites, Messages, tel: links, Shortcuts, Siri and the
    /// Phone app's Recents. `rememberedFor`: the number whose conversation SIM counts (nil for calls from outside).
    func call(_ number: String, rememberedFor address: String? = nil) {
        switch callSim(rememberedFor: address) {
        case .dial(let sub): dial(number, sub: sub)
        case .ask: Router.shared.simRequest = Router.DialRequest(number: number)
        }
    }

    /// What such a call does. The conversation's SIM here is only one picked with the SIM button there (threadSim):
    /// the SIM a text came in on moves the conversation's texts (TextSim), never its calls.
    func callSim(rememberedFor address: String?) -> CallSimDecision {
        let remembered = address.flatMap { data.threadSim[PhoneNumber.matchKey($0)] }
        return CallSim.decide(.saved, remembered: remembered, phoneDefault: status?.defaultSub, sims: sims.map(\.sub))
    }

    /// The SIM the Keypad starts on.
    var keypadSim: Int? { CallSim.keypadStart(.saved, phoneDefault: status?.defaultSub, sims: sims.map(\.sub)) }

    /// A SIM as the setting and the dialog name it: "SIM 1 · Personal".
    func simLabel(_ sim: SimInfo) -> String {
        String(localized: "SIM \(sim.slot + 1) · \(sim.shortTitle)", locale: Fa.locale)
    }
}
