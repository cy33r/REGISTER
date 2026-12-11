import Foundation

/// REGISTER: the one-time code in a text ("کد ورود شما: ۴۸۲۹۱۵", "Your code is 482-915", "G-482915 is your Google
/// verification code"), for AutoFill on the iPhone (the REGISTER Codes extension offers recent ones).
public enum OneTimeCode {
    /// Words that say a text carries a code (lowercased; Persian and English).
    static let cues = ["کد", "رمز", "پسورد", "تایید", "تأیید", "ورود", "یکبار", "code", "otp", "pin", "password", "passcode",
                       "verification", "verify", "login", "token", "کلمه عبور"]

    /// The code, or nil when the text has no code cue or no 4–8 digit number. Persian and Arabic-Indic digits are
    /// read as ASCII; "482-915" and "482 915" are one code. Numbers that look like amounts, dates, times or phone
    /// numbers are skipped.
    public static func extract(from text: String) -> String? {
        let t = ascii(text)
        let lower = t.lowercased()
        guard cues.contains(where: { lower.contains($0) }) else { return nil }
        // Digits split by one space or dash ("482 915", "482-915") become one candidate.
        let pattern = #"(?<![\d/:.,+])(\d{2,4}[ -]\d{2,4}|\d{4,8})(?![\d/:.,])"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = t as NSString
        var best: (code: String, score: Int)?
        for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            let raw = ns.substring(with: m.range)
            let digits = raw.filter(\.isNumber)
            guard (4...8).contains(digits.count) else { continue }
            if digits.hasPrefix("09") && digits.count >= 8 { continue }   // a phone number's start
            // Closer to a cue word scores higher; years (13xx/14xx/19xx/20xx alone) score lower.
            let before = ns.substring(to: m.range.location).lowercased()
            let distance = cues.compactMap { c in before.range(of: c, options: .backwards).map { before.distance(from: $0.upperBound, to: before.endIndex) } }.min() ?? 200
            var score = 1000 - min(distance, 900)
            if digits.count == 4, let y = Int(digits), (1300...1499).contains(y) || (1900...2099).contains(y) { score -= 500 }
            if digits.count == 5 || digits.count == 6 { score += 50 }
            if best == nil || score > best!.score { best = (digits, score) }
        }
        return best?.code
    }

    /// Persian (۰–۹) and Arabic-Indic (٠–٩) digits as ASCII.
    static func ascii(_ s: String) -> String {
        String(s.unicodeScalars.map { u -> Character in
            switch u.value {
            case 0x06F0...0x06F9: return Character(UnicodeScalar(u.value - 0x06F0 + 48)!)
            case 0x0660...0x0669: return Character(UnicodeScalar(u.value - 0x0660 + 48)!)
            default: return Character(u)
            }
        })
    }
}

