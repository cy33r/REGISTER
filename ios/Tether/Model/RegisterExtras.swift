import Foundation
import TetherCore
import UIKit
import UserNotifications

/// REGISTER: advertising texts in a section of their own.
extension AppModel {
    static let spamKey = "register.spam.filter"

    private func spamMark(_ address: String) -> String {
        let k = PhoneNumber.matchKey(address)
        return k.isEmpty || address.contains(where: \.isLetter) ? address.lowercased() : k
    }

    /// Whether a conversation goes to Spam. The owner's own choice wins; never a contact, nobody the owner wrote to, and
    /// no one who ever sent a code, a bank's text, a parcel's… (its newest 40 texts count).
    func isSpam(address: String, messages: [Sms]) -> Bool {
        if let marked = data.spamMarks?[spamMark(address)] { return marked }
        guard spamFilterOn, name(for: address) == nil, !messages.contains(where: { !$0.incoming }) else { return false }
        guard let first = messages.max(by: { $0.date < $1.date }), verdict(first) == .advert else { return false }
        return !messages.sorted { $0.date > $1.date }.prefix(40).contains { verdict($0) == .kept }
    }

    func isSpam(thread: Int64) -> Bool {
        let m = data.sms.filter { $0.thread == thread }
        guard let a = m.last?.addr else { return false }
        return isSpam(address: a, messages: m)
    }

    private func verdict(_ m: Sms) -> SpamFilter.Verdict {
        if let v = spamVerdicts[m.id] { return v }
        let v = SpamFilter.judge(body: m.body, sender: m.addr)
        if m.id > 0 { spamVerdicts[m.id] = v }
        return v
    }

    /// "Not spam" / "Move to Spam" on a conversation.
    func markSpam(_ address: String, _ on: Bool) {
        var marks = data.spamMarks ?? [:]
        marks[spamMark(address)] = on
        setSpamMarks(marks)
        flash(on ? String(localized: "Moved to Spam") : String(localized: "Moved to Messages"))
    }

    /// Conversations in Messages, without the ones in Spam.
    var inbox: [Conversation] { conversations.filter { !$0.spam } }
    var spamConversations: [Conversation] { conversations.filter(\.spam) }
}

/// REGISTER: "remind me to call back": a notification on this iPhone that opens the call question.
enum CallReminder {
    static let choices: [(minutes: Int, title: String.LocalizationValue)] = [
        (30, "In 30 minutes"), (60, "In 1 hour"), (180, "In 3 hours"), (24 * 60, "Tomorrow at this time"),
    ]

    static func set(number: String, name: String, minutes: Int) {
        let c = UNMutableNotificationContent()
        c.title = String(localized: "Reminder: call back")
        c.body = name
        c.sound = .default
        c.userInfo = ["callback": number]
        c.threadIdentifier = "call-reminders"
        c.interruptionLevel = .timeSensitive
        // One reminder per number: a new one takes the old one's place.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "remind-\(PhoneNumber.digits(number))", content: c,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: Double(minutes) * 60, repeats: false)))
    }
}

/// REGISTER: recording the call on screen.
extension AppModel {
    func toggleRecording() {
        if recordingSince != nil { stopRecording(); return }
        guard let call = callScreen, call.state == "active" else { return }
        do {
            try CallRecorder.shared.start(number: call.number)
            recordingSince = Date()
            AppEvents.shared.add("call recording started")
        } catch {
            AppEvents.shared.add("call recording failed: \((error as NSError).code)")
            lastError = String(localized: "Recording could not start.")
        }
    }

    /// Also called when the last call ends.
    func stopRecording() {
        guard recordingSince != nil else { return }
        recordingSince = nil
        CallRecorder.shared.stop { MainActor.assumeIsolatedCompat { AppModel.shared.flash(String(localized: "Recording saved")) } }
    }
}
