import Perception
import SwiftUI
@_spi(TetherApp) import TetherCore

/// Full-screen call UI in the style of the iOS Phone app: caller and status on top, a 3×2 grid of
/// round controls, the red end button centred below. Actions go through CallKit so the system
/// call state (lock screen, Dynamic Island, AirPods buttons) stays in sync.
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
            ZStack {
                Look.call.ignoresSafeArea()
                VStack(spacing: 0) {
                    header(call)
                    Spacer(minLength: 8)
                    if call.state == "active" && !keypad { CallWave() }
                    Spacer(minLength: 8)
                    VStack(spacing: 18) {
                        if keypad {
                            KeypadPad(typed: $typed) { d in model.calls.dtmf(call.uuid, d) }
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        } else if call.state == "ringing" {
                            incomingControls(call)
                        } else {
                            controls(call)
                        }
                        bottomRow(call)
                    }
                    .padding(18)
                    .background(Look.panel, in: Look.round(40))
                    .padding(.bottom, 8)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: 520)
            }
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

    private func header(_ call: CallScreen) -> some View {
        VStack(spacing: 8) {
            HStack {
                Button { model.showCallScreen = false; model.callScreenDismissed = true } label: {
                    Image(systemName: "chevron.down").font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 44).background(Look.key, in: Look.square(44))
                }
                .accessibilityLabel(Text("Hide call screen"))
                .accessibilityIdentifier("incall.hide")
                Spacer(minLength: 24)
                BridgeView(linked: model.linkState.isConnected).frame(maxWidth: 190)
                Spacer(minLength: 24)
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.top, 8)
            if !keypad {
                Avatar(name: call.name ?? "", photo: model.photo(for: call.number), size: 120)
                    .padding(11).overlay(Look.round(53).strokeBorder(Look.heroMuted.opacity(0.4), lineWidth: 1.5))
                    .padding(11).overlay(Look.round(64).strokeBorder(Look.heroMuted.opacity(0.18), lineWidth: 1.5))
                    .padding(.top, 14).padding(.bottom, 8)
            }
            if keypad && !typed.isEmpty {
                Text(typed).font(.system(size: 34, weight: .light)).lineLimit(1).minimumScaleFactor(0.5)
                    .environment(\.layoutDirection, .leftToRight)
            } else {
                Text(call.name ?? model.formatted(call.number))
                    .font(.custom(AppFont.family, fixedSize: 32).weight(.bold))
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
            HStack(spacing: 6) {
                CallStatusText(call: call)
                if let sim = model.simName(call.sub) { Text(verbatim: "· " + sim) }
            }
                .font(.v(.title3).weight(.semibold)).foregroundStyle(Look.heroMuted)
                .accessibilityIdentifier("incall.status")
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
            if let w = model.micWarning, call.state != "ended" {
                // The other side cannot hear this iPhone (#14): say it where the call is, not only in the Link tab.
                Label(Microphone.text(w), systemImage: "mic.slash.fill")
                    .font(.v(.footnote).weight(.medium)).foregroundStyle(.yellow)
                    .multilineTextAlignment(.center).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func controls(_ call: CallScreen) -> some View {
        let enabled = call.state != "ended"
        return Grid(horizontalSpacing: 14, verticalSpacing: 16) {
            GridRow {
                if call.routes.contains(where: { !$0.kind.isBuiltIn }) {
                    AudioRouteMenu(call: call) { model.calls.selectRoute($0) }
                } else {
                    RoundControl(icon: call.speaker ? "speaker.wave.3.fill" : "speaker.wave.2.fill", label: "Speaker", on: call.speaker) {
                        model.calls.setSpeaker(!call.speaker)
                    }
                    .accessibilityIdentifier("incall.speaker")
                }
                RoundControl(icon: call.held ? "pause.fill" : "pause", label: "Hold", on: call.held) {
                    model.calls.setHeld(call.uuid, !call.held)
                }
                .disabled(call.state != "active" && call.state != "holding")
                .accessibilityIdentifier("incall.hold")
                RoundControl(icon: call.muted ? "mic.slash.fill" : "mic.slash", label: "Mute", on: call.muted) {
                    model.calls.setMuted(call.uuid, !call.muted)
                }
                .accessibilityIdentifier("incall.mute")
            }
            GridRow {
                RoundControl(icon: model.recordingSince == nil ? "record.circle" : "stop.circle.fill", label: "Record", on: model.recordingSince != nil) {
                    if model.recordingSince == nil { askRecord = true } else { model.toggleRecording() }
                }
                .disabled(call.state != "active" && model.recordingSince == nil)
                .accessibilityIdentifier("incall.record")
                RoundControl(icon: "circle.grid.3x3.fill", label: "Keypad", on: false) { keypad = true }
                    .accessibilityIdentifier("incall.keypad")
                RoundControl(icon: "person.crop.circle", label: "Contacts", on: false) {
                    model.showCallScreen = false; model.callScreenDismissed = true; Router.shared.tab = .contacts
                }
                .accessibilityIdentifier("incall.contacts")
            }
        }
        .disabled(!enabled)
    }

    private func incomingControls(_ call: CallScreen) -> some View {
        HStack(spacing: 10) {
            CallButton(color: Look.end, icon: "phone.down.fill", title: "Decline") { model.calls.end(call.uuid) }
                .accessibilityIdentifier("incall.decline")
            CallButton(color: Look.answer, icon: "phone.fill", title: "Accept") { model.calls.answer(call.uuid) }
                .accessibilityIdentifier("incall.accept")
        }
    }

    @ViewBuilder private func bottomRow(_ call: CallScreen) -> some View {
        if call.state == "ringing" {
            EmptyView()
        } else {
            HStack(spacing: 10) {
                // During a busy / failure tone End stays: it stops the tone at once.
                CallButton(color: Look.end, icon: "phone.down.fill", title: "End") { model.calls.end(call.uuid) }
                    .accessibilityIdentifier("incall.end")
                    .disabled(call.state == "ended" && call.endTone == nil)
                    .opacity(call.state == "ended" && call.endTone == nil ? 0.5 : 1)
                if keypad {
                    Button { keypad = false } label: {
                        Text("Hide").font(.v(.headline)).frame(width: 96, height: 68).background(Look.key, in: Look.round(28))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("incall.keypad.hide")
                }
            }
        }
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
    @Environment(\.isEnabled) private var enabled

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
            VStack(spacing: 8) {
                Image(systemName: Self.icon(call.route == .receiver ? .speaker : call.route))
                    .font(.system(size: 26, weight: .medium))
                    .frame(width: 72, height: 72)
                    .foregroundStyle(onAccessory || call.speaker ? Look.mintInk : Color.white)
                    .background(onAccessory || call.speaker ? Look.mint : Look.key, in: Look.square(72))
                Text("Audio").font(.v(.footnote).weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(Text("Audio"))
    }
}

struct RoundControl: View {
    let icon: String
    let label: LocalizedStringKey
    let on: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .medium))
                    .frame(width: 72, height: 72)
                    .foregroundStyle(on ? Look.mintInk : Color.white)
                    .background(on ? Look.mint : Look.key, in: Look.square(72))
                Text(label).font(.v(.footnote).weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A wide main action: End, Accept, Decline.
struct CallButton: View {
    let color: Color
    let icon: String
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 24, weight: .semibold))
                Text(title).font(.v(.title3).weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity).frame(height: 68)
            .background(color, in: Look.round(28))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }
}

/// DTMF keypad shown inside the call screen.
struct KeypadPad: View {
    @Binding var typed: String
    let send: (String) -> Void
    private let keys = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]]

    var body: some View {
        VStack(spacing: 10) {
            ForEach(keys, id: \.self) { line in
                HStack(spacing: 10) {
                    ForEach(line, id: \.self) { k in
                        Button {
                            typed.append(k)
                            send(k)
                        } label: {
                            KeyFace(key: k, size: 30).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).frame(height: 64)
                                .background(Look.key, in: Look.round(24))
                        }
                        .buttonStyle(.plain)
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
                .background(Look.answer)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("call.return")
        }
    }
}
