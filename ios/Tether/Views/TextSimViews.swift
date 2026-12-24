import Perception
import SwiftUI
import TetherCore

/// Link › Messages › SIM for texts: only with two SIMs in the Android phone. Stored on this iPhone.
struct TextSimSection: View {
    @Environment(\.appModel) private var model
    @AppStorage(TextSim.key) private var stored = TextSim.phoneDefault
    let sims: [SimInfo]

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        if sims.count > 1 {
            Section {
                // A SIM no longer in the Android phone shows (and is used) as the phone's default; it stays stored.
                Picker(selection: Binding(get: { shown }, set: { stored = $0 })) {
                    Text("Phone's default").tag(TextSim.phoneDefault)
                    ForEach(sims) { sim in Text(model.simLabel(sim)).tag(String(sim.sub)) }
                } label: {
                    Label("SIM for texts", systemImage: "simcard.2")
                }
                .accessibilityIdentifier("link.textSim")
                .id("textsim")   // -TetherDemoTextSim scrolls here (screenshots)
            } header: {
                Text("Messages")
            } footer: {
                JustifiedText("A new message goes out on this SIM, a reply on the SIM the text came in on. You can change it in each conversation. Phone's default: Android's SIM for texts.")
            }
        }
    }

    private var shown: String {
        guard let sub = TextSim.setting(stored: stored), sims.contains(where: { $0.sub == sub }) else { return TextSim.phoneDefault }
        return String(sub)
    }
}
