import Perception
import SwiftUI
import TetherCore

struct RootView: View {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router

    private enum PendingAlert: Identifiable {
        case dial(Router.DialRequest)
        case pair(Router.PairRequest)
        var id: UUID {
            switch self {
            case .dial(let r): r.id
            case .pair(let r): r.id
            }
        }
    }

    var body: some View { WithPerceptionTracking { bodyContent } }


    @ViewBuilder private var bodyContent: some View {
        @Perception.Bindable var router = router
        @Perception.Bindable var model = model
        let hasCall = model.callScreen != nil
        let showCall = model.showCallScreen && hasCall
        let showUssd = model.showUssd   // read here, like showCall: the sheet follows it
        let pairReq = router.pairRequest
        let dialReq = router.dialRequest
        let pendingAlert: PendingAlert? = pairReq.map(PendingAlert.pair) ?? dialReq.map(PendingAlert.dial)
        VStack(spacing: 0) {
            ReturnToCallBanner()
            RemoteCallBanner()
            LinkHealthBanner()
            ZStack {
                TabView(selection: $router.tab) {
                    FavouritesView()
                        .tabItem { Label("Favourites", systemImage: "star.fill") }
                        .tag(Router.Tab.favourites)
                    RecentsView()
                        .tabItem { Label("Recents", systemImage: "clock.fill") }
                        .badge(model.missedCount)
                        .tag(Router.Tab.recents)
                    ContactsView()
                        .tabItem { Label("Contacts", systemImage: "person.crop.circle.fill") }
                        .tag(Router.Tab.contacts)
                    KeypadView()
                        .tabItem { Label("Keypad", systemImage: "circle.grid.3x3.fill") }
                        .tag(Router.Tab.keypad)
                    MessagesView()
                        .tabItem { Label("Messages", systemImage: "message.fill") }
                        .badge(model.unreadTotal)
                        .tag(Router.Tab.messages)
                }
                // Over the tabs, but not a sheet: the call screen and the app's questions still open above it.
                if let page = router.page {
                    PageView(page: page) { withAnimation(.easeInOut(duration: 0.25)) { router.page = nil } }
                        .background(Look.bg.ignoresSafeArea())
                        .transition(.move(edge: .trailing))
                        .zIndex(1)
                }
            }
        }
        // Going somewhere else in the app leaves the page.
        .onChangeCompat(of: router.tab) { _ in router.page = nil }
        .onChangeCompat(of: router.openThread) { t in if t != nil { router.page = nil } }
        .onChangeCompat(of: showCall) { up in AppLock.shared.callScreen(up) }
        .overlay(alignment: .bottom) {
            if let err = model.lastError {
                Text(err)
                    .font(.v(.footnote))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 88)
                    .onTapGesture { model.lastError = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if let n = model.notice {
                Label(n, systemImage: "checkmark.circle.fill")
                    .font(.v(.footnote).weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 88)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .alert(item: Binding(
            get: { pendingAlert },
            set: { if $0 == nil { router.pairRequest = nil; router.dialRequest = nil } }
        )) { item in
            switch item {
            case .dial(let req):
                let linked = model.linkState.isConnected
                let who = model.name(for: req.number)
                return Alert(
                    title: Text("Call \(who ?? Fa.ltr(model.formatted(req.number)))?"),
                    message: Text(linked
                        ? (who == nil ? "The call goes through your Android phone." : "\(Fa.ltr(model.formatted(req.number))) · through your Android phone.")
                        : "The Android phone is not connected. Keep it nearby and open the Link tab, then call from the Keypad."),
                    primaryButton: .default(Text(linked ? "Call" : "Show in Keypad")) {
                        if linked { model.call(req.number) } else { router.keypadNumber = req.number }
                    },
                    secondaryButton: .cancel { router.keypadNumber = req.number })
            case .pair(let req):
                let name = req.code.deviceName.isEmpty ? String(localized: "the Android phone") : req.code.deviceName
                return Alert(
                    title: Text("Pair with \(name)?"),
                    message: Text(model.isPaired
                        ? "This replaces the current pairing and removes the synced data from this iPhone."
                        : "Calls, texts, contacts and call history of that phone will come to this iPhone over Bluetooth."),
                    primaryButton: .default(Text("Pair")) { model.pair(req.code) },
                    secondaryButton: .cancel())
            }
        }
        // First launch: nothing to show until paired, so start on the Link tab with the setup steps.
        .onAppear {
            if !model.isPaired && router.pairRequest == nil && router.dialRequest == nil { router.page = .settings }
            #if DEBUG
            // -TetherOpenURL <url>: open a link as if from outside (screenshots of the pairing question).
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-TetherOpenURL"), i + 1 < args.count, let u = URL(string: args[i + 1]) { router.open(url: u) }
            #endif
        }
        .animation(.default, value: model.lastError)
        .animation(.default, value: model.notice)
        .fullScreenCover(isPresented: Binding(get: { showCall },
                                              set: { model.showCallScreen = $0 })) {
            // Presented content does not always inherit environment objects: pass them explicitly.
            InCallView().environment(\.font, .v(.body)).environment(\.locale, Fa.locale).directionIfSwitched(AppLang.current.direction).environment(\.appModel, AppModel.shared).environment(\.router, Router.shared)
        }
        .sheet(isPresented: Binding(get: { showUssd }, set: { if !$0 { model.closeUssd() } })) {
            UssdSheet().environment(\.appModel, AppModel.shared)
        }
        .modifier(CallSimQuestion())
        .modifier(EmergencyQuestion())
        .tint(Color("AccentColor"))
        // Every switch green, as in the iPhone's Settings (they took the tint above).
        .toggleStyle(SwitchToggleStyle(tint: Look.on))
        .task {
            if !model.isPaired { router.page = .settings }
        }
    }
}

/// The settings, the voicemail, the recordings or the files, with the way back to the tabs.
private struct PageView: View {
    let page: Router.Page
    let close: () -> Void

    var body: some View {
        switch page {
        case .settings:
            VStack(spacing: 0) {
                if AppModel.shared.isPaired { StatusStrip() }
                LinkView(close: close)
            }
        case .voicemail: NavigationStack { VoicemailView().backButton(close) }
        case .recordings: NavigationStack { RecordingsView().backButton(close) }
        case .files: NavigationStack { FilesView().backButton(close) }
        }
    }
}

extension View {
    /// The back arrow of a page that was not pushed. iOS mirrors it for Persian.
    func backButton(_ close: @escaping () -> Void) -> some View {
        background(EdgePan(back: close)).toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: close) { Image(systemName: "chevron.backward").fontWeight(.semibold) }
                    .accessibilityLabel(Text("Back")).accessibilityIdentifier("page.back")
            }
        }
    }
}

/// A page that was pushed: the swipe back works from both edges, not only from the one iOS takes.
private struct EdgeBack: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var pushed
    func body(content: Content) -> some View { content.background { if pushed { EdgePan { dismiss() } } } }
}

extension View {
    func edgeBack() -> some View { modifier(EdgeBack()) }
}

/// The swipe from an edge of the screen, for the page this stands in.
private struct EdgePan: UIViewControllerRepresentable {
    let back: () -> Void

    func makeUIViewController(context: Context) -> Holder { Holder() }
    func updateUIViewController(_ c: Holder, context: Context) { c.back = back }

    final class Holder: UIViewController, UIGestureRecognizerDelegate {
        var back: () -> Void = {}
        private var pans: [UIScreenEdgePanGestureRecognizer] = []

        override func loadView() { view = UIView(); view.isUserInteractionEnabled = false; view.backgroundColor = .clear }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            pans.forEach { $0.view?.removeGestureRecognizer($0) }
            guard let page = parent?.view else { pans = []; return }
            pans = [UIRectEdge.left, .right].map { edge in
                let g = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(panned))
                g.edges = edge; g.delegate = self
                page.addGestureRecognizer(g)
                return g
            }
        }

        @objc private func panned(_ g: UIScreenEdgePanGestureRecognizer) {
            guard g.state == .ended else { return }
            let way: CGFloat = g.edges == .left ? 1 : -1
            let far = g.translation(in: g.view).x * way, fast = g.velocity(in: g.view).x * way
            if far > 80 || (far > 25 && fast > 500) { back() }
        }

        /// iOS's own swipe back goes first where it has one.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other !== g && other === parent?.navigationController?.interactivePopGestureRecognizer
        }
        /// A list neither scrolls nor opens a row's buttons on a swipe from the edge.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer) && other.view is UIScrollView
        }
    }
}

/// A call whose audio is on the other device (answered or dialed there): one tap moves it here.
struct RemoteCallBanner: View {
    @Environment(\.appModel) private var model

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        ForEach(model.remoteCalls, id: \.cid) { c in
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.arrow.right")
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.displayName(c.num)).font(.v(.footnote).weight(.semibold)).lineLimit(1)
                    Text("On \(c.at ?? String(localized: "another device"))").font(.v(.caption2)).opacity(0.85)
                }
                Spacer()
                Button {
                    model.calls.take(c.cid)
                } label: {
                    Text("Move here").font(.v(.footnote).weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.white.opacity(0.22), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Color.indigo)
        }
    }
}

/// Thin strip at the top: link state, battery and carrier of the Android phone.
struct StatusStrip: View {
    @Environment(\.appModel) private var model

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        HStack(spacing: 10) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            Text(stateText).font(.v(.caption).weight(.semibold))
            Spacer(minLength: 4)
            if let s = model.status, model.linkState.isConnected || AppModel.demoMode {
                ForEach(s.sims) { sim in SimStatus(sim: sim, showName: s.sims.count > 1) }
                HStack(spacing: 2) {
                    Image(systemName: s.charging ? "battery.100.bolt" : batteryIcon(s.battery))
                    Text(verbatim: Fa.percent(s.battery)).font(.v(.caption2).monospacedDigit())
                }
                .foregroundStyle(s.battery <= 15 && !s.charging ? .red : .secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(stripBackground)
    }

    private var dotColor: Color {
        switch model.linkState {
        case .connected: Look.on
        case .connecting, .handshaking: .orange
        case .searching: model.isPaired ? .orange : .gray
        default: model.isPaired ? .red : .gray
        }
    }

    private var stripBackground: Color {
        if model.isPaired, !model.linkState.isConnected, model.linkState != .searching {
            return Color.red.opacity(0.12)
        }
        return Look.bg
    }

    private var stateText: LocalizedStringKey {
        switch model.linkState {
        case .connected: "Connected"
        case .connecting, .handshaking: "Connecting…"
        case .poweredOff: "Bluetooth is off"
        case .unauthorized: "Bluetooth not allowed"
        case .unpaired: "Not paired"
        case .searching: model.isPaired ? "Searching…" : "Not paired"
        }
    }

    private func batteryIcon(_ p: Int) -> String {
        switch p {
        case ..<13: "battery.0"
        case ..<38: "battery.25"
        case ..<63: "battery.50"
        case ..<88: "battery.75"
        default: "battery.100"
        }
    }
}

/// One SIM in the status strip: bars, network type (5G / LTE+ / H+ …), roaming, or "No service".
struct SimStatus: View {
    let sim: SimInfo
    var showName = true

    var body: some View {
        HStack(spacing: 3) {
            if showName { Text(verbatim: sim.shortTitle).font(.v(.caption2)).lineLimit(1) }
            if sim.hasService {
                SignalBars(level: sim.signal)
                if let n = sim.net { Text(n).font(.v(.caption2).weight(.semibold)) }
                if sim.roaming == true { Text("R").font(.v(.caption2).weight(.bold)).foregroundStyle(.orange) }
            } else {
                Text(sim.service == "emergency" ? "SOS" : String(localized: "No service")).font(.v(.caption2)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct SignalBars: View {
    let level: Int
    var body: some View {
        HStack(alignment: .bottom, spacing: 1) {
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < level ? Color.primary : Color.secondary.opacity(0.3))
                    .frame(width: 3, height: CGFloat(4 + i * 2))
            }
        }
        .accessibilityLabel(Text("Signal \(level) of 4"))
    }
}

struct Avatar: View {
    let name: String
    var photo: String? = nil
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let photo, let img = RowCache.photo(photo) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    Look.avatar
                    if let text = AvatarImage.initials(name) {
                        Text(text).font(.system(size: size * 0.4, weight: .medium, design: .rounded)).foregroundStyle(.white)
                    } else {
                        Image(systemName: "person.fill").font(.system(size: size * 0.5)).foregroundStyle(.white)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// What a row shows, worked out once: photos were decoded and texts parsed again for every row at every redraw, which
/// made the lists stutter (1.8.1).
enum RowCache {
    private static let photos: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 600; return c }()
    private static let texts: NSCache<NSString, NSString> = { let c = NSCache<NSString, NSString>(); c.countLimit = 2000; return c }()

    static func photo(_ base64: String) -> UIImage? {
        let key = base64 as NSString
        if let i = photos.object(forKey: key) { return i }
        guard let d = Data(base64Encoded: base64), let i = UIImage(data: d) else { return nil }
        let ready = i.preparingForDisplay() ?? i
        photos.setObject(ready, forKey: key)
        return ready
    }

    /// A text's preview (`MessageText.plain`).
    static func plain(_ body: String) -> String {
        let key = body as NSString
        if let t = texts.object(forKey: key) { return t as String }
        let t = MessageText.plain(body)
        texts.setObject(t as NSString, forKey: key)
        return t
    }
}

/// The last result of something a screen works out from a list, kept until what it is made of changes.
final class Memo<Key: Equatable, Value> {
    private var last: (key: Key, value: Value)?
    func callAsFunction(_ key: Key, _ make: () -> Value) -> Value {
        if let last, last.key == key { return last.value }
        let v = make()
        last = (key, v)
        return v
    }
}

/// SIM choice for a call or a conversation.
struct SimPicker: View {
    @Environment(\.appModel) private var model
    @Binding var sub: Int?

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        if model.sims.count > 1 {
            Menu {
                ForEach(model.sims) { sim in
                    Button {
                        sub = sim.sub
                    } label: {
                        Label(sim.title, systemImage: sub == sim.sub ? "checkmark" : "simcard")
                    }
                }
                .onAppear { hideKeyboard() }   // the menu must not open under / over the keyboard
            } label: {
                HStack(spacing: 4) {
                    Text(label).font(.v(.body))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .medium))
                }
            }
            .accessibilityIdentifier("sim.picker")
        }
    }

    private var label: String {
        model.sims.first { $0.sub == sub }?.shortTitle ?? String(localized: "SIM")
    }
}

extension Date {
    init(millis: Int64) { self.init(timeIntervalSince1970: Double(millis) / 1000) }
}

func shortTime(_ ms: Int64) -> String {
    let d = Date(millis: ms)
    if Calendar.current.isDateInToday(d) { return d.formatted(Fa.style(date: .omitted, time: .shortened)) }
    if Calendar.current.isDateInYesterday(d) { return String(localized: "Yesterday") }
    return d.formatted(Fa.dateTime.day().month(.abbreviated))
}


/// Puts the keyboard away (before a menu, sheet or dialog opens over a text field).
@MainActor func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

extension View {
    /// A "Done" button above number / phone pads, which have no return key to close them.
    func keyboardDoneButton() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { hideKeyboard() }.fontWeight(.semibold)
            }
        }
    }
}


/// REGISTER: a slim bar at the top when the Android phone is far away (weak Bluetooth signal) or the link has been
/// down for a few seconds, so a call that may not come through is no surprise.
struct LinkHealthBanner: View {
    @Environment(\.appModel) private var model
    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        if model.isPaired {
            TimelineView(.periodic(from: .now, by: 2)) { ctx in
                let down = model.linkDownSince.map { ctx.date.timeIntervalSince($0) > 8 } ?? false
                if down || (model.linkState.isConnected && model.weakSignal) {
                    HStack(spacing: 8) {
                        Image(systemName: down ? "antenna.radiowaves.left.and.right.slash" : "wifi.exclamationmark")
                            .font(.system(size: 13, weight: .semibold))
                        Text(down ? LocalizedStringKey("Not connected to the Android phone") : LocalizedStringKey("The Android phone is far away"))
                            .font(.v(.footnote).weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(down ? Color.red.opacity(0.9) : Color.orange.opacity(0.95))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityElement(children: .combine)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: model.weakSignal)
        }
    }
}
