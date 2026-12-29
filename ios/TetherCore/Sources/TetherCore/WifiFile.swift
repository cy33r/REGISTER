import CryptoKit
import Foundation
import Network

/// REGISTER: one file straight between the two phones over the Wi-Fi both are on (or the Android phone's hotspot), any
/// size. The Android phone listens, this iPhone connects; the rules are written down in WifiFile.kt.
public enum WifiFile {
    public static let chunk = 64 * 1024
    public static let iPhone: UInt8 = 0, android: UInt8 = 1
    static let tag = 16
    /// Silence that ends a transfer; a waiting sender says so every `rest` seconds.
    static let silence: TimeInterval = 30, rest: UInt64 = 5_000_000_000

    public enum Failure: Error { case closed, frame, size, notStored }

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
    private let conn: NWConnection, key: SymmetricKey, side: UInt8
    private var sent: UInt64 = 0, got: UInt64 = 0

    init(_ conn: NWConnection, key: SymmetricKey, side: UInt8) { self.conn = conn; self.key = key; self.side = side }

    /// The Android phone at one of `hosts`, shown the file's id `f`; tries again until `seconds` are over (the first time
    /// iOS asks the owner for the local network, and nothing connects before the answer).
    public static func open(hosts: [String], port: Int, key: Data, f: String, seconds: TimeInterval, wifiOnly: Bool = true) async -> WifiPipe? {
        guard key.count == 32, let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        let until = Date().addingTimeInterval(seconds)
        while Date() < until, !Task.isCancelled {
            for h in hosts {
                guard let c = await connect(NWEndpoint.Host(h), p, seconds: min(5, max(1, until.timeIntervalSinceNow)), wifiOnly: wifiOnly) else { continue }
                let pipe = WifiPipe(c, key: SymmetricKey(data: key), side: WifiFile.iPhone)
                if (try? await pipe.write(Data(f.utf8))) != nil { return pipe }
                pipe.close()
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return nil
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

    /// The whole file; returns once the Android phone stored it. `rest` says when to wait (a call).
    public func send(_ file: URL, size: Int, rest: () async -> Bool = { false }, progress: (Int) async -> Void = { _ in }) async throws {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var at = 0
        while at < size {
            while await rest() { try await write(Data()); try await Task.sleep(nanoseconds: WifiFile.rest) }
            guard let d = try h.read(upToCount: min(WifiFile.chunk, size - at)), !d.isEmpty else { throw WifiFile.Failure.size }
            try await write(d); at += d.count
            await progress(at)
        }
        guard try await read() == Data("ok".utf8) else { throw WifiFile.Failure.notStored }
    }

    /// `size` bytes into a new file at `file`; the caller keeps it and then says `stored`.
    public func receive(into file: URL, size: Int, progress: (Int) async -> Void = { _ in }) async throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw WifiFile.Failure.notStored }
        let h = try FileHandle(forWritingTo: file)
        defer { try? h.close() }
        var at = 0
        while at < size {
            let d = try await read()
            guard at + d.count <= size else { throw WifiFile.Failure.size }
            try h.write(contentsOf: d); at += d.count
            await progress(at)
        }
    }
    public func stored() async throws { try await write(Data("ok".utf8)) }
}
