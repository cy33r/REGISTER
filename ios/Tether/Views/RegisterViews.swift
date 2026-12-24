import AVFoundation
import MessageUI
import Perception
import SwiftUI
import TetherCore
import UserNotifications

// REGISTER: the screens and rows of 1.5.0 that Tether does not have.

/// Before an emergency number is dialed through the Android phone (RootView).
struct EmergencyQuestion: ViewModifier {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let req = router.emergencyRequest
            content.confirmationDialog(
                req.map { String(localized: "\($0.number) is an emergency number") } ?? "",
                isPresented: Binding(get: { req != nil }, set: { if !$0 { router.emergencyRequest = nil } }),
                titleVisibility: .visible, presenting: req
            ) { r in
                Button("Call with this iPhone") {
                    if let u = URL(string: "tel:\(PhoneNumber.digits(r.number))") { UIApplication.shared.open(u) }
                }
                Button("Through REGISTER (hang up on Android)") { model.dial(r.number, sub: r.sub, confirmed: true) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Use this iPhone's own phone app, or the Android phone. A call through REGISTER cannot be ended from the iPhone: you have to hang up on the Android phone.")
            }
        }
    }
}

/// Apple's own message sheet: goes out as an iMessage from this iPhone, not through the Android phone's SIM.
struct IMessageSheet: UIViewControllerRepresentable {
    let to: String
    let text: String
    let done: (Bool) -> Void

    static var available: Bool { MFMessageComposeViewController.canSendText() }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let c = MFMessageComposeViewController()
        c.recipients = [PhoneNumber.international(to)]
        c.body = text
        c.messageComposeDelegate = context.coordinator
        return c
    }

    func updateUIViewController(_ c: MFMessageComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done) }

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let done: (Bool) -> Void
        init(_ done: @escaping (Bool) -> Void) { self.done = done }
        func messageComposeViewController(_ c: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            done(result == .sent)
        }
    }
}

/// Messages › Spam.
struct SpamView: View {
    @Environment(\.appModel) private var model
    let open: (Int64) -> Void

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let list = model.spamConversations
        List {
            Section {
                ForEach(list) { c in
                    Button { open(c.thread) } label: { ConversationRow(conversation: c) }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button { model.markSpam(c.address, false) } label: { Label("Not Spam", systemImage: "tray.and.arrow.up") }.tint(Look.on)
                        }
                        .contextMenu {
                            Button { model.markSpam(c.address, false) } label: { Label("Not Spam", systemImage: "tray.and.arrow.up") }
                        }
                }
            } footer: {
                if !list.isEmpty { JustifiedText("These texts come without a sound and are never deleted. Swipe one to move it back to Messages.") }
            }
        }
        .listStyle(.insetGrouped)
        .lookList()
        .overlay { if list.isEmpty { EmptyStateView("No Spam", systemImage: "xmark.bin") } }
        .navigationTitle("Spam")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SpamSection: View {
    @Environment(\.appModel) private var model
    var body: some View {
        WithPerceptionTracking {
            Section {
                Toggle(isOn: Binding(get: { model.spamFilterOn }, set: { model.spamFilterOn = $0 })) {
                    Label("Filter advertising texts", systemImage: "xmark.bin")
                }.tint(Look.on)
            } footer: {
                JustifiedText("Advertising goes to Messages › Spam without a sound. It is judged on this iPhone, without the internet. Contacts, codes and bank texts never go there, and nothing is deleted.")
            }
        }
    }
}

/// Plays one recording at a time.
@MainActor
final class RecordingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playing: URL?
    private var player: AVAudioPlayer?

    func toggle(_ url: URL) {
        if playing == url { stop(); return }
        stop()
        guard AppModel.shared.callScreen == nil else { return }   // the call has the sound
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.delegate = self
        player = p
        if p.play() { playing = url }
    }

    func stop() {
        guard player != nil else { return }
        player?.stop(); player = nil; playing = nil
        if AppModel.shared.callScreen == nil { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

/// Link › Call recordings.
struct RecordingsView: View {
    @Environment(\.appModel) private var model
    @StateObject private var player = RecordingPlayer()
    @State private var items = CallRecorder.items()

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        List {
            Section {
                ForEach(items) { r in
                    HStack(spacing: 14) {
                        Button { player.toggle(r.url) } label: {
                            Image(systemName: player.playing == r.url ? "stop.circle.fill" : "play.circle.fill").font(.system(size: 34))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(player.playing == r.url ? Text("Stop") : Text("Play"))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.displayName(r.number)).font(.v(.body).weight(.semibold)).lineLimit(1)
                            Text(r.date.formatted(Fa.style(date: .abbreviated, time: .shortened))).font(.v(.caption)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ShareLink(item: r.url) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            if player.playing == r.url { player.stop() }
                            CallRecorder.delete(r)
                            items.removeAll { $0.id == r.id }
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            } footer: {
                if !items.isEmpty { JustifiedText("Recordings stay on this iPhone only. Deleting REGISTER deletes them too.") }
            }
        }
        .lookList()
        .overlay { if items.isEmpty { EmptyStateView("No Recordings", systemImage: "waveform") } }
        .navigationTitle("Call recordings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { items = CallRecorder.items() }
        .onDisappear { player.stop() }
        .onChangeCompat(of: model.callScreen?.uuid) { u in if u != nil { player.stop() } }
    }
}

/// Link's first card: everything works, or what to do about what does not, in plain words.
struct HealthSection: View {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router
    @State private var notificationsOff = false

    private struct Problem: Identifiable { let icon: String; let text: LocalizedStringKey; var settings = false; var id: String { icon } }

    private var problems: [Problem] {
        var out: [Problem] = []
        switch model.linkState {
        case .connected: break
        case .poweredOff: out.append(Problem(icon: "antenna.radiowaves.left.and.right.slash", text: "Bluetooth is off. Turn it on in Settings › Bluetooth."))
        case .unauthorized: out.append(Problem(icon: "hand.raised", text: "REGISTER may not use Bluetooth. Allow it in Settings.", settings: true))
        default: out.append(Problem(icon: "iphone.slash", text: "The Android phone is not connected. Bring it closer and check that its Bluetooth is on."))
        }
        if notificationsOff { out.append(Problem(icon: "bell.slash", text: "Notifications are off, so new texts are not announced.", settings: true)) }
        if CallAudioRows.microphoneDenied() { out.append(Problem(icon: "mic.slash", text: "The microphone is off for REGISTER, so callers cannot hear you.", settings: true)) }
        if let s = model.liveStatus, model.linkState.isConnected {
            if !s.dialer { out.append(Problem(icon: "phone.circle", text: "On the Android phone, make REGISTER the default phone app.")) }
            if s.helper.state != "running" && !s.helper.audioUnavailable {
                out.append(Problem(icon: "speaker.slash", text: "Call audio is not ready. Connect the Android phone to Wi-Fi for a moment and open REGISTER there."))
            }
            if s.battery <= 15 && !s.charging { out.append(Problem(icon: "battery.25", text: "The Android phone's battery is low. Charge it.")) }
        }
        return out
    }

    var body: some View {
        WithPerceptionTracking {
            let list = problems
            let up = model.linkState.isConnected
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    BridgeView(linked: up, moving: router.tab == .link)
                    HStack {
                        Text("iPhone")
                        Spacer()
                        Text(verbatim: up ? "\(model.peerName) · \(Fa.number(model.status?.battery ?? 0))" + (AppLang.isFa ? "٪" : "%") : model.peerName)
                    }
                    .font(.v(.footnote).weight(.semibold)).foregroundStyle(Look.heroMuted).lineLimit(1)
                    Text(list.isEmpty ? "Everything works" : up ? "Something needs a look" : "Not connected")
                        .font(.v(.title2).weight(.bold)).foregroundStyle(.white)
                    if list.isEmpty {
                        Text("Calls, texts and sound are ready.").font(.v(.subheadline)).foregroundStyle(Look.heroMuted)
                    }
                    ForEach(list) { p in
                        VStack(alignment: .leading, spacing: 4) {
                            Label { Text(p.text).font(.v(.subheadline)) } icon: { Image(systemName: p.icon).foregroundStyle(Look.mint) }
                                .foregroundStyle(.white)
                            if p.settings, let u = URL(string: UIApplication.openSettingsURLString) {
                                Link("Open Settings", destination: u).font(.v(.footnote).weight(.semibold)).tint(Look.mint)
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
                .listRowBackground(Look.hero)
            }
            .accessibilityIdentifier("link.health")
            .task(id: model.appActive) {
                notificationsOff = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
            }
        }
    }
}
