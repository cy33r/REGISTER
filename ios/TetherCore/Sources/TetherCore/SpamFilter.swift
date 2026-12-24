import Foundation

/// REGISTER: tells advertising texts from the rest, on this iPhone and without the internet. Careful on purpose: a
/// text that could be a code, a bank's, a parcel's, a bill's or an appointment's is `kept` whatever else it says, and
/// an advert that is missed only stays where it was.
public enum SpamFilter {
    public enum Verdict: Equatable, Sendable {
        /// An ordinary text.
        case normal
        /// A code, a transaction, a parcel, a bill…: its whole conversation is never filtered.
        case kept
        /// Advertising.
        case advert
    }

    public static func judge(body: String, sender: String) -> Verdict {
        let text = fold(body)
        var words = " " + String(text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
            .split(separator: " ").joined(separator: " ") + " "
        // A discount "code" and a crypto "رمز ارز" are no codes to log in with.
        for p in [" کد تخفیف ", " کد هدیه ", " رمز ارز ", " رمز ارزها ", " discount code ", " promo code ", " coupon code "] {
            words = words.replacingOccurrences(of: p, with: " تخفیف ")
        }
        // Every run of one to four words, once: looking each listed word up in the whole text was slow over a phone's texts.
        let tokens = words.split(separator: " ")
        var runs = Set<String>()
        for i in tokens.indices { for n in 1...4 where i + n <= tokens.count { runs.insert(tokens[i..<(i + n)].joined(separator: " ")) } }
        func has(_ list: [String]) -> Int { list.reduce(0) { $0 + (runs.contains($1) ? 1 : 0) } }

        if has(keptWords) > 0 || matches(#"(مانده|موجودی)\s*[:=]?\s*[-+]?\d"#, text) { return .kept }
        let promos = has(promoWords)
        if promos == 0, OneTimeCode.extract(from: words) != nil { return .kept }

        var score = min(promos, 3)
        if matches(#"(^|\s)(لغو|off)(?:با|ارسال|عدد|پیامک|[=:\-\s])*\d{1,3}(?!\d)"#, text) || has(["لغو اشتراک", "unsubscribe"]) > 0 { score += 3 }
        if matches(#"\d\s*(%|٪|درصد|percent)"#, text) { score += 2 }
        if matches(#"https?://|www\.|[a-z0-9-]+\.(ir|com|link|shop|me|app|co|net|info|site|online)(\W|$)"#, text) { score += 1 }
        let bulk = isBulk(sender)
        if bulk { score += 1 }
        return score >= (bulk ? 4 : 6) ? .advert : .normal
    }

    /// A company's name or line rather than a person's mobile.
    public static func isBulk(_ sender: String) -> Bool {
        if sender.contains(where: { $0.isLetter }) { return true }
        let raw = PhoneNumber.digits(sender)
        if raw.hasPrefix("+") && !raw.hasPrefix("+98") { return false }
        let core = SearchText.numberCore(sender)
        return !(core.count == 10 && core.hasPrefix("9"))
    }

    static let keptWords = [
        "کد ورود", "کد تایید", "کد تأیید", "کد شما", "کد فعالسازی", "کد فعال سازی", "کد احراز", "کد امنیتی", "کد یکبار",
        "کد یک بار", "کد تحویل", "کد پیگیری", "کد رهگیری", "رمز", "رمز عبور", "واریز", "برداشت", "تراکنش", "انتقال وجه",
        "کارت به کارت", "حساب شما", "کارت شما", "قسط", "بدهی", "قبض", "صورتحساب", "صورت حساب", "فاکتور", "رهگیری", "مرسوله",
        "سفارش شما", "ابلاغیه", "ثنا", "یارانه", "خلافی", "جریمه", "نوبت", "نوبت شما", "رزرو", "بلیط", "بلیت", "پرواز",
        "verification code", "security code", "login code", "your code", "code is", "otp", "passcode", "transaction", "balance",
        "deposit", "withdrawal", "invoice", "tracking", "your order", "appointment", "booking",
    ]
    static let promoWords = [
        "تخفیف", "تخفیفات", "حراج", "حراجی", "جشنواره", "فروش ویژه", "فروش فوق العاده", "پیشنهاد ویژه", "شگفت انگیز", "قرعه کشی",
        "جایزه", "جوایز", "برنده", "رایگان", "وام", "بدون ضامن", "سرمایه گذاری", "ارز دیجیتال", "کسب درآمد", "درآمد", "فقط امروز",
        "آخرین فرصت", "فرصت محدود", "اقساطی", "خرید کنید", "همین حالا", "کلیک کنید", "ثبت نام کنید", "سفارش دهید", "افتتاحیه",
        "ارسال رایگان", "مشاوره رایگان", "نمایندگی", "کلینیک", "شرط بندی", "بونوس",
        "discount", "sale", "special offer", "lottery", "winner", "prize", "free", "loan", "crypto", "bonus", "casino",
        "limited offer", "buy now", "order now", "shop now", "click here", "giveaway",
    ]

    /// One form for Arabic and Persian letters, ASCII digits, joined words split at the half-space, lowercase.
    static func fold(_ s: String) -> String {
        var t = OneTimeCode.ascii(s).lowercased()
        for (a, b) in [("ي", "ی"), ("ى", "ی"), ("ك", "ک"), ("\u{200C}", " "), ("\u{200F}", ""), ("\u{200E}", ""), ("ـ", "")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var compiled: [String: NSRegularExpression] = [:]

    private static func matches(_ pattern: String, _ s: String) -> Bool {
        lock.lock()
        let re = compiled[pattern] ?? (try? NSRegularExpression(pattern: pattern))
        compiled[pattern] = re
        lock.unlock()
        return re?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}
