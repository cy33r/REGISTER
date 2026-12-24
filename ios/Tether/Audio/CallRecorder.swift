import AVFoundation
import Foundation
import TetherCore

/// REGISTER: records a call when the owner taps Record, into one file on this iPhone (not in its backup, never sent
/// anywhere by itself). Fed by CallAudio with what is heard and what the microphone sends; writes on its own queue.
final class CallRecorder: @unchecked Sendable {
    static let shared = CallRecorder()

    struct Item: Identifiable, Hashable {
        let url: URL
        let number: String
        let date: Date
        var id: URL { url }
    }

    private let q = DispatchQueue(label: "register.recorder", qos: .utility)
    private let lock = NSLock()
    private var on = false
    private var mixer = CallMixer()
    private var file: AVAudioFile?
    private var timer: DispatchSourceTimer?
    private var startedAt: UInt64 = 0
    private var written = 0

    private var recording: Bool { lock.lock(); defer { lock.unlock() }; return on }
    private func set(_ v: Bool) { lock.lock(); on = v; lock.unlock() }

    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Recordings", isDirectory: true)
        // Written while the iPhone is locked in a call: readable from the first unlock after a restart on.
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// Newest first. The file's name holds the time and the number.
    static func items() -> [Item] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "m4a" }.compactMap { u in
            let parts = u.deletingPathExtension().lastPathComponent.split(separator: "_", maxSplits: 1).map(String.init)
            guard let d = parts.first.flatMap({ stamp.date(from: $0) }) else { return nil }
            return Item(url: u, number: parts.count > 1 ? parts[1] : "", date: d)
        }.sorted { $0.date > $1.date }
    }

    static func delete(_ item: Item) { try? FileManager.default.removeItem(at: item.url) }

    func start(number: String) throws {
        guard !recording else { return }
        var url = Self.folder.appendingPathComponent("\(Self.stamp.string(from: Date()))_\(PhoneNumber.digits(number)).m4a")
        let f = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(CallMixer.rate), AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
        ], commonFormat: .pcmFormatInt16, interleaved: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? url.setResourceValues(v)
        q.async {
            self.mixer = CallMixer()
            self.file = f
            self.startedAt = DispatchTime.now().uptimeNanoseconds
            self.written = 0
            let t = DispatchSource.makeTimerSource(queue: self.q)
            t.schedule(deadline: .now() + 0.2, repeating: 0.2)
            t.setEventHandler { [weak self] in self?.write() }
            t.resume()
            self.timer = t
        }
        set(true)
    }

    /// Ends the recording; the file is complete when `done` runs (main queue).
    func stop(_ done: (() -> Void)? = nil) {
        guard recording else { return }
        set(false)
        q.async {
            self.write()
            self.timer?.cancel(); self.timer = nil
            self.file = nil   // closes it
            if let done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// What the far end said (audio queue).
    func far(_ pcm: [Int16], rate: Double) { if recording { q.async { self.mixer.pushFar(pcm, rate: Int(rate)) } } }
    /// What the microphone sends (audio queue).
    func near(_ pcm: [Int16], rate: Double) { if recording { q.async { self.mixer.pushNear(pcm, rate: Int(rate)) } } }

    /// As many samples as time has passed, so the recording is as long as the call part it holds.
    private func write() {
        guard let file else { return }
        let due = Int(Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1e9 * Double(CallMixer.rate)) - written
        guard due > 0 else { return }
        var left = due
        while left > 0 {
            let pcm = mixer.pull(min(left, CallMixer.rate))
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(pcm.count)),
                  let out = buf.int16ChannelData else { return }
            buf.frameLength = AVAudioFrameCount(pcm.count)
            pcm.withUnsafeBufferPointer { out[0].update(from: $0.baseAddress!, count: pcm.count) }
            do { try file.write(from: buf) } catch { NSLog("[recorder] %@", "\(error)") }
            left -= pcm.count
        }
        written += due
    }
}
