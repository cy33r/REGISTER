import Combine
import Foundation
import Intents
import TetherCore
import UIKit
import UserNotifications

/// Local notifications for new SMS: OTP codes get a Copy button, every message gets an inline Reply.
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifications()
    private let center = UNUserNotificationCenter.current()

    static let smsCategory = "SMS"
    static let otpCategory = "SMS_OTP"
    static let copyAction = "COPY_CODE"
    static let replyAction = "REPLY"
    static let missedCategory = "MISSED_CALL", callBackAction = "CALL_BACK", remindAction = "REMIND_HOUR"
    /// True in the build variant signed with com.apple.developer.usernotifications.communication
    /// (tools/reinstall-ios.sh tries that first): iOS then shows the sender's picture large on the left with the
    /// app's icon as a small badge, like Messages. Without it iOS always puts the app icon on the left.
    static let communicationEntitled: Bool = {
        let v = Bundle.main.object(forInfoDictionaryKey: "TetherCommunicationNotifications")
        return (v as? Bool) ?? ((v as? String)?.uppercased() == "YES")
    }()

    /// The "Calls paused: the app was closed" notice (AppDelegate.applicationWillTerminate).
    static let appClosedId = "app-closed"

    /// REGISTER: the app runs, so that notice is no longer true. Nothing ever removed it: it stayed on the screen
    /// however often the app was closed and opened again (2026-12-24).
    func clearAppClosed() {
        center.removePendingNotificationRequests(withIdentifiers: [Self.appClosedId])
        center.removeDeliveredNotifications(withIdentifiers: [Self.appClosedId])
    }

    func setUp() {
        center.delegate = self
        let reply = UNTextInputNotificationAction(identifier: Self.replyAction, title: String(localized: "Reply"),
                                                  options: [], textInputButtonTitle: String(localized: "Send"),
                                                  textInputPlaceholder: String(localized: "Message"))
        let copy = UNNotificationAction(identifier: Self.copyAction, title: String(localized: "Copy code"), options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.smsCategory, actions: [reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.otpCategory, actions: [copy, reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.missedCategory, actions: [
                UNNotificationAction(identifier: Self.callBackAction, title: String(localized: "Call back"), options: [.foreground]),
                UNNotificationAction(identifier: Self.remindAction, title: String(localized: "Remind me in 1 hour"), options: []),
            ], intentIdentifiers: []),
        ])
        // Simulator screenshots (-TetherDemoQuiet) must not be covered by the permission alert.
        if ProcessInfo.processInfo.arguments.contains("-TetherDemoQuiet") || AppModel.runningTests { return }
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// Shown as a communication notification, the way Messages does it: the sender's photo (or monogram)
    /// on the left, their name as the title, grouped per conversation.
    func showSms(_ m: Sms, from name: String, photo: String? = nil, sim: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = name
        if let sim { content.subtitle = sim }   // which SIM it came in on (two SIMs only)
        content.sound = .default
        content.threadIdentifier = "sms-\(m.thread)"
        content.userInfo = ["thread": m.thread, "addr": m.addr, "sub": m.sub ?? -1, "id": m.id]
        if let code = OTPExtractor.extract(m.body) {
            content.categoryIdentifier = Self.otpCategory
            content.userInfo["code"] = code
            content.interruptionLevel = .timeSensitive
        } else {
            content.categoryIdentifier = Self.smsCategory
        }
        let plain = MessageText.plain(m.body)
        content.body = plain

        let image = INImage(imageData: AvatarImage.png(name: name, photo: photo))
        let sender = INPerson(personHandle: INPersonHandle(value: m.addr, type: .phoneNumber), nameComponents: nil,
                              displayName: name, image: image, contactIdentifier: nil, customIdentifier: m.addr)
        let intent = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText, content: plain,
                                         speakableGroupName: nil, conversationIdentifier: "sms-\(m.thread)",
                                         serviceName: nil, sender: sender, attachments: nil)
        intent.setImage(image, forParameterNamed: \.sender)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.donate(completion: nil)
        // Entitled build: a communication notification (sender's picture on the left, app icon as badge).
        // Otherwise iOS keeps the app icon on the left; then a real contact photo, clean, is shown as the
        // thumbnail on the right, and nothing when the sender has no photo.
        var final: UNNotificationContent = content
        if Self.communicationEntitled, let c = try? content.updating(from: intent) {
            final = c
        } else if let photo, let attachment = Self.photoAttachment(photo, key: "sms-\(m.id)") {
            content.attachments = [attachment]
        }
        center.add(UNNotificationRequest(identifier: "sms-\(m.id)", content: final, trigger: nil))
    }

    /// The sender's own photo as a notification thumbnail file (iOS moves the file into its store).
    static func photoAttachment(_ photo: String, key: String) -> UNNotificationAttachment? {
        guard let data = Data(base64Encoded: photo), UIImage(data: data) != nil else { return nil }
        let png = AvatarImage.png(name: "", photo: photo, side: 180)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notif", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(key)-\(UUID().uuidString).png")
        guard (try? png.write(to: url)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "photo", url: url,
                                             options: [UNNotificationAttachmentOptionsTypeHintKey: "public.png"])
    }

    /// "Missed Call" from a name or number, with the SIM (two SIMs only), as Phone shows it.
    func showMissedCall(_ c: CallEntry, from name: String, sim: String?) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Missed Call")
        content.body = [name, sim].compactMap { $0 }.joined(separator: " · ")
        content.sound = .default
        content.threadIdentifier = "missed-calls"
        content.categoryIdentifier = Self.missedCategory
        content.userInfo = ["callback": c.num, "name": name]
        center.add(UNNotificationRequest(identifier: "missed-\(c.id)", content: content, trigger: nil))
    }

    /// REGISTER: a call hung up here goes on on the Android phone (CallController).
    func showStillOpen() {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Call still open")
        content.body = String(localized: "The call is still open on the Android phone. Hang up there.")
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        center.add(UNNotificationRequest(identifier: "call-still-open", content: content, trigger: nil))
    }
    func clearStillOpen() { center.removeDeliveredNotifications(withIdentifiers: ["call-still-open"]) }

    /// REGISTER: the Android phone's battery is low (it carries the SIM: when it dies, calls stop).
    func showLowBattery(_ level: Int) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Android phone battery low")
        content.body = Fa.number(level) + (AppLang.isFa ? "٪" : "%") + " · " + String(localized: "Charge it so calls and texts keep coming.")
        content.sound = .default
        content.threadIdentifier = "battery"
        center.add(UNNotificationRequest(identifier: "battery-low", content: content, trigger: nil))
    }

    /// Removes delivered notifications of a conversation (it was read on another device).
    func clearSms(thread: Int64) {
        center.getDeliveredNotifications { [center] list in
            let ids = list.filter { $0.request.content.threadIdentifier == "sms-\(thread)" }.map { $0.request.identifier }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// REGISTER: removes the missed-call notifications (Recents was opened).
    func clearMissedCalls() {
        center.getDeliveredNotifications { [center] list in
            let ids = list.map(\.request.identifier).filter { $0.hasPrefix("missed-") }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// REGISTER: removes every delivered text notification whose text is not in `unread` (read here, on the Android
    /// phone or elsewhere, or deleted), going by what iOS actually holds: clearing by conversation missed some
    /// (2026-12-12: notifications stayed after the text was read on the iPhone and on the Android phone).
    /// `done` gets how many text notifications were there and how many were removed.
    func sweepSms(unread: Set<Int64>, done: (@Sendable (Int, Int) -> Void)? = nil) {
        center.getDeliveredNotifications { [center] list in
            let sms = list.filter { $0.request.identifier.hasPrefix("sms-") }
            let gone = sms.filter { n in
                let id = Int64(n.request.identifier.dropFirst(4)) ?? (n.request.content.userInfo["id"] as? Int64)
                return id.map { !unread.contains($0) } ?? false
            }.map { $0.request.identifier }
            if !gone.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: gone)
                // Some iOS versions leave a communication notification up after the first removal: once more.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { center.removeDeliveredNotifications(withIdentifiers: gone) }
            }
            done?(sms.count, gone.count)
        }
    }

    /// Removes delivered notifications of deleted messages.
    func clearSms(ids: [Int64]) {
        center.removeDeliveredNotifications(withIdentifiers: ids.map { "sms-\($0)" })
    }

    func updateBadge(_ n: Int) {
        center.setBadgeCount(n)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        switch response.actionIdentifier {
        case Self.copyAction:
            UIPasteboard.general.string = info["code"] as? String
        case Self.replyAction:
            if let text = (response as? UNTextInputNotificationResponse)?.userText, let addr = info["addr"] as? String {
                let sub = (info["sub"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
                Task { @MainActor in
                    AppModel.shared.sendSms(to: addr, body: text, sub: sub)
                    // Replying means it was read (as in Messages).
                    if let thread = info["thread"] as? Int64 { AppModel.shared.markRead(thread: thread) }
                    // On disk before iOS may suspend us: the outbox survives even if the app is then killed.
                    AppModel.shared.persistNow()
                    completionHandler()
                }
                return
            }
        case Self.callBackAction:
            if let n = info["callback"] as? String { Task { @MainActor in Router.shared.ask(n) } }
        case Self.remindAction:
            if let n = info["callback"] as? String { CallReminder.set(number: n, name: info["name"] as? String ?? n, minutes: 60) }
        case UNNotificationDefaultActionIdentifier:
            if let n = info["callback"] as? String {
                // A reminder asks to call at once; a missed call shows Recents, as in Phone.
                let reminder = response.notification.request.identifier.hasPrefix("remind-")
                Task { @MainActor in if reminder { Router.shared.ask(n) } else { Router.shared.tab = .recents } }
            }
            if let thread = info["thread"] as? Int64 {
                Task { @MainActor in Router.shared.open(thread: thread) }
            }
            if let page = info["page"] as? String { Task { @MainActor in Router.shared.page = Router.Page(rawValue: page) } }
        default:
            break
        }
        completionHandler()
    }
}

/// Contact photo or an iOS-style grey monogram, as PNG data for notifications.
enum AvatarImage {
    static func initials(_ name: String) -> String? {
        let letters = name.split(separator: " ").prefix(2).compactMap { $0.first }.filter { $0.isLetter }
        return letters.isEmpty ? nil : String(letters).uppercased()
    }

    static func png(name: String, photo: String?, side: CGFloat = 120) -> Data {
        let size = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            UIBezierPath(ovalIn: rect).addClip()
            if let photo, let data = Data(base64Encoded: photo), let img = UIImage(data: data) {
                let scale = max(side / img.size.width, side / img.size.height)
                let w = img.size.width * scale, h = img.size.height * scale
                img.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
                return
            }
            let colors = [UIColor(red: 0.65, green: 0.67, blue: 0.72, alpha: 1).cgColor,   // theme: ok, Apple's contact-avatar grey
                          UIColor(red: 0.52, green: 0.54, blue: 0.58, alpha: 1).cgColor] as CFArray   // theme: ok, Apple's contact-avatar grey
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: side), options: [])
            }
            if let text = initials(name) {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: side * 0.42, weight: .medium), .foregroundColor: UIColor.white]
                let t = text as NSString
                let ts = t.size(withAttributes: attrs)
                t.draw(at: CGPoint(x: (side - ts.width) / 2, y: (side - ts.height) / 2), withAttributes: attrs)
            } else if let symbol = UIImage(systemName: "person.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let d = side * 0.56
                symbol.draw(in: CGRect(x: (side - d) / 2, y: (side - d) / 2, width: d, height: d))
            }
        }
        return image.pngData() ?? Data()
    }
}


/// REGISTER: alerts at the chosen level (20 % by default, off with 0) and every 5 % below it, while not charging.
@MainActor
final class BatteryAlert: ObservableObject {
    static let shared = BatteryAlert()
    private static let levelKey = "register.battery.alert"
    /// Kept over a restart: iOS starts the app again in the background, and the same alert came once more.
    private static let lastKey = "register.battery.alerted"
    private var lastAlerted: Int? = UserDefaults.standard.object(forKey: "register.battery.alerted") as? Int {
        didSet { if lastAlerted != oldValue { UserDefaults.standard.set(lastAlerted, forKey: Self.lastKey) } }
    }

    /// 0 (off), 10, 15, 20, … 50.
    @Published var threshold: Int = UserDefaults.standard.object(forKey: "register.battery.alert") as? Int ?? 20 {
        didSet { UserDefaults.standard.set(threshold, forKey: Self.levelKey); lastAlerted = nil }
    }

    func update(level: Int, charging: Bool) {
        guard threshold > 0, level > 0 else { return }
        if charging || level > threshold { lastAlerted = nil; return }
        // At the threshold, then each 5 % step below it, once.
        let step = level - (level % 5)
        if let last = lastAlerted, step >= last { return }
        lastAlerted = step
        Notifications.shared.showLowBattery(level)
    }
}

/// REGISTER: tells you when you walk away from the Android phone, at any time (not only in a call): a weak-signal
/// warning, "out of range" when the link stays down for 30 s, and "back in range" after that. On by default; at most
/// one warning every 5 minutes. The out-of-range one is scheduled with a 30 s trigger the moment the link drops, so it
/// comes even while iOS keeps the app suspended, and is withdrawn if the link comes back first.
@MainActor
final class AwayAlert: ObservableObject {
    static let shared = AwayAlert()
    private static let key = "register.away.alert"
    private static let lostId = "away-lost", weakId = "away-weak", backId = "away-back"
    private var lastWeak: Date?
    private var lostScheduled = false

    @Published var enabled: Bool = UserDefaults.standard.object(forKey: "register.away.alert") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.key); if !enabled { withdrawAll() } }
    }

    private var center: UNUserNotificationCenter { .current() }

    /// The link went down (true) or came back (false). Bluetooth switched off or unpaired is not "away".
    func linkDown(_ down: Bool, state: TetherLink.State) {
        if down {
            guard enabled, !lostScheduled else { return }
            switch state { case .poweredOff, .unauthorized, .unpaired: return; default: break }
            lostScheduled = true
            let c = UNMutableNotificationContent()
            c.title = String(localized: "Away from the Android phone")
            c.body = String(localized: "The link is lost: calls and texts will not reach this iPhone until you are close again.")
            c.sound = .default
            c.threadIdentifier = "away"
            center.add(UNNotificationRequest(identifier: Self.lostId, content: c,
                                             trigger: UNTimeIntervalNotificationTrigger(timeInterval: 30, repeats: false)))
        } else {
            // REGISTER: not only when this run scheduled it: iOS may have ended and relaunched the app while the link
            // was down, and the "away" notice it had shown then stayed up after the link came back (2026-12-17).
            let scheduled = lostScheduled
            lostScheduled = false
            center.removePendingNotificationRequests(withIdentifiers: [Self.lostId])
            center.removeDeliveredNotifications(withIdentifiers: [Self.weakId])
            // Only when "away" was really shown: then say it is back (and take the old one away).
            let announce = enabled
            center.getDeliveredNotifications { [center] list in
                guard list.contains(where: { $0.request.identifier == Self.lostId }) else { return }
                center.removeDeliveredNotifications(withIdentifiers: [Self.lostId])
                guard announce || scheduled else { return }
                let c = UNMutableNotificationContent()
                c.title = String(localized: "Back in range")
                c.body = String(localized: "Linked to the Android phone again.")
                c.threadIdentifier = "away"
                center.add(UNNotificationRequest(identifier: Self.backId, content: c, trigger: nil))
                // The "back" notice only matters for a while: it goes by itself after 10 minutes if the app runs.
                DispatchQueue.main.asyncAfter(deadline: .now() + 600) { center.removeDeliveredNotifications(withIdentifiers: [Self.backId]) }
            }
        }
    }

    /// REGISTER: the app came to the front with the link up: no "away", "weak" or "back" notice is still needed.
    func linkUpOnOpen() {
        center.removePendingNotificationRequests(withIdentifiers: [Self.lostId])
        center.removeDeliveredNotifications(withIdentifiers: [Self.lostId, Self.weakId, Self.backId])
        lostScheduled = false
    }

    /// The signal became weak (true) or fine again (false).
    func weak(_ on: Bool) {
        guard enabled else { return }
        if !on { center.removeDeliveredNotifications(withIdentifiers: [Self.weakId]); return }
        if let l = lastWeak, Date().timeIntervalSince(l) < 300 { return }
        lastWeak = Date()
        let c = UNMutableNotificationContent()
        c.title = String(localized: "Weak signal")
        c.body = String(localized: "You are getting far from the Android phone; calls may break up.")
        c.threadIdentifier = "away"
        center.add(UNNotificationRequest(identifier: Self.weakId, content: c, trigger: nil))
    }

    private func withdrawAll() {
        lostScheduled = false
        center.removePendingNotificationRequests(withIdentifiers: [Self.lostId])
        center.removeDeliveredNotifications(withIdentifiers: [Self.lostId, Self.weakId, Self.backId])
    }
}
