import Foundation

/// REGISTER: one conversation per person on the iPhone.
///
/// Android keeps a text sent to several people at once (a bulk text such as "please update your server list") in
/// ONE thread for all of them. The iPhone showed such a thread as one conversation under the name of whoever got
/// the newest text, opened it for any of those people ("Message" on Hassan's contact opened Reza's conversation)
/// and sent a reply to that newest address: a text meant for one person went to another (2026-12-11).
///
/// Threads that hold more than one number are split here: each number's texts get a virtual thread made from the
/// Android thread and the number, so every person has a conversation of their own and a reply goes to that person.
/// Threads with a single number keep their Android id (nothing changes for them). The Android thread is always
/// recoverable from a virtual one ([real]), for what the Android phone is told (deletes, mutes, read marks).
public enum SharedThreads {
    /// Virtual ids sit far below the local placeholders' range (-1 000 000 … 0) and never meet a provider id.
    static let base: Int64 = 1_000_000_000_000_000
    static let perThread: Int64 = 1_000_000_000

    /// The virtual thread of `number`'s texts in Android thread `real`.
    public static func virtual(real: Int64, number: String) -> Int64 {
        let key = Int64(PhoneNumber.matchKey(number)) ?? 0   // the last 9 digits: < perThread
        return -(base + real * perThread + key)
    }

    public static func isVirtual(_ thread: Int64) -> Bool { thread <= -base }

    /// The Android thread behind `thread` (itself when it is not virtual).
    public static func real(_ thread: Int64) -> Int64 {
        guard isVirtual(thread) else { return thread }
        return (-thread - base) / perThread
    }

    /// The texts with every shared Android thread split by number, and every split that no longer has more than one
    /// number joined back to the Android thread. Placeholders (negative ids, local threads) are left alone.
    public static func split(_ sms: [Sms]) -> [Sms] {
        var numbers: [Int64: Set<String>] = [:]
        for m in sms where m.thread >= 0 || isVirtual(m.thread) {
            numbers[real(m.thread), default: []].insert(PhoneNumber.matchKey(m.addr))
        }
        return sms.map { m in
            guard m.thread >= 0 || isVirtual(m.thread) else { return m }
            let r = real(m.thread)
            var out = m
            out.thread = (numbers[r]?.count ?? 0) > 1 ? virtual(real: r, number: m.addr) : r
            return out
        }
    }
}
