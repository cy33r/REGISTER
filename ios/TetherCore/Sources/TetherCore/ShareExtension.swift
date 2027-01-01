import CryptoKit
import Foundation

/// REGISTER: `x.register.share`: files between the two phones, voicemail messages and the voicemail greeting, in small
/// pieces over the link that is there anyway (no Wi-Fi). Same rules on the Android phone (ShareExtension.kt).
///
/// `.offer` request `{f, name, size, kind, meta?, sum?}` (`sum`: SHA-256 of the whole, in hex) → `{f, ok, err?, at?}` (`at` bytes of it are here already); `.part` request `{f, at, d}` (Base64) → `{f, at}`: how
/// many bytes the receiver has now; `.cancel` `{f}`; `.vm` request `{on?, delay?}` → `{on, delay, greeting, ready}`.
/// `.wifi` request: a file of any size straight over Wi-Fi (`WifiFile`), each phone saying where it listens; the parts are
/// what is left without it.
/// One file at a time in each direction. Nothing is sent while a call has the link's audio.
public final class ShareExtension: TetherExtension {
    public struct Meta: Codable, Equatable, Sendable {
        public var num: String?; public var date: Int64?
        public init(num: String? = nil, date: Int64? = nil) { self.num = num; self.date = date }
    }
    /// `kind` is "file", "voicemail" or "greeting".
    public struct Offer: Codable, Equatable, Sendable {
        public var f: String; public var name: String; public var size: Int; public var kind: String; public var meta: Meta?
        /// On the way only.
        var sum: String?
        public init(f: String = UUID().uuidString.lowercased(), name: String, size: Int, kind: String, meta: Meta? = nil) {
            self.f = f; self.name = name; self.size = size; self.kind = kind; self.meta = meta
        }
    }
    struct OfferReply: Codable { var f: String; var ok: Bool; var err: String?; var at: Int? }
    struct Part: Codable { var f: String; var at: Int; var d: String }
    struct PartReply: Codable { var f: String; var at: Int }
    struct Cancel: Codable { var f: String }
    /// `dir` "up" (from this iPhone) or "down". `addrs`, `port`, `key`: where the phone that says it listens. `at`: bytes
    /// the receiver kept of an earlier try.
    public struct Wifi: Codable, Equatable, Sendable {
        public var f: String; public var name: String?; public var size: Int?; public var dir: String?
        public var ok: Bool?; public var addrs: [String]?; public var port: Int?; public var key: Data?; public var at: Int?
        /// This phone can send and check the file's SHA-256 (WifiFile).
        public var sum: Bool?
        public init(f: String, name: String? = nil, size: Int? = nil, dir: String? = nil, ok: Bool? = nil) {
            self.f = f; self.name = name; self.size = size; self.dir = dir; self.ok = ok
        }
    }
    public struct Voicemail: Codable, Equatable, Sendable {
        public var on: Bool?; public var delay: Int?
        /// Answers only: a greeting is there, and the phone's call audio is ready.
        public var greeting: Bool?; public var ready: Bool?
        public init(on: Bool? = nil, delay: Int? = nil) { self.on = on; self.delay = delay }
    }

    public static let shareID = "x.register.share"
    static let offer = shareID + ".offer", part = shareID + ".part", cancel = shareID + ".cancel", vm = shareID + ".vm", wifi = shareID + ".wifi"
    public static let maxSize = 10 * 1024 * 1024
    /// Raw bytes of one part: under the 16 KB an extension message may have.
    static let partBytes = 9_000, window = 3
    static let stall: TimeInterval = 12
    static func sha256(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    private final class Out {
        let o: Offer; let bytes: Data; let sum: String
        var accepted = false, acked = 0, next = 0, at: TimeInterval = 0
        init(_ o: Offer, _ b: Data) { self.o = o; bytes = b; sum = ShareExtension.sha256(b) }
    }

    public let id = ShareExtension.shareID
    public let types: Set<String> = [ShareExtension.offer, ShareExtension.part, ShareExtension.cancel, ShareExtension.vm, ShareExtension.wifi]

    /// Nil to take an offer, else why not.
    public var accepts: (Offer) -> String? = { _ in nil }
    public var onFile: (Offer, Data) -> Void = { _, _ in }
    /// Bytes that are over there; an error ends the file.
    public var progress: (Offer, Int, String?) -> Void = { _, _, _ in }
    public var voicemail: (Voicemail) -> Void = { _ in }
    public var linked: (Bool) -> Void = { _ in }
    /// The Android phone has a file on Wi-Fi: answer once.
    public var onWifi: (Wifi, @escaping (Wifi) -> Void) -> Void = { w, answer in answer(Wifi(f: w.f, ok: false)) }

    private let clock: () -> TimeInterval
    private var session: ExtensionSession?
    private var queue: [Out] = []
    private var incoming: (o: Offer, data: Data)?
    private var asked: [Int: (Wifi?) -> Void] = [:]

    public init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    public var isLinked: Bool { session != nil }
    public var busy: Bool { !queue.isEmpty }
    /// A call has the link's audio: files wait.
    public var resting: Bool { session?.inCall == true }

    /// Asks the Android phone where a file can go straight over Wi-Fi; nil: it cannot (an older build), or it went.
    public func askWifi(_ w: Wifi, answer: @escaping (Wifi?) -> Void) {
        guard let id = session?.request(Self.wifi, w) else { answer(nil); return }
        asked[id] = answer
    }

    /// Queued; goes out now or once the Android phone is back.
    public func send(_ o: Offer, _ bytes: Data) {
        guard !queue.contains(where: { $0.o.f == o.f }) else { return }
        queue.append(Out(o, bytes)); pump()
    }

    public func cancel(_ f: String) {
        guard let i = queue.firstIndex(where: { $0.o.f == f }) else { return }
        queue.remove(at: i)
        session?.send(Self.cancel, Cancel(f: f))
        pump()
    }

    @discardableResult
    public func setVoicemail(_ v: Voicemail = Voicemail()) -> Bool { session?.request(Self.vm, v) != nil }

    /// Called about once a second while `busy`: sends on after a call, and again what got no answer.
    public func tick() {
        guard let out = queue.first else { return }
        if session?.inCall == true { out.at = clock(); return }
        if clock() - out.at > Self.stall { out.next = out.acked; out.at = 0 }
        pump()
    }

    public func linkChanged(_ session: ExtensionSession, up: Bool) {
        self.session = up ? session : nil
        // What came of a file stays: it goes on from there.
        if !up { let left = asked.values; asked = [:]; left.forEach { $0(nil) } }
        for o in queue { o.accepted = false; o.acked = 0; o.next = 0; o.at = 0 }
        if up { pump() }
        linked(up)
    }

    private func pump() {
        guard let s = session, !s.inCall, let out = queue.first else { return }
        if !out.accepted {
            guard out.at == 0 else { return }
            out.at = clock()
            var o = out.o
            o.sum = out.sum
            _ = s.request(Self.offer, o)
            return
        }
        while out.next < out.bytes.count, out.next - out.acked < Self.window * Self.partBytes {
            let end = min(out.next + Self.partBytes, out.bytes.count)
            let d = out.bytes.subdata(in: out.bytes.startIndex + out.next ..< out.bytes.startIndex + end).base64EncodedString()
            // Refused (too many a second): the next answer or tick goes on from here.
            guard s.request(Self.part, Part(f: out.o.f, at: out.next, d: d)) != nil else { return }
            out.next = end; out.at = clock()
        }
    }

    public func received(_ message: ExtensionMessage, on session: ExtensionSession) throws {
        if let re = message.re {
            if let a = asked.removeValue(forKey: re) { a(message.t == Self.wifi ? try? message.body(Wifi.self) : nil) }
            else if message.t != Self.wifi { try answered(message) }
            return
        }
        switch message.t {
        case Self.offer:
            let o = try message.body(Offer.self)
            let why = o.f.isEmpty || o.size < 1 || o.size > Self.maxSize ? "size" : accepts(o)
            if why == nil, incoming?.o.f != o.f || incoming?.o.size != o.size || incoming?.o.kind != o.kind || incoming?.o.sum != o.sum { incoming = (o, Data()) }
            session.reply(to: message, OfferReply(f: o.f, ok: why == nil, err: why, at: why == nil ? incoming?.data.count : nil))
        case Self.part:
            let p = try message.body(Part.self)
            var have = -1
            if incoming?.o.f == p.f {
                if p.at == incoming!.data.count, let d = Data(base64Encoded: p.d), p.at + d.count <= incoming!.o.size { incoming!.data.append(d) }
                have = incoming!.data.count
                if have == incoming!.o.size, var whole = incoming {
                    incoming = nil
                    // Damaged: refused, and the sender says that the file did not go.
                    if let sum = whole.o.sum, sum != Self.sha256(whole.data) { have = -1 } else { whole.o.sum = nil; onFile(whole.o, whole.data) }
                }
            }
            session.reply(to: message, PartReply(f: p.f, at: have))
        case Self.wifi:
            onWifi(try message.body(Wifi.self)) { session.reply(to: message, $0) }
        case Self.cancel:
            if try message.body(Cancel.self).f == incoming?.o.f { incoming = nil }
        default: break
        }
    }

    private func answered(_ m: ExtensionMessage) throws {
        if m.t == Self.vm { voicemail(try m.body(Voicemail.self)); return }
        guard let out = queue.first else { return }
        var told: (Int, String?)?
        switch m.t {
        case Self.offer:
            let r = try m.body(OfferReply.self)
            guard r.f == out.o.f else { return }
            if r.ok { out.accepted = true; out.acked = min(max(0, r.at ?? 0), out.bytes.count); out.next = out.acked } else { queue.removeFirst(); told = (0, r.err ?? "refused") }
        case Self.part:
            let r = try m.body(PartReply.self)
            guard r.f == out.o.f else { return }
            if r.at < 0 { queue.removeFirst(); told = (out.acked, "stopped") } else {
                out.acked = max(out.acked, r.at)
                if out.acked >= out.bytes.count { queue.removeFirst() }
                told = (out.acked, nil)
            }
        default:
            queue.removeFirst(); told = (out.acked, "failed")
        }
        out.at = clock()
        pump()
        if let (sent, err) = told { progress(out.o, sent, err) }
    }
}

/// REGISTER: a voicemail message or greeting is plain 8 kHz µ-law, as the phone network carries it; iOS plays it with this
/// header in front.
public enum PhoneSound {
    public static let rate = 8000
    public static func wav(_ ulaw: Data) -> Data {
        var h = Data()
        func text(_ s: String) { h.append(contentsOf: s.utf8) }
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { h.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { h.append(contentsOf: $0) } }
        text("RIFF"); u32(50 + ulaw.count + ulaw.count % 2); text("WAVE")
        text("fmt "); u32(18); u16(7); u16(1); u32(rate); u32(rate); u16(1); u16(8); u16(0)
        text("fact"); u32(4); u32(ulaw.count)
        text("data"); u32(ulaw.count)
        return h + ulaw + (ulaw.count % 2 == 1 ? Data([0xFF]) : Data())
    }
}
