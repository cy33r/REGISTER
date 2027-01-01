import Perception
import SwiftUI
@_spi(TetherApp) import TetherCore

/// Full-screen call UI as the iPhone's own Phone app draws it: the time and the name on top, two rows of round controls
/// with the red End in the middle of the second. Actions go through CallKit so the system call state (lock screen,
/// Dynamic Island, AirPods buttons) stays in sync.
struct InCallView: View {
    @Environment(\.appModel) private var model
    #if DEBUG
    @State private var keypad = ProcessInfo.processInfo.arguments.contains("-TetherDemoKeypad")
    #else
    @State private var keypad = false
    #endif
    @State private var typed = ""
    @State private var askRecord = false

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        if let call = model.callScreen {
            VStack(spacing: 0) {
                header(call)
                Spacer(minLength: 12)
                Group {
                    if call.state == "ringing" {
                        incomingControls(call)
                    } else if keypad {
                        keypadControls(call)
                    } else {
                        controls(call)
                    }
                }
                .padding(.bottom, 28)
                // The buttons stand where the iPhone's do, in every language.
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.horizontal, 26)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { CallBackdrop(photo: model.photo(for: call.number)) }
            .foregroundStyle(.white)
            .preferredColorScheme(.dark)
            .animation(.easeInOut(duration: 0.2), value: keypad)
            .onChangeCompat(of: call.uuid) { _ in keypad = false; typed = "" }
            .alert("Record this call?", isPresented: $askRecord) {
                Button("Record") { model.toggleRecording() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Tell the other person first: recording without their knowledge may be against the law. The file stays on this iPhone only.")
            }
        }
    }

    private func leave() { model.showCallScreen = false; model.callScreenDismissed = true }

    private func header(_ call: CallScreen) -> some View {
        VStack(spacing: 6) {
            HStack {
                Button { leave() } label: {
                    Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Hide call screen"))
                .accessibilityIdentifier("incall.hide")
                Spacer()
            }
            HStack(spacing: 6) {
                if let sim = model.simName(call.sub) { Text(verbatim: sim); Text(verbatim: "·") }
                CallStatusText(call: call)
            }
            .font(.system(size: 19)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("incall.status")
            Group {
                if keypad && !typed.isEmpty {
                    Text(verbatim: typed).environment(\.layoutDirection, .leftToRight)
                } else {
                    Text(call.name ?? model.formatted(call.number))
                }
            }
            .font(.system(size: 36, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.5)
            if let since = model.recordingSince {
                TimelineView(.periodic(from: since, by: 1)) { ctx in
                    Label(Fa.duration(max(0, Int(ctx.date.timeIntervalSince(since)))), systemImage: "record.circle.fill")
                        .font(.v(.footnote).weight(.semibold).monospacedDigit()).foregroundStyle(.red)
                }
                .accessibilityIdentifier("incall.recording")
            }
            if CallAudioNotice.forCall(state: call.state, helper: model.status?.helper) == .needsWifi {
                // The Android phone's audio helper is down and cannot start without Wi-Fi: the call has no audio at all.
                Label("No call audio: turn on Wi-Fi on the Android phone for a moment.", systemImage: "speaker.slash.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(.yellow)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                    .accessibilityIdentifier("incall.noAudio")
            }
            if model.linkWeak, call.state == "active" {
                Label("Weak connection: keep the two phones close.", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .font(.v(.footnote).weight(.medium)).foregroundStyle(.yellow)
                    .multilineTextAlignment(.center).padding(.top, 4)
                    .accessibilityIdentifier("incall.weak")
            }
            if let w = model.micWarning, call.state != "ended" {
                // The other side cannot hear this iPhone (#14): say it where the call is, not only in the Link tab.
                Label(Microphone.text(w), systemImage: "mic.slash.fill")
                    .font(.v(.footnote).weight(.medium)).foregroundStyle(.yellow)
                    .multilineTextAlignment(.center).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }

    private func controls(_ call: CallScreen) -> some View {
        let live = call.state != "ended"
        let canHold = call.state == "active" || call.state == "holding"
        return VStack(spacing: 22) {
            HStack(alignment: .top, spacing: 0) {
                Group {
                    if call.routes.contains(where: { !$0.kind.isBuiltIn }) {
                        AudioRouteMenu(call: call) { model.calls.selectRoute($0) }
                    } else {
                        RoundControl(icon: "speaker.wave.3.fill", label: "Speaker", on: call.speaker) {
                            model.calls.setSpeaker(!call.speaker)
                        }
                        .accessibilityIdentifier("incall.speaker")
                    }
                }
                .disabled(!live)
                RoundControl(icon: model.recordingSince == nil ? "record.circle" : "stop.circle.fill", label: "Record", on: model.recordingSince != nil) {
                    if model.recordingSince == nil { askRecord = true } else { model.toggleRecording() }
                }
                .disabled(!live || (call.state != "active" && model.recordingSince == nil))
                .accessibilityIdentifier("incall.record")
                RoundControl(icon: "mic.slash.fill", label: "Mute", on: call.muted) { model.calls.setMuted(call.uuid, !call.muted) }
                    .disabled(!live)
                    .accessibilityIdentifier("incall.mute")
            }
            HStack(alignment: .top, spacing: 0) {
                // Hold and Contacts, as behind the iPhone's own "More".
                Menu {
                    Button { model.calls.setHeld(call.uuid, !call.held) } label: {
                        Label("Hold", systemImage: call.held ? "checkmark" : "pause.fill")
                    }
                    .disabled(!canHold)
                    .accessibilityIdentifier("incall.hold")
                    Button { model.calls.voiceAgain() } label: { Label("They Can't Hear Me", systemImage: "waveform.badge.exclamationmark") }
                        .disabled(call.state != "active")
                        .accessibilityIdentifier("incall.voiceAgain")
                    Button { leave(); Router.shared.tab = .contacts } label: { Label("Contacts", systemImage: "person.crop.circle") }
                        .accessibilityIdentifier("incall.contacts")
                } label: {
                    RoundFace(icon: call.held ? "pause.fill" : "ellipsis", label: call.held ? "Hold" : "More", on: call.held)
                }
                .buttonStyle(.plain)
                .disabled(!live)
                .accessibilityIdentifier("incall.more")
                endButton(call)
                RoundControl(icon: "circle.grid.3x3.fill", label: "Keypad", on: false) { keypad = true }
                    .disabled(!live)
                    .accessibilityIdentifier("incall.keypad")
            }
        }
    }

    /// During a busy / failure tone End stays: it stops the tone at once.
    private func endButton(_ call: CallScreen) -> some View {
        RoundControl(icon: "phone.down.fill", label: "End", on: false, color: Look.end) { model.calls.end(call.uuid) }
            .disabled(call.state == "ended" && call.endTone == nil)
            .accessibilityIdentifier("incall.end")
    }

    private func keypadControls(_ call: CallScreen) -> some View {
        VStack(spacing: 18) {
            KeypadPad(typed: $typed) { d in model.calls.dtmf(call.uuid, d) }
            HStack(alignment: .top, spacing: 0) {
                Color.clear.frame(maxWidth: .infinity).frame(height: RoundFace.size)
                endButton(call)
                Button { keypad = false } label: {
                    Text("Hide").font(.system(size: 17)).frame(maxWidth: .infinity).frame(height: RoundFace.size).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("incall.keypad.hide")
            }
        }
        .transition(.opacity)
    }

    private func incomingControls(_ call: CallScreen) -> some View {
        HStack(alignment: .top) {
            RoundControl(icon: "phone.down.fill", label: "Decline", on: false, color: Look.end) { model.calls.end(call.uuid) }
                .accessibilityIdentifier("incall.decline")
            Spacer(minLength: 40)
            RoundControl(icon: "phone.fill", label: "Accept", on: false, color: Look.on) { model.calls.answer(call.uuid) }
                .accessibilityIdentifier("incall.accept")
        }
        .padding(.bottom, 24)
    }
}

/// Behind the call: the contact's picture, soft and dark, or the plain slate of a call without one.
private struct CallBackdrop: View {
    let photo: String?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.34, green: 0.37, blue: 0.43), Color(red: 0.13, green: 0.14, blue: 0.17), Color(red: 0.05, green: 0.05, blue: 0.07)],
                           startPoint: .top, endPoint: .bottom)
            if let photo, let data = Data(base64Encoded: photo), let img = UIImage(data: data) {
                GeometryReader { geo in
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                        .blur(radius: 50, opaque: true).overlay(Color.black.opacity(0.45))
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// "calling…", "00:42", "on hold", "Call ended" – ticking once a second.
struct CallStatusText: View {
    let call: CallScreen

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(status(at: ctx.date)).monospacedDigit()
        }
    }

    private func status(at now: Date) -> String {
        switch call.state {
        case "dialing", "connecting": String(localized: "calling…")
        case "ringing": String(localized: "Incoming call")
        case "holding": String(localized: "On hold")
        case "ended":
            switch call.endTone {
            case .busy: String(localized: "Busy")
            case .congestion: String(localized: "Call failed")
            case nil: String(localized: "Call ended")
            }
        default:
            if let t = call.connectedAt {
                Fa.duration(Int(now.timeIntervalSince(t)))
            } else { "" }
        }
    }
}

/// The call's audio menu once a headset, car or other accessory is available (like the Phone app's "Audio"):
/// iPhone, Speaker and each accessory, with the current one checked. It follows routes chosen elsewhere.
struct AudioRouteMenu: View {
    let call: CallScreen
    let select: (String) -> Void

    static func icon(_ k: RouteKind) -> String {
        switch k {
        case .receiver: "iphone"
        case .speaker: "speaker.wave.3.fill"
        case .bluetooth: "headphones"
        case .car: "car.fill"
        case .wired: "headphones"
        case .usb: "cable.connector"
        case .airPlay: "airplayaudio"
        case .other: "speaker.wave.2.fill"
        }
    }

    var body: some View {
        let onAccessory = !call.route.isBuiltIn
        Menu {
            ForEach(call.routes) { r in
                Button { select(r.id) } label: {
                    if r.id == call.selectedRoute { Label(r.id == RouteOption.speakerID ? String(localized: "Speaker") : r.name, systemImage: "checkmark") }
                    else { Label(r.id == RouteOption.speakerID ? String(localized: "Speaker") : r.name, systemImage: Self.icon(r.kind)) }
                }
            }
        } label: {
            RoundFace(icon: Self.icon(call.route == .receiver ? .speaker : call.route), label: "Audio", on: onAccessory || call.speaker)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Audio"))
    }
}

/// A round control of the call screen: see-through, white while on, or in a colour of its own (End, Accept).
struct RoundFace: View {
    static let size: CGFloat = 78
    let icon: String
    let label: LocalizedStringKey
    let on: Bool
    var color: Color?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 30, weight: .regular))
                .frame(width: Self.size, height: Self.size)
                .foregroundStyle(on ? Color.black : Color.white)
                .background(color ?? (on ? Color.white : Look.key), in: Circle())
            Text(label).font(.system(size: 15)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .opacity(enabled ? 1 : 0.4)
    }
}

struct RoundControl: View {
    let icon: String
    let label: LocalizedStringKey
    let on: Bool
    var color: Color?
    let action: () -> Void

    init(icon: String, label: LocalizedStringKey, on: Bool, color: Color? = nil, action: @escaping () -> Void) {
        self.icon = icon; self.label = label; self.on = on; self.color = color; self.action = action
    }

    var body: some View {
        Button(action: action) { RoundFace(icon: icon, label: label, on: on, color: color) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// DTMF keypad shown inside the call screen.
struct KeypadPad: View {
    @Binding var typed: String
    let send: (String) -> Void
    private let keys = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]]

    var body: some View {
        VStack(spacing: 14) {
            ForEach(keys, id: \.self) { line in
                HStack(spacing: 0) {
                    ForEach(line, id: \.self) { k in
                        Button {
                            typed.append(k)
                            send(k)
                        } label: {
                            KeyFace(key: k, size: 34).foregroundStyle(.white)
                                .frame(width: RoundFace.size, height: RoundFace.size)
                                .background(Look.key, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(verbatim: k))
                        .accessibilityIdentifier("dtmf.\(k)")
                    }
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// Green strip on top of the app while a call runs with the call screen hidden.
struct ReturnToCallBanner: View {
    @Environment(\.appModel) private var model

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        if let call = model.callScreen, !model.showCallScreen, call.state != "ended" {
            Button {
                model.callScreenDismissed = false
                model.showCallScreen = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "phone.fill")
                    Text("Touch to return to call").font(.v(.footnote).weight(.semibold))
                    Spacer()
                    CallStatusText(call: call).font(.v(.footnote))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Look.on)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("call.return")
        }
    }
}
