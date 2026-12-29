import Foundation

/// Contacts suggested while a number is typed on the keypad: by the number itself, or by the name spelled on the
/// keys (T9: 2 = ABC, 7 = PQRS…), with the Persian letters on the keys as on Persian phone keypads (2 = ب پ ت ث,
/// 3 = ا, 4 = س ش ص ض, 5 = د ذ ر ز ژ, 6 = ج چ ح خ, 7 = ن و ه ی, 8 = ف ق ک گ ل م, 9 = ط ظ ع غ).
///
/// Letters are compared folded like ``SearchText`` (case, accents, Arabic / Persian variants such as ي and ی).
/// A name matches from the start of any of its words and may run on into the next word ("Sara Ahmadi" for 72722);
/// a number matches anywhere, in any notation ("0912…" finds "+98 912…"). Two keys at least.
/// The Android client has the same rules (`KeypadMatch` in its model): both sides pass the same examples.
public enum KeypadMatch {
    /// How a contact matched: its name spelled on the keys, or one of its numbers.
    public enum Kind: Int, Equatable, Sendable { case name, number }

    /// A contact to offer for the typed keys: the number to put on the keypad, and what to highlight in the name.
    public struct Suggestion: Equatable, Sendable {
        public var contactId: Int64
        public var name: String
        public var number: String
        public var kind: Kind
        /// The matched letters of `name`, in UTF-16 code units (as `NSRange` and Kotlin count), for a name match.
        public var nameRange: Range<Int>?
        public init(contactId: Int64, name: String, number: String, kind: Kind, nameRange: Range<Int>?) {
            self.contactId = contactId; self.name = name; self.number = number; self.kind = kind; self.nameRange = nameRange
        }
    }

    private static let keyOf: [Character: Character] = {
        var m: [Character: Character] = [:]
        let keys: [(Character, String)] = [
            ("2", "abc" + "بپتث"), ("3", "def" + "اء"), ("4", "ghi" + "سشصض"), ("5", "jkl" + "دذرزژ"),
            ("6", "mno" + "جچحخ"), ("7", "pqrs" + "نوهی"), ("8", "tuv" + "فقکگلم"), ("9", "wxyz" + "طظعغ"),
        ]
        for (k, letters) in keys { for c in letters { m[c] = k } }
        for d in "0123456789" { m[d] = d }
        for (i, d) in "۰۱۲۳۴۵۶۷۸۹".enumerated() { m[d] = Character(String(i)) }
        for (i, d) in "٠١٢٣٤٥٦٧٨٩".enumerated() { m[d] = Character(String(i)) }
        return m
    }()

    /// The key a letter or digit is on ("s" and "ن" → "7"), nil for anything else.
    public static func key(_ c: Character) -> Character? {
        SearchText.fold(String(c)).first.flatMap { keyOf[$0] }
    }

    /// The part of `name` matched by `keys` typed from the start of one of its words (UTF-16 code units), or nil.
    public static func nameRange(_ keys: String, in name: String) -> Range<Int>? {
        guard let typed = typedKeys(keys) else { return nil }
        var letters: [Unicode.Scalar: [UInt8]] = [:]
        return match(typed, spell(name, letters: &letters))?.range
    }

    /// The suggestions for `keys` among `contacts`. For a keypad, keep an ``Index`` of the contacts instead: it does
    /// the slow part (folding every name) once, not on every key press.
    public static func suggestions(_ keys: String, contacts: [Contact]) -> [Suggestion] {
        Index(contacts).suggestions(keys)
    }

    /// The contacts prepared for matching: each name spelled on the keys and each number reduced to its digits, once.
    public struct Index: Sendable {
        struct Entry: Sendable {
            var contact: Contact
            var first: String
            var spelled: Spelled
            var numbers: [(raw: String, core: [UInt8])]
            var folded: String
        }
        let entries: [Entry]

        public init(_ contacts: [Contact]) {
            var letters: [Unicode.Scalar: [UInt8]] = [:]   // names share their letters: each is folded once
            entries = contacts.compactMap { c in
                guard let first = c.phones.first(where: { !$0.n.isEmpty }) else { return nil }
                return Entry(contact: c, first: first.n, spelled: KeypadMatch.spell(c.name, letters: &letters),
                             numbers: c.phones.map { ($0.n, Array(SearchText.numberCore($0.n).utf8)) }, folded: SearchText.fold(c.name))
            }
        }

        /// The contacts to offer for the typed `keys`, best first: names matched from their first word, then from a
        /// later word, then numbers that start with the keys, then numbers that contain them; favourites first among
        /// equals, then by name. One suggestion per contact, and none for contacts without a number.
        public func suggestions(_ keys: String) -> [Suggestion] {
            let typed = KeypadMatch.typedKeys(keys)
            let core = Array(SearchText.numberCore(keys).utf8)
            var found: [(rank: Int, e: Entry, s: Suggestion)] = []
            for e in entries {
                let c = e.contact
                if let typed, let m = KeypadMatch.match(typed, e.spelled) {
                    found.append((m.firstWord ? 0 : 1, e, Suggestion(contactId: c.id, name: c.name, number: e.first, kind: .name, nameRange: m.range)))
                    continue
                }
                guard core.count >= 2 else { continue }
                var best: (Int, String)?
                for n in e.numbers {
                    let rank = n.core.starts(with: core) ? 2 : KeypadMatch.contains(n.core, core) ? 3 : nil
                    if let rank, best == nil || rank < best!.0 { best = (rank, n.raw) }
                }
                if let best { found.append((best.0, e, Suggestion(contactId: c.id, name: c.name, number: best.1, kind: .number, nameRange: nil))) }
            }
            return found.sorted { a, b in
                if a.rank != b.rank { return a.rank < b.rank }
                if a.e.contact.starred != b.e.contact.starred { return a.e.contact.starred }
                if a.e.folded != b.e.folded { return a.e.folded < b.e.folded }
                return a.e.contact.id < b.e.contact.id
            }.map(\.s)
        }
    }

    /// A name spelled on the keys: per entry its key (0 marks a break between words) and where it is in the name
    /// (UTF-16 code units). Code points that fold to nothing (a zero-width non-joiner, a combining mark) are left out.
    struct Spelled: Sendable {
        var keys: [UInt8] = []
        var from: [Int] = []
        var to: [Int] = []
    }

    /// `letters` remembers the keys of each code point already folded ([] when it folds to nothing).
    static func spell(_ name: String, letters: inout [Unicode.Scalar: [UInt8]]) -> Spelled {
        var out = Spelled()
        var at = 0
        for u in name.unicodeScalars {
            let width = u.utf16.count
            defer { at += width }
            let ks: [UInt8]
            if let known = letters[u] { ks = known } else {
                let f = SearchText.fold(String(u))
                let keys = f.compactMap { keyOf[$0]?.asciiValue }
                ks = f.isEmpty ? [] : keys.isEmpty ? [0] : keys
                letters[u] = ks
            }
            for k in ks { out.keys.append(k); out.from.append(at); out.to.append(at + width) }
        }
        return out
    }

    /// The keys typed, when they can spell a name (two digits at least, nothing else).
    static func typedKeys(_ keys: String) -> [UInt8]? {
        let t = Array(keys.utf8)
        guard t.count >= 2, t.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return t
    }

    /// Where `typed` spells the name from the start of one of its words, and whether that is its first word.
    static func match(_ typed: [UInt8], _ sp: Spelled) -> (range: Range<Int>, firstWord: Bool)? {
        let n = sp.keys.count
        var words = 0
        for start in 0..<n where sp.keys[start] != 0 && (start == 0 || sp.keys[start - 1] == 0) {
            words += 1
            var matched = 0, last = start, j = start
            while matched < typed.count, j < n {
                let k = sp.keys[j]
                if k != 0 {
                    if k != typed[matched] { break }
                    matched += 1; last = j
                }
                j += 1
            }
            if matched == typed.count { return (sp.from[start] ..< sp.to[last], words == 1) }
        }
        return nil
    }

    static func contains(_ hay: [UInt8], _ needle: [UInt8]) -> Bool {
        guard needle.count <= hay.count else { return false }
        for i in 0...(hay.count - needle.count) where hay[i] == needle[0] && Array(hay[i..<i + needle.count]) == needle { return true }
        return false
    }
}
