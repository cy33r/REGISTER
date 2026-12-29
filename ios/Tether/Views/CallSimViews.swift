import Perception
import SwiftUI
import TetherCore

/// Link › Calls › SIM for calls (#81): only with two SIMs in the Android phone. Stored on this iPhone.
struct CallSimSection: View {
    @Environment(\.appModel) private var model
    @AppStorage(CallSimSetting.key) private var stored = CallSimSetting.phoneDefault.stored
    let sims: [SimInfo]

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        if sims.count > 1 {
            Section {
                // A SIM no longer in the Android phone shows (and dials) as the phone's default; it stays stored.
                Picker(selection: Binding(get: { CallSimSetting(stored: stored).effective(sims: sims.map(\.sub)).stored },
                                          set: { stored = $0 })) {
                    Text("Phone's default").tag(CallSimSetting.phoneDefault.stored)
                    ForEach(sims) { sim in Text(model.simLabel(sim)).tag(CallSimSetting.sim(sim.sub).stored) }
                    Text("Ask every time").tag(CallSimSetting.ask.stored)
                } label: {
                    Label("SIM for calls", systemImage: "simcard.2")
                }
                .accessibilityIdentifier("link.callSim")
                .id("callsim")   // -TetherDemoCallSim scrolls here (screenshots)
            } header: {
                Text("Calls")
            } footer: {
                JustifiedText("Calls from Contacts and Messages go out on this SIM; Recents calls back on the SIM the call used. The Keypad always asks. Phone's default: the SIM you chose for that person, else Android's.")
            }
        }
    }
}

/// "Ask every time": which SIM, before the call starts (RootView). Lists the SIMs by name.
struct CallSimQuestion: ViewModifier {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let req = router.simRequest
            content.overlay {
                ZStack(alignment: .bottom) {
                    if let r = req {
                        TapAway(dim: 0.22) { router.simRequest = nil }.transition(.opacity)
                        VStack(spacing: 16) {
                            VStack(spacing: 3) {
                                Text(verbatim: model.name(for: r.number) ?? Fa.ltr(model.formatted(r.number))).font(.v(.headline)).lineLimit(1)
                                Text("Choose the SIM for this call.").font(.v(.footnote)).foregroundStyle(.secondary)
                            }
                            SimChooser(sims: model.sims, plain: true) { sim in
                                router.simRequest = nil
                                model.dial(r.number, sub: sim.sub)
                            }
                        }
                        .padding(18).frame(maxWidth: 460)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
                        .padding(.horizontal, 14).padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.34, dampingFraction: 0.82), value: req != nil)
            }
        }
    }
}

/// Which SIM: one button for each, side by side in one capsule of the system's own glass. Tapping one calls.
struct SimChooser: View {
    let sims: [SimInfo]
    var id = "callSim"
    /// On a card, which has a material of its own.
    var plain = false
    let pick: (SimInfo) -> Void

    var body: some View {
        HStack(spacing: plain ? 10 : 0) {
            ForEach(sims) { sim in
                if !plain, sim.id != sims.first?.id { Capsule().fill(Look.ink.opacity(0.14)).frame(width: 1, height: 28).padding(.horizontal, 2) }
                Button { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); pick(sim) } label: { face(sim) }
                    .buttonStyle(Press())
                    .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
                    .accessibilityLabel(Text("Call") + Text(verbatim: " " + sim.shortTitle))
                    .accessibilityIdentifier("\(id).\(sim.slot)")
            }
        }
        .padding(plain ? 0 : 5)
        .background { if !plain { Color.clear.barGlass(Capsule()).shadow(color: .black.opacity(0.16), radius: 18, y: 8) } }
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { UISelectionFeedbackGenerator().selectionChanged() }
    }

    private func face(_ sim: SimInfo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "phone.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(LinearGradient(colors: [Look.on.opacity(0.82), Look.on], startPoint: .top, endPoint: .bottom), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: sim.shortTitle).font(.system(size: 17, weight: .semibold)).foregroundStyle(Look.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text("SIM \(sim.slot + 1)").font(.v(.caption2)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.leading, 6).padding(.trailing, 18)
        .frame(maxWidth: plain ? .infinity : 150, minHeight: 50, alignment: .leading)
        .background { if plain { Capsule().fill(Look.fill.opacity(0.7)) } }
        .contentShape(Capsule())
    }

    private struct Press: ButtonStyle {
        func makeBody(configuration c: Configuration) -> some View {
            c.label.background(Look.ink.opacity(c.isPressed ? 0.1 : 0), in: Capsule())
                .scaleEffect(c.isPressed ? 0.96 : 1).animation(.easeOut(duration: 0.15), value: c.isPressed)
        }
    }
}

/// Everything around an open chooser: a tap there closes it.
struct TapAway: View {
    var dim = 0.0
    let close: () -> Void
    var body: some View {
        Color.black.opacity(max(dim, 0.001)).ignoresSafeArea().contentShape(Rectangle()).onTapGesture(perform: close)
            .accessibilityLabel(Text("Close")).accessibilityAddTraits(.isButton)
    }
}
