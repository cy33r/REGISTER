import AuthenticationServices
import SwiftUI

/// REGISTER Codes: an AutoFill provider (iOS 18+) that offers the one-time codes of texts that reached the Android
/// phone in the last 15 minutes. In a code field: AutoFill (the key on the keyboard, or the field's menu) › REGISTER;
/// in any other field: AutoFill › Passwords › REGISTER inserts the chosen code as text.
/// Turned on in Settings › General › AutoFill & Passwords › REGISTER.
final class CredentialProviderViewController: ASCredentialProviderViewController {
    private enum Mode { case oneTimeCode, text }

    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        show(.oneTimeCode)
    }

    override func prepareInterfaceForUserChoosingTextToInsert() {
        show(.text)
    }

    override func prepareInterfaceForExtensionConfiguration() {
        show(nil)
    }

    private func show(_ mode: Mode?) {
        let view = CodesList(entries: CodeStore.recent(), available: CodeStore.available, configuring: mode == nil,
            pick: { [weak self] code in self?.finish(code, mode) },
            cancel: { [weak self] in self?.cancel(configuring: mode == nil) })
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func finish(_ code: String, _ mode: Mode?) {
        switch mode {
        case .oneTimeCode: extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code), completionHandler: nil)
        case .text: extensionContext.completeRequest(withTextToInsert: code, completionHandler: nil)
        case nil: extensionContext.completeExtensionConfigurationRequest()
        }
    }

    private func cancel(configuring: Bool) {
        if configuring { extensionContext.completeExtensionConfigurationRequest(); return }
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
    }
}

private struct CodesList: View {
    let entries: [CodeStore.Entry]
    let available: Bool
    let configuring: Bool
    let pick: (String) -> Void
    let cancel: () -> Void

    private var fa: Bool { (Locale.preferredLanguages.first ?? "").hasPrefix("fa") }
    private func t(_ persian: String, _ english: String) -> String { fa ? persian : english }

    var body: some View {
        NavigationView {
            List {
                if configuring {
                    Text(t("کدهای یکبار مصرف پیامک‌هایی که به گوشی اندروید می‌رسند اینجا پیشنهاد می‌شوند.",
                           "ONE-TIME CODES FROM TEXTS THAT REACH THE ANDROID PHONE ARE OFFERED HERE."))
                }
                if !available {
                    Text(t("این امضا گروه برنامه (App Group) ندارد، پس REGISTER نمی‌تواند کدها را اینجا بفرستد.",
                           "THIS SIGNATURE HAS NO APP GROUP, SO REGISTER CANNOT PASS CODES HERE."))
                        .foregroundColor(.secondary)
                } else if entries.isEmpty {
                    Text(t("در ۱۵ دقیقهٔ گذشته کدی نیامده.", "NO CODES IN THE LAST 15 MINUTES."))
                        .foregroundColor(.secondary)
                } else if !configuring {
                    ForEach(entries, id: \.date) { e in
                        Button { pick(e.code) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(e.code).font(.system(.title2, design: .monospaced)).bold()
                                Text("\(e.from) · \(ago(e.date))").font(.footnote).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(t("کدها", "CODES"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(configuring ? t("تمام", "DONE") : t("لغو", "CANCEL"), action: cancel)
                }
            }
        }
        .environment(\.layoutDirection, fa ? .rightToLeft : .leftToRight)
    }

    private func ago(_ ms: Int64) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: fa ? "fa" : "en")
        let s = f.localizedString(for: Date(timeIntervalSince1970: TimeInterval(ms) / 1000), relativeTo: Date())
        return fa ? s : s.uppercased()
    }
}
