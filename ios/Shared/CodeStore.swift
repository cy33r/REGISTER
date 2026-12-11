import Foundation

/// REGISTER: the one-time codes of recent texts, kept where the app and the REGISTER Codes AutoFill extension both
/// see them (an app group). Compiled into both targets.
///
/// The group's name depends on how the app was signed: Feather and other re-signers often rename it. So the groups
/// named in the bundle's embedded provisioning profile are tried first, then "group.<the app's bundle id>". With
/// no reachable group (a signature without app groups) nothing is shared and the extension says so.
enum CodeStore {
    struct Entry: Codable, Equatable {
        var code: String
        var from: String
        var date: Int64   // ms since 1970
    }

    /// Codes older than this are not offered.
    static let maxAge: TimeInterval = 15 * 60
    private static let key = "register.codes"

    static var defaults: UserDefaults? {
        for g in groupCandidates() where FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g) != nil {
            if let d = UserDefaults(suiteName: g) { return d }
        }
        return nil
    }

    static var available: Bool { defaults != nil }

    static func recent(now: Date = Date()) -> [Entry] {
        guard let data = defaults?.data(forKey: key), let all = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        let since = Int64((now.timeIntervalSince1970 - maxAge) * 1000)
        return all.filter { $0.date >= since }.sorted { $0.date > $1.date }
    }

    static func add(_ e: Entry) {
        guard let d = defaults else { return }
        var all = recent()
        all.removeAll { $0.code == e.code && $0.from == e.from }
        all.insert(e, at: 0)
        if let data = try? JSONEncoder().encode(Array(all.prefix(10))) { d.set(data, forKey: key) }
    }

    static func remove(_ code: String) {
        guard let d = defaults else { return }
        let all = recent().filter { $0.code != code }
        if let data = try? JSONEncoder().encode(all) { d.set(data, forKey: key) }
    }

    // MARK: which group

    /// The app's bundle id: an extension's own id is the app's plus ".codes".
    static var appBundleID: String {
        let id = Bundle.main.bundleIdentifier ?? ""
        return id.hasSuffix(".codes") ? String(id.dropLast(".codes".count)) : id
    }

    static func groupCandidates() -> [String] {
        var out = profileGroups().filter { !$0.contains("*") }
        let own = "group." + appBundleID
        if !out.contains(own) { out.append(own) }
        return out
    }

    /// com.apple.security.application-groups from embedded.mobileprovision (a signed plist: the XML is read out of it).
    static func profileGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
              let ent = plist["Entitlements"] as? [String: Any] else { return [] }
        return ent["com.apple.security.application-groups"] as? [String] ?? []
    }
}
