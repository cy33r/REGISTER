import CryptoKit
import Foundation
import Network

/// REGISTER: one file straight between the two phones over the Wi-Fi both are on (or the Android phone's hotspot), any
/// size. Both phones listen and both try to connect (a VPN on the Android phone keeps this iPhone out; coming in to an iPhone
/// needs no local network permission); the rules are written down in WifiFile.kt.
public enum WifiFile {
    public static let chunk = 64 * 1024
    public static let iPhone: UInt8 = 0, android: UInt8 = 1
    static let tag = 16
    /// Silence that ends a transfer; a waiting sender says so every `rest` seconds.
    static let silence: TimeInterval = 30, rest: UInt64 = 5_000_000_000

    public enum Failure: Error { case closed, frame, size, notStored, damaged }

    static func nonce(_ side: UInt8, _ n: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data([side, 0, 0, 0]) + withUnsafeBytes(of: n.bigEndian) { Data($0) })
    }

    public static func seal(_ key: SymmetricKey, _ side: UInt8, _ n: UInt64, _ plain: Data) throws -> Data {
        let s = try AES.GCM.seal(plain, using: key, nonce: nonce(side, n))
        return s.ciphertext + s.tag
    }

    public static func open(_ key: SymmetricKey, _ side: UInt8, _ n: UInt64, _ sealed: Data) throws -> Data {
        guard sealed.count >= tag else { throw Failure.frame }
        return try AES.GCM.open(.init(nonce: nonce(side, n), ciphertext: sealed.dropLast(tag), tag: sealed.suffix(tag)), using: key)
    }
}

/// The connected phones, seen from one of them.
public final class WifiPipe: @unchecked Sendable {
    let conn: NWConnection
    private let key: SymmetricKey, side: UInt8
    private var sent: UInt64 = 0, got: UInt64 = 0

    init(_ conn: NWConnection, key: SymmetricKey, side: UInt8) { self.conn = conn; self.key = key; self.side = side }

    /// The Android phone at one of `hosts`, connected but not told yet that it is the one (`choose`); tries until `seconds`
    /// are over or `stop`.
    static func reach(hosts: [String], port: Int, key: Data, seconds: TimeInterval, wifiOnly: Bool, stop: @escaping () -> Bool = { false }) async -> WifiPipe? {
        guard key.count == 32, let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        let until = Date().addingTimeInterval(seconds)
        while Date() < until, !stop(), !Task.isCancelled {
            for h in hosts where !stop() {
                if let c = await connect(NWEndpoint.Host(h), p, seconds: min(5, max(1, until.timeIntervalSinceNow)), wifiOnly: wifiOnly) {
                    return WifiPipe(c, key: SymmetricKey(data: key), side: WifiFile.iPhone)
                }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return nil
    }

    /// Tells the Android phone that this connection is the one.
    func choose(_ f: String) async -> Bool {
        if (try? await write(Data(f.utf8))) != nil { return true }
        close()
        return false
    }

    /// The first way that works: the Android phone coming to `door`, or, a little later, this iPhone going there (iOS may
    /// ask the owner for the local network then). Nil within `seconds` when there is none.
    public static func meet(_ f: String, door: WifiDoor?, hosts: [String], port: Int, key: Data, seconds: TimeInterval,
                            headStart: TimeInterval = 2, wifiOnly: Bool = true) async -> WifiPipe? {
        let race = Race()
        door?.onPipe = { race.offer($0) }
        let going = Task {
            try? await Task.sleep(nanoseconds: UInt64(headStart * 1e9))
            if let p = await reach(hosts: hosts, port: port, key: key, seconds: seconds, wifiOnly: wifiOnly, stop: { race.over }) { race.offer(p) }
        }
        let end = Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); race.offer(nil) }
        let won = await withTaskCancellationHandler { await race.result() } onCancel: { race.offer(nil) }
        going.cancel(); end.cancel(); door?.close()
        guard let won, await won.choose(f) else { return nil }
        return won
    }

    /// Takes the first offer; a later connection is closed.
    private final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false, winner: WifiPipe?, waiting: CheckedContinuation<WifiPipe?, Never>?
        var over: Bool { lock.lock(); defer { lock.unlock() }; return done }
        func offer(_ p: WifiPipe?) {
            lock.lock()
            if done { lock.unlock(); p?.close(); return }
            done = true; winner = p
            let w = waiting; waiting = nil
            lock.unlock()
            w?.resume(returning: p)
        }
        func result() async -> WifiPipe? {
            await withCheckedContinuation { c in
                lock.lock()
                if done { let p = winner; lock.unlock(); c.resume(returning: p); return }
                waiting = c
                lock.unlock()
            }
        }
    }

    private static func connect(_ h: NWEndpoint.Host, _ p: NWEndpoint.Port, seconds: TimeInterval, wifiOnly: Bool) async -> NWConnection? {
        let params = NWParameters.tcp
        // Straight to the phone, past a VPN of this iPhone.
        if wifiOnly { params.requiredInterfaceType = .wifi }
        let c = NWConnection(host: h, port: p, using: params), q = DispatchQueue(label: "register.wifi")
        let ok: Bool = await withCheckedContinuation { done in
            var told = false   // on `q` only
            func tell(_ v: Bool) { if !told { told = true; done.resume(returning: v) } }
            c.stateUpdateHandler = { s in
                switch s {
                case .ready: tell(true)
                case .failed, .cancelled: tell(false)
                default: break
                }
            }
            c.start(queue: q)
            q.asyncAfter(deadline: .now() + seconds) { if !told { c.cancel(); tell(false) } }
        }
        if ok { return c }
        c.cancel()
        return nil
    }

    public func close() { conn.cancel() }

    /// Ends the connection when `work` says nothing for too long, so its completion always comes.
    private func watched<T>(_ work: () async throws -> T) async throws -> T {
        let c = conn
        let end = DispatchWorkItem { c.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + WifiFile.silence, execute: end)
        defer { end.cancel() }
        return try await withTaskCancellationHandler { try await work() } onCancel: { c.cancel() }
    }

    func write(_ plain: Data) async throws {
        let s = try WifiFile.seal(key, side, sent, plain); sent += 1
        let frame = withUnsafeBytes(of: UInt32(s.count).bigEndian) { Data($0) } + s
        let c = conn
        try await watched {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                c.send(content: frame, completion: .contentProcessed { e in if let e { done.resume(throwing: e) } else { done.resume() } })
            }
        }
    }

    private func exactly(_ n: Int) async throws -> Data {
        let c = conn
        return try await watched {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
                c.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, _, e in
                    if let d, d.count == n { done.resume(returning: d) } else { done.resume(throwing: e ?? WifiFile.Failure.closed) }
                }
            }
        }
    }

    func read() async throws -> Data {
        let n = try await exactly(4).reduce(0) { $0 << 8 | Int($1) }
        guard n >= WifiFile.tag, n <= WifiFile.chunk + WifiFile.tag else { throw WifiFile.Failure.frame }
        let d = try await exactly(n)
        defer { got += 1 }
        return try WifiFile.open(key, 1 - side, got, d)
    }

    /// The file from `start` on; returns once the Android phone stored it. `rest` says when to wait (a call).
    /// `sum`: both phones said so; the SHA-256 of the whole file follows it.
    public func send(_ file: URL, size: Int, from start: Int = 0, sum: Bool = false, rest: () async -> Bool = { false }, progress: (Int) async -> Void = { _ in }) async throws {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var hash = SHA256()
        if sum {
            var seen = 0
            while seen < start {
                guard let d = try h.read(upToCount: min(WifiFile.chunk, start - seen)), !d.isEmpty else { throw WifiFile.Failure.size }
                hash.update(data: d); seen += d.count
            }
        } else if start > 0 { try h.seek(toOffset: UInt64(start)) }
        var at = start
        while at < size {
            while await rest() { try await write(Data()); try await Task.sleep(nanoseconds: WifiFile.rest) }
            guard let d = try h.read(upToCount: min(WifiFile.chunk, size - at)), !d.isEmpty else { throw WifiFile.Failure.size }
            try await write(d); at += d.count
            if sum { hash.update(data: d) }
            await progress(at)
        }
        if sum { try await write(Data(hash.finalize())) }
        guard try await read() == Data("ok".utf8) else { throw WifiFile.Failure.notStored }
    }

    /// What is missing of `size` bytes into the file at `file`, after the `start` bytes it has; the caller keeps it and
    /// then says `stored`.
    public func receive(into file: URL, size: Int, from start: Int = 0, sum: Bool = false, progress: (Int) async -> Void = { _ in }) async throws {
        if start == 0 { guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw WifiFile.Failure.notStored } }
        let h = try FileHandle(forWritingTo: file)
        defer { try? h.close() }
        try h.seek(toOffset: UInt64(start))
        var at = start
        while at < size {
            let d = try await read()
            guard at + d.count <= size else { throw WifiFile.Failure.size }
            try h.write(contentsOf: d); at += d.count
            await progress(at)
        }
        guard sum else { return }
        let want = try await read(), back = try FileHandle(forReadingFrom: file)
        defer { try? back.close() }
        var hash = SHA256()
        while let d = try back.read(upToCount: WifiFile.chunk), !d.isEmpty { hash.update(data: d) }
        // The next try starts from the beginning.
        guard want == Data(hash.finalize()) else { try? FileManager.default.removeItem(at: file); throw WifiFile.Failure.damaged }
    }
    public func stored() async throws { try await write(Data("ok".utf8)) }
}

/// This iPhone's end: one port for one file. A caller that knows the key and the file's id is handed to `onPipe`.
public final class WifiDoor: @unchecked Sendable {
    public let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    public private(set) var port = 0
    private let f: String, listener: NWListener, q = DispatchQueue(label: "register.door")
    private let lock = NSLock()
    private var early: WifiPipe?, taker: ((WifiPipe) -> Void)?
    /// A caller that came before anybody asked waits here.
    var onPipe: ((WifiPipe) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return taker }
        set { lock.lock(); taker = newValue; let p = early; early = nil; lock.unlock(); if let p, let newValue { newValue(p) } }
    }

    /// Nil when this iPhone cannot listen.
    public static func open(_ f: String) async -> WifiDoor? {
        guard let d = WifiDoor(f) else { return nil }
        return await d.start() ? d : nil
    }

    private init?(_ f: String) {
        guard let l = try? NWListener(using: .tcp, on: .any) else { return nil }
        self.f = f; listener = l
    }

    private func start() async -> Bool {
        await withCheckedContinuation { done in
            var told = false   // on `q` only
            func tell(_ v: Bool) { if !told { told = true; done.resume(returning: v) } }
            listener.newConnectionHandler = { [weak self] c in self?.came(c) }
            listener.stateUpdateHandler = { [weak self] s in
                switch s {
                case .ready: self?.port = Int(self?.listener.port?.rawValue ?? 0); tell(true)
                case .failed, .cancelled: tell(false)
                default: break
                }
            }
            listener.start(queue: q)
            q.asyncAfter(deadline: .now() + 3) { tell(false) }
        }
    }

    private func came(_ c: NWConnection) {
        c.start(queue: q)
        let pipe = WifiPipe(c, key: SymmetricKey(data: key), side: WifiFile.iPhone)
        Task {
            guard let said = try? await pipe.read(), said == Data(f.utf8) else { pipe.close(); return }   // somebody else on the Wi-Fi
            hand(pipe)
        }
    }

    private func hand(_ pipe: WifiPipe) {
        lock.lock()
        let t = taker
        if t == nil { early = pipe }
        lock.unlock()
        t?(pipe)
    }

    public func close() { listener.cancel() }

    /// This iPhone's own address on the Wi-Fi.
    public static var addresses: [String] {
        var first: UnsafeMutablePointer<ifaddrs>?, out: [String] = []
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        for p in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let i = p?.pointee, let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), String(cString: i.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { out.append(String(cString: host)) }
        }
        return out
    }
}
