import Foundation

/// REGISTER: numbers that must reach help. Android gives such a call to the phone's own phone app, so REGISTER cannot
/// promise to show, hear or end it: the owner is asked first.
public enum EmergencyNumber {
    /// Iran (police, Red Crescent, ambulance, fire) and the numbers most countries use.
    static let known: Set<String> = ["110", "112", "115", "125", "911", "999", "000", "108", "119"]
    public static func matches(_ number: String) -> Bool { known.contains(PhoneNumber.digits(number)) }
}

/// REGISTER: a phone number in copied text, for the Keypad's Paste button.
public enum PastedNumber {
    /// The whole text as a number ("0912 345 67 89", "۰۲۱-۱۲۳۴۵۶۷۸", "*140*1#"), else the first one in it.
    public static func find(in text: String) -> String? {
        let t = OneTimeCode.ascii(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 2000 else { return nil }
        // Direction marks come along when a number is copied from a Persian page.
        let clean = String(t.unicodeScalars.filter { !(0x200B...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) })
        if clean.count <= 40, clean.range(of: #"^[+\d\s().\-–/*#]+$"#, options: .regularExpression) != nil {
            return DialLink.dialable(clean)
        }
        guard let r = clean.range(of: #"(?<![\d])(\+|00)?\d[\d \-().]{6,18}\d(?!\d)"#, options: .regularExpression) else { return nil }
        return DialLink.dialable(String(clean[r]))
    }
}

extension PhoneNumber {
    /// The number with its country code where it is certain (an Iranian mobile written "0912…"), for iMessage.
    public static func international(_ number: String) -> String {
        let core = SearchText.numberCore(number)
        let d = digits(number)
        if core.count == 10, core.hasPrefix("9"), d.hasPrefix("0") || d.hasPrefix("98") || d.hasPrefix("+98") { return "+98" + core }
        return d.isEmpty ? number : d
    }
}

/// REGISTER: both sides of a call as one mono track. Each side arrives in its own rhythm (the far end over Bluetooth
/// in bursts), so each waits in a small buffer first; a side with nothing to give is silence.
public struct CallMixer: Sendable {
    public static let rate = 16000
    /// 0.3 s are gathered before a side starts, and at most 1 s waits.
    static let lead = rate * 3 / 10, most = rate

    struct Side: Sendable {
        var samples: [Int16] = []
        var running = false

        mutating func push(_ pcm: [Int16]) {
            samples.append(contentsOf: pcm)
            if samples.count > CallMixer.most { samples.removeFirst(samples.count - CallMixer.lead) }
            if samples.count >= CallMixer.lead { running = true }
        }

        mutating func pull(_ n: Int) -> [Int16] {
            guard running else { return [] }
            let k = min(n, samples.count)
            let out = Array(samples.prefix(k))
            samples.removeFirst(k)
            if samples.isEmpty { running = false }
            return out
        }
    }

    private var far = Side(), near = Side()
    public init() {}

    public mutating func pushFar(_ pcm: [Int16], rate: Int) { far.push(Self.resample(pcm, from: rate)) }
    public mutating func pushNear(_ pcm: [Int16], rate: Int) { near.push(Self.resample(pcm, from: rate)) }

    /// The next `n` samples of the recording.
    public mutating func pull(_ n: Int) -> [Int16] {
        guard n > 0 else { return [] }
        var out = [Int16](repeating: 0, count: n)
        for side in [far.pull(n), near.pull(n)] {
            for i in 0..<side.count { out[i] = Int16(clamping: Int(out[i]) + Int(side[i])) }
        }
        return out
    }

    static func resample(_ pcm: [Int16], from rate: Int) -> [Int16] {
        guard rate != Self.rate, rate > 0, let last = pcm.last else { return pcm }
        let n = pcm.count * Self.rate / rate
        return (0..<n).map { i in
            let x = Double(i) * Double(rate) / Double(Self.rate)
            let k = Int(x)
            guard k + 1 < pcm.count else { return last }
            return Int16(Double(pcm[k]) + (Double(pcm[k + 1]) - Double(pcm[k])) * (x - Double(k)))
        }
    }
}
