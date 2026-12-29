import AVFoundation
import SwiftUI
import TetherCore
import UserNotifications

/// REGISTER: files to and from the Android phone, and its voicemail (ShareExtension in TetherCore).
@MainActor
final class ShareCenter: ObservableObject {
    static let shared = ShareCenter()

    struct Voice: Identifiable, Equatable { let url: URL; let number: String; let date: Date; var id: URL { url } }
    struct Going: Equatable { let f: String; let name: String; let part: Double }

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

    func send(name: String, _ d: Data) {
        guard linked else { AppModel.shared.lastError = String(localized: "The Android phone is not connected."); return }
        guard !d.isEmpty, d.count <= ShareExtension.maxSize else { AppModel.shared.lastError = String(localized: "The file must be under 10 MB."); return }
        put(ShareExtension.Offer(name: name, size: d.count, kind: "file"), d)
    }

    func sendGreeting(_ ulaw: Data) { put(ShareExtension.Offer(name: "greeting", size: ulaw.count, kind: "greeting"), ulaw) }

    func cancel() { if let g = going { share.cancel(g.f); going = nil } }

    private func put(_ o: ShareExtension.Offer, _ d: Data) {
        if going == nil { going = Going(f: o.f, name: o.name, part: 0) }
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
            going = nil
            AppEvents.shared.add("file to the Android phone failed: \(err)")
            AppModel.shared.lastError = String(localized: "The file was not sent.")
        } else if sent >= o.size {
            going = nil
            if o.kind == "greeting" { share.setVoicemail(); AppModel.shared.flash(String(localized: "Greeting saved")) }
            else { AppModel.shared.flash(String(localized: "Sent to the Android phone")) }
        } else { going = Going(f: o.f, name: o.name, part: Double(sent) / Double(o.size)) }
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
        // The name only, never a path; a second file of one name gets a number.
        let clean = String((o.name as NSString).lastPathComponent.filter { $0 != "/" && $0 != "\0" }.drop { $0 == "." }.prefix(120))
        let name = (clean.isEmpty ? "file" : clean) as NSString
        var url = Self.filesFolder.appendingPathComponent(name as String), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            let ext = name.pathExtension
            url = Self.filesFolder.appendingPathComponent("\(name.deletingPathExtension) \(n)" + (ext.isEmpty ? "" : ".\(ext)")); n += 1
        }
        guard (try? d.write(to: url)) != nil else { return }
        reload()
        notify(id: "file-\(o.f)", title: String(localized: "File from the Android phone"), body: url.lastPathComponent, page: .files)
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

/// The voicemail's greeting in the owner's own voice, as the phone network carries sound (8 kHz).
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
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: PhoneSound.rate, AVNumberOfChannelsKey: 1,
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

    /// What was recorded, as µ-law; nil when it is too short to be a greeting.
    func ulaw() -> Data? {
        guard let u = recorded, let f = try? AVAudioFile(forReading: u, commonFormat: .pcmFormatInt16, interleaved: true),
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: b)) != nil, let p = b.int16ChannelData, Int(b.frameLength) >= 2 * PhoneSound.rate else { return nil }
        return Data((0..<Int(b.frameLength)).map { G711.encode(p[0][$0]) })
    }
}
