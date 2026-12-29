import LocalAuthentication
import Network
import SwiftUI
import TetherCore
import UserNotifications

/// REGISTER: the Android phone's internet comes by itself: while this iPhone has none and the Android phone's mobile data
/// is on, its Bluetooth tethering goes on, and off again once this iPhone is on Wi-Fi. Off unless the owner wants it.
/// Nothing is polled: iOS tells when the network changes, the Android phone when its own does.
@MainActor
final class AutoInternet: ObservableObject {
    static let shared = AutoInternet()
    private static let key = "register.auto.internet", oursKey = "register.auto.internet.ours"
    private let monitor = NWPathMonitor()
    private var path: NWPath?
    private var started = false
    private var waiting: Task<Void, Never>?

    @Published var on = UserDefaults.standard.bool(forKey: "register.auto.internet") {
        didSet { UserDefaults.standard.set(on, forKey: Self.key); check() }
    }
    /// The tethering that runs was switched on here (one the owner switched on stays).
    private var ours: Bool {
        get { UserDefaults.standard.bool(forKey: Self.oursKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.oursKey) }
    }

    enum Step: Equatable { case nothing, start, stop }
    nonisolated static func step(on: Bool, ours: Bool, online: Bool, wifi: Bool, data: Bool?, tethering: Bool?) -> Step {
        if tethering == true { return ours && (!on || wifi || data == false) ? .stop : .nothing }
        return on && !online && data == true && tethering == false ? .start : .nothing
    }

    func start() {
        guard !started, !AppModel.runningTests, !AppModel.demoMode else { return }
        started = true
        monitor.pathUpdateHandler = { p in Task { @MainActor in AutoInternet.shared.moved(p) } }
        monitor.start(queue: DispatchQueue(label: "register.path", qos: .utility))
    }

    private func moved(_ p: NWPath) {
        path = p
        // No internet here: ask how the Android phone's stands now; its answer comes back through check().
        if on && p.status != .satisfied { AppModel.shared.refreshNet() }
        check()
    }

    private var step: Step {
        guard started, let path, let net = AppModel.shared.net, AppModel.shared.linkState.isConnected, AppModel.shared.netPending == nil else { return .nothing }
        return Self.step(on: on, ours: ours, online: path.status == .satisfied, wifi: path.status == .satisfied && path.usesInterfaceType(.wifi),
                         data: net.data, tethering: net.bt)
    }

    /// Acts only when it still holds after a few seconds: between two Wi-Fi networks there is no internet either.
    func check() {
        guard step != .nothing else { waiting?.cancel(); waiting = nil; return }
        guard waiting == nil else { return }
        waiting = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            waiting = nil
            switch step {
            case .start: ours = true; AppEvents.shared.add("automatic internet: Bluetooth tethering on"); AppModel.shared.setNet("bt", on: true)
            case .stop: ours = false; AppEvents.shared.add("automatic internet: Bluetooth tethering off"); AppModel.shared.setNet("bt", on: false)
            case .nothing: break
            }
        }
    }
}

/// REGISTER: Face ID (or the passcode) before the app shows anything. A window of its own above every sheet; a call's
/// screen stays usable without it, as on the lock screen.
@MainActor
final class AppLock: ObservableObject {
    static let shared = AppLock()
    private static let key = "register.lock"
    @Published private(set) var on = UserDefaults.standard.bool(forKey: "register.lock")
    @Published private(set) var locked = false
    private var window: UIWindow?
    private var asking = false

    /// At launch.
    func start() { if on && window == nil && !locked { locked = true; show(); unlock() } }

    /// Both ways only for the owner.
    func set(_ v: Bool) {
        ask { ok in if ok { self.on = v; UserDefaults.standard.set(v, forKey: Self.key) } }
    }

    func phase(_ p: ScenePhase) {
        guard on, !asking else { return }
        switch p {
        // Covered already in the app switcher's picture; locked once the app is really left.
        case .inactive: if !callOnScreen { show() }
        case .background: locked = true; show()
        case .active: if locked { show(); unlock() } else { hide() }
        @unknown default: break
        }
    }

    /// A call's screen came or went: the lock steps aside for it and comes back after it.
    func callScreen(_ up: Bool) { if up { hide() } else if locked { show(); unlock() } }

    private var callOnScreen: Bool { AppModel.shared.showCallScreen && AppModel.shared.callScreen != nil }

    func unlock() {
        guard locked, !callOnScreen, UIApplication.shared.applicationState != .background else { if callOnScreen { hide() }; return }
        ask { ok in if ok { self.locked = false; self.hide() } }
    }

    private func ask(_ done: @escaping (Bool) -> Void) {
        guard !asking else { return }
        let c = LAContext()
        // No passcode on this iPhone: there is nothing to ask for, and nobody is locked out.
        guard c.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { done(true); return }
        asking = true
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Unlock REGISTER")) { ok, _ in
            Task { @MainActor in self.asking = false; done(ok) }
        }
    }

    private func show() {
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.rootViewController = UIHostingController(rootView: LockView())
        w.isHidden = false
        window = w
    }

    private func hide() { window?.isHidden = true; window = nil }
}

private struct LockView: View {
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("REGISTER is locked").font(.title3.weight(.semibold))
            Button { AppLock.shared.unlock() } label: { Text("Unlock").padding(.horizontal, 20) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
    }
}

/// REGISTER: three days and one day before the app's signature runs out (afterwards iOS does not open it).
enum SigningReminder {
    static func schedule() {
        guard let expiry = Signing.expiry else { return }
        let c = UNUserNotificationCenter.current()
        for days in [3, 1] {
            let id = "signing-\(days)", at = expiry.addingTimeInterval(-Double(days) * 86_400)
            c.removePendingNotificationRequests(withIdentifiers: [id])
            guard at > Date() else { continue }
            let n = UNMutableNotificationContent()
            n.title = String(localized: "REGISTER needs signing again")
            n.body = days == 1 ? String(localized: "Its signature runs out tomorrow. Install it again over the old one.")
                : String(localized: "Its signature runs out in 3 days. Install it again over the old one.")
            n.sound = .default
            c.add(UNNotificationRequest(identifier: id, content: n, trigger: UNCalendarNotificationTrigger(
                dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at), repeats: false)))
        }
    }
}
