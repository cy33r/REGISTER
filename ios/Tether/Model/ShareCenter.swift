import AVFoundation
import SwiftUI
import TetherCore
import UserNotifications

/// REGISTER: files to and from the Android phone, and its voicemail (ShareExtension in TetherCore).
@MainActor
final class ShareCenter: ObservableObject {
    static let shared = ShareCenter()

    struct Voice: Identifiable, Equatable { let url: URL; let number: String; let date: Date; var id: URL { url } }
    enum Way { case looking, wifi, bluetooth }
    struct Going: Equatable { let f: String; let name: String; let part: Double; var way = Way.looking }
    private struct Out { let f = UUID().uuidString.lowercased(); let name: String; let url: URL; let size: Int }

    let share = ShareExtension()
    @Published private(set) var linked = false
    @Published private(set) var going: Going?
    @Published private(set) var files: [URL] = []
    @Published private(set) var voices: [Voice] = []
    /// Not played yet.
    @Published private(set) var fresh: Set<String>
    /// The Android phone's voicemail as it last said; nil until it answered (or an older build).
    @Published private(set) var voicemail: ShareExtension.Voicemail?
    private var ticking: Task<Void, Never>?
    private var outbox: [Out] = []
    private var sender: Task<Void, Never>?
    private var wifiRun: Task<Wifi, Never>?
    /// Turned on before there was a greeting: on as soon as the ready one is over there.
    private var turnOn = false
    private static let freshKey = "register.voicemail.new"

    private static func folder(_ name: String) -> URL {
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
        return dir
    }
    private static let filesFolder = folder("Files"), voiceFolder = folder("Voicemail")

    private init() {
        fresh = Set(UserDefaults.standard.stringArray(forKey: Self.freshKey) ?? [])
        // The link and its extensions run on the main thread (AppModel).
        share.accepts = { o in o.kind == "file" || o.kind == "voicemail" ? nil : "kind" }
        share.onFile = { [weak self] o, d in MainActor.assumeIsolatedCompat { self?.came(o, d) } }
        share.progress = { [weak self] o, sent, err in MainActor.assumeIsolatedCompat { self?.moved(o, sent, err) } }
        share.voicemail = { [weak self] v in MainActor.assumeIsolatedCompat { self?.voicemail = v } }
        share.onWifi = { [weak self] w, answer in MainActor.assumeIsolatedCompat { self?.fetch(w, answer) } }
        share.linked = { [weak self] up in
            MainActor.assumeIsolatedCompat {
                self?.linked = up
                if up { self?.share.setVoicemail(); self?.watch() }
            }
        }
        reload()
    }

    func reload() {
        let fm = FileManager.default
        let all = (try? fm.contentsOfDirectory(at: Self.filesFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func when(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        files = all.sorted { when($0) > when($1) }
        voices = ((try? fm.contentsOfDirectory(at: Self.voiceFolder, includingPropertiesForKeys: nil)) ?? []).compactMap { u in
            let p = u.deletingPathExtension().lastPathComponent.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard u.pathExtension == "wav", let ms = p.first.flatMap(Int64.init) else { return nil }
            return Voice(url: u, number: p.count > 1 ? p[1] : "", date: Date(millis: ms))
        }.sorted { $0.date > $1.date }
    }

    // MARK: to the Android phone

    /// `file` is this app's own copy: it goes once it is sent.
    func send(name: String, file: URL) {
        guard linked else { AppModel.shared.lastError = String(localized: "The Android phone is not connected."); drop(file); return }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { AppModel.shared.lastError = String(localized: "The file could not be read."); drop(file); return }
        outbox.append(Out(name: name, url: file, size: size))
        if going == nil { going = Going(f: outbox[0].f, name: name, part: 0) }
        guard sender == nil else { return }
        sender = Task {
            UIApplication.shared.isIdleTimerDisabled = true
            while let next = outbox.first {
                await kept { await deliver(next) }
                drop(next.url)
                outbox.removeAll { $0.f == next.f }
            }
            UIApplication.shared.isIdleTimerDisabled = false
            going = nil; sender = nil
        }
    }

    /// Straight over Wi-Fi, else (up to 10 MB) over Bluetooth. Broken off in the middle (iOS stops an app that was left for
    /// a while), it goes on where it stopped once the app is back.
    private func deliver(_ o: Out) async {
        var how = Wifi.none, far = 0.0, stuck = 0
        repeat {
            if how == .broke {
                while waits(o), !linked || !AppModel.shared.appActive { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard waits(o) else { return }
            }
            if going?.f != o.f { going = Going(f: o.f, name: o.name, part: 0) }
            let run = Task { await overWifi(o) }
            wifiRun = run
            let now = await run.value
            wifiRun = nil
            guard waits(o) else { return }   // cancelled
            // No way after a part of it went: the Wi-Fi is just coming back.
            how = now == .none && far > 0 ? .broke : now
            let part = going?.f == o.f ? going?.part ?? 0 : 0
            if part > far { far = part; stuck = 0 } else { stuck += 1 }
        } while how == .broke && stuck < 4
        if how == .sent { AppModel.shared.flash(String(localized: "Sent to the Android phone")); return }
        guard o.size <= ShareExtension.maxSize else {
            AppModel.shared.lastError = how == .none ? String(localized: "For a file over 10 MB both phones must be on the same Wi-Fi.")
                : String(localized: "The file was not sent.")
            return
        }
        guard let d = try? Data(contentsOf: o.url) else { return }
        going = Going(f: o.f, name: o.name, part: 0, way: .bluetooth)
        put(ShareExtension.Offer(f: o.f, name: o.name, size: d.count, kind: "file"), d)
        while share.busy { try? await Task.sleep(nanoseconds: 500_000_000) }
    }

    /// Not cancelled.
    private func waits(_ o: Out) -> Bool { outbox.contains { $0.f == o.f } }

    private enum Wifi { case sent, none, broke }

    private func overWifi(_ o: Out) async -> Wifi {
        let door = await WifiDoor.open(o.f)
        defer { door?.close() }
        var ask = ShareExtension.Wifi(f: o.f, name: o.name, size: o.size, dir: "up")
        ask.sum = true
        tell(door, in: &ask)
        let place: ShareExtension.Wifi? = await withCheckedContinuation { c in
            var told = false
            func tell(_ w: ShareExtension.Wifi?) { if !told { told = true; c.resume(returning: w) } }
            share.askWifi(ask) { tell($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { tell(nil) }
        }
        guard let place, place.ok != false else {
            AppEvents.shared.add("file: no Wi-Fi way (\(place == nil ? "no answer" : "the Android phone has no Wi-Fi"))"); return .none
        }
        guard let pipe = await meet(place, door) else { return .none }
        defer { pipe.close() }
        let from = min(max(0, place.at ?? 0), o.size)
        do {
            try await pipe.send(o.url, size: o.size, from: from, sum: place.sum == true, rest: { await self.share.resting }) { at in await self.at(o.f, o.name, at, o.size) }
            AppEvents.shared.add("file sent over Wi-Fi: \(o.size / 1024) KB\(from > 0 ? ", went on at \(from / 1024) KB" : "")")
            return .sent
        } catch { AppEvents.shared.add("file over Wi-Fi broke off: \(error)"); return .broke }
    }

    private func tell(_ door: WifiDoor?, in w: inout ShareExtension.Wifi) {
        let mine = WifiDoor.addresses
        guard let door, !mine.isEmpty else { return }
        w.addrs = mine; w.port = door.port; w.key = door.key
    }

    private func meet(_ w: ShareExtension.Wifi, _ door: WifiDoor?) async -> WifiPipe? {
        let pipe = await WifiPipe.meet(w.f, door: door, hosts: w.addrs ?? [], port: w.port ?? 0, key: w.key ?? Data(), seconds: 12)
        if pipe == nil { AppEvents.shared.add("file: no way over Wi-Fi (own door \(door != nil && !WifiDoor.addresses.isEmpty), theirs \(w.addrs?.count ?? 0))") }
        return pipe
    }

    /// iOS lets what was started run on for a while after the app is left, and ends an app that does not say when it is over.
    private func kept<T>(_ work: () async -> T) async -> T {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
        id = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolatedCompat { end() } }
        defer { end() }
        return await work()
    }

    private func at(_ f: String, _ name: String, _ n: Int, _ size: Int) {
        let part = Double(n) / Double(size)
        if let g = going, g.f == f, part - g.part < 0.01, part < 1 { return }
        going = Going(f: f, name: name, part: part, way: .wifi)
    }

    private func drop(_ u: URL) { try? FileManager.default.removeItem(at: u) }

    /// The Android phone has a file for this iPhone.
    private func fetch(_ w: ShareExtension.Wifi, _ answer: @escaping (ShareExtension.Wifi) -> Void) {
        guard w.dir == "down", let size = w.size, size > 0 else { answer(.init(f: w.f, ok: false)); return }
        Task {
            await kept {
                let name = w.name ?? "file"
                // Kept when it breaks off: the next try goes on from there.
                let part = FileManager.default.temporaryDirectory.appendingPathComponent("part-" + w.f.filter { $0.isLetter || $0.isNumber || $0 == "-" })
                var have = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int) ?? 0
                if have > size { drop(part); have = 0 }
                let door = await WifiDoor.open(w.f)
                defer { door?.close() }
                var reply = ShareExtension.Wifi(f: w.f, ok: true)
                reply.at = have; reply.sum = true
                tell(door, in: &reply)
                answer(reply)
                guard let pipe = await meet(w, door) else { return }
                defer { pipe.close() }
                do {
                    try await pipe.receive(into: part, size: size, from: have, sum: w.sum == true) { at in await self.at(w.f, name, at, size) }
                    let url = place(name)
                    try FileManager.default.moveItem(at: part, to: url)
                    try? await pipe.stored()
                    arrived(url, w.f)
                } catch { AppEvents.shared.add("file from the Android phone broke off: \(error)") }
                if going?.f == w.f { going = nil }
            }
        }
    }

    // MARK: the voicemail's greeting

    enum GreetingKind: String { case ready, file, own }
    /// Which one the Android phone has (as chosen here).
    @Published private(set) var greetingKind = GreetingKind(rawValue: UserDefaults.standard.string(forKey: "register.greeting") ?? "")
    private var greetingSent: GreetingKind?
    /// The greeting chosen last, to listen to.
    static var greetingFile: URL { voiceFolder.appendingPathComponent("greeting.wave") }
    var hasGreeting: Bool { FileManager.default.fileExists(atPath: Self.greetingFile.path) }

    /// On without a greeting takes the ready one first.
    func setVoicemail(on: Bool) {
        turnOn = on && voicemail?.greeting != true
        if turnOn { useReadyGreeting() } else { share.setVoicemail(.init(on: on)) }
    }

    func useReadyGreeting() {
        guard let u = Bundle.main.url(forResource: "greeting-fa", withExtension: "ulaw"), let d = try? Data(contentsOf: u) else { return }
        send(greeting: d, .ready)
    }

    func useGreeting(file: URL, _ kind: GreetingKind) {
        Task {
            let d = await Task.detached { GreetingSound.ulaw(file) }.value
            if let d { send(greeting: d, kind) }
            else { AppModel.shared.lastError = kind == .own ? String(localized: "The greeting is too short.") : String(localized: "This sound could not be used. Choose one of at least a second.") }
        }
    }

    private func send(greeting d: Data, _ kind: GreetingKind) {
        guard linked else { AppModel.shared.lastError = String(localized: "The Android phone is not connected."); return }
        try? PhoneSound.wav(d).write(to: Self.greetingFile)
        greetingSent = kind
        put(ShareExtension.Offer(name: "greeting", size: d.count, kind: "greeting"), d)
    }

    func cancel() {
        guard let g = going else { return }
        outbox.removeAll { $0.f == g.f }
        wifiRun?.cancel(); share.cancel(g.f); going = nil
    }

    private func put(_ o: ShareExtension.Offer, _ d: Data) {
        if going == nil { going = Going(f: o.f, name: o.name, part: 0, way: .bluetooth) }
        share.send(o, d)
        watch()
    }

    /// Runs only while something is on its way.
    private func watch() {
        guard ticking == nil, share.busy else { return }
        ticking = Task { [weak self] in
            while let self, self.share.busy, self.linked { try? await Task.sleep(nanoseconds: 1_000_000_000); self.share.tick() }
            self?.ticking = nil
        }
    }

    private func moved(_ o: ShareExtension.Offer, _ sent: Int, _ err: String?) {
        if let err {
            going = nil; turnOn = false
            AppEvents.shared.add("file to the Android phone failed: \(err)")
            AppModel.shared.lastError = String(localized: "The file was not sent.")
        } else if sent >= o.size {
            going = nil
            if o.kind == "greeting" {
                greetingKind = greetingSent
                UserDefaults.standard.set(greetingSent?.rawValue, forKey: "register.greeting")
                share.setVoicemail(turnOn ? .init(on: true) : .init()); turnOn = false
                AppModel.shared.flash(String(localized: "Greeting saved"))
            } else { AppModel.shared.flash(String(localized: "Sent to the Android phone")) }
        } else { going = Going(f: o.f, name: o.name, part: Double(sent) / Double(o.size), way: .bluetooth) }
    }

    // MARK: from the Android phone

    private func came(_ o: ShareExtension.Offer, _ d: Data) {
        if o.kind == "voicemail" {
            let num = PhoneNumber.digits(o.meta?.num ?? ""), ms = o.meta?.date ?? Int64(Date().timeIntervalSince1970 * 1000)
            let url = Self.voiceFolder.appendingPathComponent("\(ms)_\(num).wav")
            guard !FileManager.default.fileExists(atPath: url.path), (try? PhoneSound.wav(d).write(to: url)) != nil else { return }
            setFresh(fresh.union([url.lastPathComponent]))
            reload()
            notify(id: "voicemail-\(ms)", title: String(localized: "New voicemail"), body: AppModel.shared.displayName(o.meta?.num ?? ""), page: .voicemail)
            return
        }
        let url = place(o.name)
        guard (try? d.write(to: url)) != nil else { return }
        arrived(url, o.f)
    }

    /// The name only, never a path; a second file of one name gets a number.
    private func place(_ given: String) -> URL {
        let clean = String((given as NSString).lastPathComponent.filter { $0 != "/" && $0 != "\0" }.drop { $0 == "." }.prefix(120))
        let name = (clean.isEmpty ? "file" : clean) as NSString
        var url = Self.filesFolder.appendingPathComponent(name as String), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            let ext = name.pathExtension
            url = Self.filesFolder.appendingPathComponent("\(name.deletingPathExtension) \(n)" + (ext.isEmpty ? "" : ".\(ext)")); n += 1
        }
        return url
    }

    private func arrived(_ url: URL, _ f: String) {
        reload()
        notify(id: "file-\(f)", title: String(localized: "File from the Android phone"), body: url.lastPathComponent, page: .files)
    }

    private func notify(id: String, title: String, body: String, page: Router.Page) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default; c.userInfo = ["page": page.rawValue]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    private func setFresh(_ s: Set<String>) { fresh = s; UserDefaults.standard.set(Array(s), forKey: Self.freshKey) }
    func isFresh(_ v: Voice) -> Bool { fresh.contains(v.url.lastPathComponent) }
    func heard(_ v: Voice) { if isFresh(v) { setFresh(fresh.subtracting([v.url.lastPathComponent])) } }
    func delete(_ u: URL) { try? FileManager.default.removeItem(at: u); setFresh(fresh.subtracting([u.lastPathComponent])); reload() }
}

/// The voicemail's greeting in the owner's own voice.
@MainActor
final class GreetingRecorder: NSObject, ObservableObject {
    @Published private(set) var since: Date?
    @Published private(set) var recorded: URL?
    private var recorder: AVAudioRecorder?
    static let longest: TimeInterval = 30
    private static let url = FileManager.default.temporaryDirectory.appendingPathComponent("greeting.wav")

    func start() async {
        guard AppModel.shared.callScreen == nil, since == nil else { return }
        let ok = await withCheckedContinuation { c in AVAudioSession.sharedInstance().requestRecordPermission { c.resume(returning: $0) } }
        guard ok else { AppModel.shared.lastError = String(localized: "The microphone is off for REGISTER."); return }
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try? AVAudioSession.sharedInstance().setActive(true)
        guard let r = try? AVAudioRecorder(url: Self.url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]), r.record() else { return }
        recorder = r; recorded = nil; since = Date()
        let begun = since
        Task { try? await Task.sleep(nanoseconds: UInt64(Self.longest * 1e9)); if self.since == begun { self.stop() } }
    }

    func stop() {
        guard let r = recorder else { return }
        r.stop(); recorder = nil; since = nil; recorded = Self.url
        if AppModel.shared.callScreen == nil { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}

/// Any sound file iOS reads as a greeting: mono, 8 kHz µ-law, half a minute at most.
enum GreetingSound {
    static let longest = 30

    /// Nil when it cannot be read or is under a second.
    static func ulaw(_ url: URL) -> Data? {
        guard let f = try? AVAudioFile(forReading: url),
              let to = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(PhoneSound.rate), channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: f.processingFormat, to: to) else { return nil }
        conv.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        var out = Data(), ended = false
        while out.count < longest * PhoneSound.rate {
            guard let b = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 4096) else { return nil }
            var err: NSError?
            let state = conv.convert(to: b, error: &err) { n, status in
                guard !ended, let i = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n), (try? f.read(into: i, frameCount: n)) != nil, i.frameLength > 0 else {
                    ended = true; status.pointee = .endOfStream; return nil
                }
                status.pointee = .haveData
                return i
            }
            if let p = b.int16ChannelData { for i in 0..<Int(b.frameLength) { out.append(G711.encode(p[0][i])) } }
            if state == .endOfStream || state == .error || (state == .inputRanDry && ended) || (b.frameLength == 0 && ended) { break }
        }
        return out.count >= PhoneSound.rate ? out.prefix(longest * PhoneSound.rate) : nil
    }
}
