import Perception
import PhotosUI
import SwiftUI
import TetherCore
import UniformTypeIdentifiers

/// The Android phone's voicemail: messages, the greeting and when it answers.
struct VoicemailView: View {
    @Environment(\.appModel) private var model
    @ObservedObject private var center = ShareCenter.shared
    @StateObject private var player = RecordingPlayer()
    @StateObject private var recorder = GreetingRecorder()
    @State private var choosing = false

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        List {
            if let v = center.voicemail {
                Section {
                    Toggle(isOn: Binding(get: { v.on == true }, set: { center.setVoicemail(on: $0) })) { Text("Voicemail") }
                        .disabled(!center.linked)
                        .accessibilityIdentifier("voicemail.on")
                    Picker("Answers after", selection: Binding(get: { v.delay ?? 25 }, set: { center.share.setVoicemail(.init(delay: $0)) })) {
                        ForEach([15, 20, 25, 30], id: \.self) { s in Text("\(s) seconds").tag(s) }
                    }
                    .disabled(!center.linked)
                } footer: {
                    if v.ready == false { Label("Call audio is not ready on the Android phone, so the voicemail does not answer now.", systemImage: "exclamationmark.triangle") }
                    else { JustifiedText("When you do not answer, the Android phone plays your greeting and records the caller. Your carrier's own voicemail must be off or slower.") }
                }
                Section {
                    choice("Ready Persian greeting", "text.bubble", .ready) { center.useReadyGreeting() }
                    choice("Choose a sound file", "music.note", .file) { player.stop(); choosing = true }
                    if let since = recorder.since {
                        TimelineView(.periodic(from: since, by: 1)) { t in
                            Button { recorder.stop() } label: {
                                Label { Text("Stop") + Text(verbatim: "  " + Fa.duration(max(0, Int(t.date.timeIntervalSince(since))))) } icon: { Image(systemName: "stop.circle.fill") }
                            }
                            .foregroundStyle(Look.end)
                        }
                    } else {
                        choice("Record in my own voice", "mic", .own) { player.stop(); Task { await recorder.start() } }
                            .accessibilityIdentifier("voicemail.record")
                    }
                    if v.greeting == true, center.hasGreeting, recorder.since == nil {
                        let url = ShareCenter.greetingFile
                        Button { player.toggle(url) } label: {
                            Label(player.playing == url ? "Stop" : "Listen to the greeting", systemImage: player.playing == url ? "stop.fill" : "play.fill")
                        }
                    }
                } header: { Text("Greeting") } footer: {
                    JustifiedText("In your own greeting say that the message is recorded. Half a minute at most.")
                }
            } else {
                Section { Text(center.linked ? "Syncing…" : "The voicemail needs REGISTER 1.8 on the Android phone, connected.").foregroundStyle(.secondary) }
            }
            Section("Messages") {
                if center.voices.isEmpty { Text("No voicemail").foregroundStyle(.secondary) }
                ForEach(center.voices) { m in
                    HStack(spacing: 12) {
                        Circle().fill(center.isFresh(m) ? Look.accent : .clear).frame(width: 9, height: 9)
                        Button { center.heard(m); player.toggle(m.url) } label: {
                            Image(systemName: player.playing == m.url ? "stop.circle.fill" : "play.circle.fill").font(.system(size: 32))
                        }
                        .buttonStyle(.borderless).accessibilityLabel(player.playing == m.url ? Text("Stop") : Text("Play"))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.displayName(m.number)).font(.v(.body).weight(.semibold)).lineLimit(1)
                            Text(m.date.formatted(Fa.style(date: .abbreviated, time: .shortened))).font(.v(.subheadline)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        ShareLink(item: m.url) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                        if !m.number.isEmpty {
                            Button { player.stop(); model.call(m.number) } label: { Image(systemName: "phone.fill") }
                                .buttonStyle(.borderless).accessibilityLabel(Text("Call"))
                        }
                    }
                    .swipeActions { Button(role: .destructive) { if player.playing == m.url { player.stop() }; center.delete(m.url) } label: { Label("Delete", systemImage: "trash") } }
                }
            }
        }
        .lookList()
        .navigationTitle("Voicemail")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { center.share.setVoicemail() }
        .sheet(isPresented: $choosing) {
            FileChooser(types: [.audio], many: false) { files in
                choosing = false
                if let u = files.first { center.useGreeting(file: u, .file) }
            }
            .ignoresSafeArea()
        }
        .onChangeCompat(of: recorder.recorded) { u in if let u { center.useGreeting(file: u, .own) } }
        .onDisappear { player.stop(); recorder.stop() }
        .onChangeCompat(of: model.callScreen?.uuid) { u in if u != nil { player.stop(); recorder.stop() } }
    }
}

extension VoicemailView {
    /// A greeting to take, with a check on the one in use.
    private func choice(_ title: LocalizedStringKey, _ icon: String, _ kind: ShareCenter.GreetingKind, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack {
                Label(title, systemImage: icon)
                Spacer(minLength: 8)
                if center.voicemail?.greeting == true, center.greetingKind == kind {
                    Image(systemName: "checkmark").fontWeight(.semibold).accessibilityLabel(Text("In use"))
                }
            }
        }
        .disabled(!center.linked)
    }
}

/// Files sent and received between the two phones.
struct FilesView: View {
    @ObservedObject private var center = ShareCenter.shared
    @State private var choosing = false
    @State private var photo: PhotosPickerItem?
    @State private var loading = false

    var body: some View {
        List {
            Section {
                PhotosPicker(selection: $photo, matching: .any(of: [.images, .videos])) { Label("Send a photo or video", systemImage: "photo") }
                Button { choosing = true } label: { Label("Send a file", systemImage: "doc") }
                if loading { HStack(spacing: 10) { ProgressView(); Text("Preparing…").foregroundStyle(.secondary) } }
                if let g = center.going {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) { Text(verbatim: g.name).font(.v(.subheadline)).lineLimit(1); ProgressView(value: g.part)
                            Text(verbatim: g.way == .looking ? String(localized: "Looking for the way over Wi-Fi…")
                                : Fa.percent(Int(g.part * 100)) + " · " + (g.way == .wifi ? String(localized: "Over Wi-Fi") : String(localized: "Over Bluetooth")))
                                .font(.v(.caption)).foregroundStyle(.secondary)
                        }
                        Button { center.cancel() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.borderless).accessibilityLabel(Text("Cancel"))
                    }
                }
            } footer: {
                JustifiedText("With both phones on the same Wi-Fi a file of any size goes fast; without it, up to 10 MB over Bluetooth. It waits while you are in a call. From the Android phone: Share, then Send to iPhone.")
            }
            .disabled(!center.linked)
            Section("From the Android phone") {
                if center.files.isEmpty { Text("No files").foregroundStyle(.secondary) }
                ForEach(center.files, id: \.self) { u in
                    ShareLink(item: u) { Label { Text(verbatim: u.lastPathComponent).lineLimit(1) } icon: { Image(systemName: "doc.fill") } }
                        .swipeActions { Button(role: .destructive) { center.delete(u) } label: { Label("Delete", systemImage: "trash") } }
                }
            }
        }
        .lookList()
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { center.reload() }
        .sheet(isPresented: $choosing) {
            FileChooser { files in
                choosing = false
                for u in files { center.send(name: u.lastPathComponent, file: u) }
            }
            .ignoresSafeArea()
        }
        .onChangeCompat(of: photo) { item in
            guard let item else { return }
            photo = nil
            Task {
                loading = true
                defer { loading = false }
                guard let file = try? await item.loadTransferable(type: PickedMedia.self) else {
                    AppModel.shared.lastError = String(localized: "The file could not be read."); return
                }
                let ext = file.url.pathExtension.isEmpty ? item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg" : file.url.pathExtension
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
                center.send(name: "IPHONE-\(f.string(from: Date())).\(ext)", file: file.url)
            }
        }
    }
}

/// A photo or film as a file of its own, however large: never whole in memory.
private struct PickedMedia: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }
    private static func copy(_ r: ReceivedTransferredFile) throws -> PickedMedia {
        let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(r.file.pathExtension)
        try FileManager.default.copyItem(at: r.file, to: to)
        return PickedMedia(url: to)
    }
}

/// The Files app's own picker. iOS hands over copies, so a chosen file can always be read.
private struct FileChooser: UIViewControllerRepresentable {
    var types: [UTType] = [.item]
    var many = true
    let done: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let c = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        c.allowsMultipleSelection = many
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: ([URL]) -> Void
        init(_ done: @escaping ([URL]) -> Void) { self.done = done }
        func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls) }
        func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) { done([]) }
    }
}
