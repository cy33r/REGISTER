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
    @State private var recording = false

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        List {
            if let v = center.voicemail {
                Section {
                    Toggle(isOn: Binding(get: { v.on == true }, set: { center.share.setVoicemail(.init(on: $0)) })) { Text("Voicemail") }
                        .disabled(v.greeting != true || !center.linked)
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
                    if let since = recorder.since {
                        TimelineView(.periodic(from: since, by: 1)) { t in
                            Button { recorder.stop() } label: {
                                Label { Text("Stop") + Text(verbatim: "  " + Fa.duration(max(0, Int(t.date.timeIntervalSince(since))))) } icon: { Image(systemName: "stop.circle.fill") }
                            }
                            .foregroundStyle(Look.end)
                        }
                    } else {
                        Button { player.stop(); Task { await recorder.start() } } label: {
                            Label(v.greeting == true || recorder.recorded != nil ? "Record a new greeting" : "Record the greeting", systemImage: "mic.fill")
                        }
                        .accessibilityIdentifier("voicemail.record")
                    }
                    if let url = recorder.recorded, recorder.since == nil {
                        Button { player.toggle(url) } label: { Label(player.playing == url ? "Stop" : "Play", systemImage: player.playing == url ? "stop.fill" : "play.fill") }
                        Button {
                            if let d = recorder.ulaw() { center.sendGreeting(d) } else { model.lastError = String(localized: "The greeting is too short.") }
                        } label: { Label("Use this greeting", systemImage: "checkmark.circle.fill") }
                        .disabled(!center.linked)
                    }
                } header: { Text("Greeting") } footer: {
                    JustifiedText("Say that the message is recorded, for example: \u{201C}I cannot answer now. Please leave a message after the tone; it will be recorded.\u{201D}")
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
        .onDisappear { player.stop(); recorder.stop() }
        .onChangeCompat(of: model.callScreen?.uuid) { u in if u != nil { player.stop(); recorder.stop() } }
    }
}

/// Files sent and received between the two phones.
struct FilesView: View {
    @ObservedObject private var center = ShareCenter.shared
    @State private var choosing = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        List {
            Section {
                PhotosPicker(selection: $photo, matching: .any(of: [.images, .videos])) { Label("Send a photo or video", systemImage: "photo") }
                Button { choosing = true } label: { Label("Send a file", systemImage: "doc") }
                if let g = center.going {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) { Text(verbatim: g.name).font(.v(.subheadline)).lineLimit(1); ProgressView(value: g.part) }
                        Button { center.cancel() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.borderless).accessibilityLabel(Text("Cancel"))
                    }
                }
            } footer: {
                JustifiedText("Up to 10 MB, over Bluetooth, without Wi-Fi, so a large file takes a while. It waits while you are in a call. From the Android phone: Share, then Send to iPhone.")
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
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item]) { r in
            guard case .success(let u) = r else { return }
            let open = u.startAccessingSecurityScopedResource()
            defer { if open { u.stopAccessingSecurityScopedResource() } }
            // Looked at before it is read: a film of gigabytes must not land in memory.
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= ShareExtension.maxSize, let d = try? Data(contentsOf: u) else {
                AppModel.shared.lastError = String(localized: "The file must be under 10 MB."); return
            }
            center.send(name: u.lastPathComponent, d)
        }
        .onChangeCompat(of: photo) { item in
            guard let item else { return }
            photo = nil
            Task {
                guard let d = try? await item.loadTransferable(type: Data.self) else { return }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
                center.send(name: "IPHONE-\(f.string(from: Date())).\(ext)", d)
            }
        }
    }
}
