import Perception
import PhotosUI
import SwiftUI
import TetherCore

/// New contact and Edit contact, laid out like the iPhone's own form: picture, names, then a group per kind with its green
/// "add" row. Saved on the Android phone.
struct ContactForm: View {
    @Environment(\.appModel) private var model
    @Environment(\.dismiss) private var dismiss
    /// Nil: a new one.
    let contact: Contact?
    /// A number to add (from the Keypad or Recents).
    var adding: String?

    /// `label`: the number's custom kind from the Android phone ("Satellite"); kept unless another kind is picked.
    struct PhoneRow: Identifiable { let id = UUID(); var number: String; var type: String; var label: String? = nil }
    private struct EmailRow: Identifiable { let id = UUID(); var address: String }
    @State private var first = ""
    @State private var last = ""
    @State private var company = ""
    @State private var phones: [PhoneRow] = []
    @State private var emails: [EmailRow] = []
    /// Nil: the row is not there.
    @State private var address: String?
    @State private var note: String?
    @State private var birthday: String?
    @State private var pickedPhoto: PhotosPickerItem?
    /// A new picture (Base64 JPEG); "" takes the old one away.
    @State private var picture: String?
    @State private var loaded = false
    private let types = ["mobile", "home", "work", "main", "other"]

    /// Picker tag for "keep the custom kind" (never sent: it goes out as type "other" with the label).
    static let custom = "custom"

    /// What the Android phone stores: a kept custom kind is sent with its label; picking a standard kind for a
    /// custom one sends an empty label (clears it); otherwise no label (protocol §5 contact.update).
    static func phone(from row: PhoneRow) -> Phone {
        let n = row.number.trimmingCharacters(in: .whitespaces)
        if row.type == custom, let label = row.label { return Phone(n: n, type: "other", label: label) }
        return Phone(n: n, type: row.type, label: row.label != nil ? "" : nil)
    }

    private func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var name: String { [trim(first), trim(last)].filter { !$0.isEmpty }.joined(separator: " ") }
    private var photo: String? { picture.map { $0.isEmpty ? nil : $0 } ?? contact?.photo }
    private var canSave: Bool { (!name.isEmpty || !trim(company).isEmpty) && model.linkState.isConnected }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        Avatar(name: name, photo: photo, size: 150)
                        PhotosPicker(selection: $pickedPhoto, matching: .images) {
                            Text(photo == nil ? "Add Photo" : "Change Photo").font(.v(.subheadline).weight(.semibold))
                                .padding(.horizontal, 18).padding(.vertical, 9).background(Look.fill, in: Capsule())
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("contact.photo")
                        if photo != nil { Button("Remove Photo", role: .destructive) { picture = ""; pickedPhoto = nil }.font(.v(.footnote)).buttonStyle(.borderless) }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    TextField("First name", text: $first).textContentType(.givenName).accessibilityIdentifier("contact.first")
                    TextField("Last name", text: $last).textContentType(.familyName).accessibilityIdentifier("contact.last")
                    TextField("Company", text: $company).textContentType(.organizationName)
                }
                Section {
                    ForEach($phones) { $p in
                        HStack {
                            remove { phones.removeAll { $0.id == p.id } }
                            Picker("", selection: $p.type) {
                                if let label = p.label { Text(verbatim: label).tag(Self.custom) }
                                ForEach(types, id: \.self) { Text(LocalizedStringKey($0.capitalized)).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                            Divider()
                            TextField("Phone", text: $p.number).keyboardType(.phonePad)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                    add("Add phone") { phones.append(PhoneRow(number: "", type: "mobile")) }
                }
                Section {
                    ForEach($emails) { $e in
                        HStack {
                            remove { emails.removeAll { $0.id == e.id } }
                            TextField("Email", text: $e.address).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                    add("Add email") { emails.append(EmailRow(address: "")) }
                }
                Section {
                    if address != nil {
                        HStack(alignment: .top) {
                            remove { address = nil }
                            TextField("Address", text: Binding(get: { address ?? "" }, set: { address = $0 }), axis: .vertical)
                        }
                    } else { add("Add address") { address = "" } }
                }
                Section {
                    if let b = birthday {
                        HStack {
                            remove { birthday = nil }
                            DatePicker("Birthday", selection: Binding(get: { Birthday.date(b) ?? Date() }, set: { birthday = Birthday.text($0) }),
                                       in: ...Date(), displayedComponents: .date)
                                .environment(\.calendar, Fa.calendar).environment(\.locale, Fa.locale)
                        }
                    } else { add("Add birthday") { birthday = Birthday.text(Date()) } }
                }
                Section {
                    if note != nil {
                        HStack(alignment: .top) {
                            remove { note = nil }
                            TextField("Note", text: Binding(get: { note ?? "" }, set: { note = $0 }), axis: .vertical).lineLimit(3...8)
                        }
                    } else { add("Add note") { note = "" } }
                } footer: {
                    Text(contact == nil ? "The contact is saved on your Android phone." : "Changes are saved on your Android phone.")
                }
            }
            .listSectionSpacingCompat(14)
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneButton()
            .navigationTitle(contact == nil ? "New contact" : "Edit contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(Text("Cancel")).accessibilityIdentifier("contact.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { save(); dismiss() } label: { Image(systemName: "checkmark").fontWeight(.semibold) }
                        .disabled(!canSave).accessibilityLabel(Text("Save")).accessibilityIdentifier("contact.save")
                }
            }
            .onAppear(perform: load)
            .onChangeCompat(of: pickedPhoto) { item in
                guard let item else { return }
                Task {
                    guard let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) else { return }
                    picture = Self.jpeg(img)
                }
            }
        }
    }

    private func add(_ title: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button { withAnimation { run() } } label: {
            HStack(spacing: 14) {
                Image(systemName: "plus.circle.fill").font(.system(size: 21)).symbolRenderingMode(.palette).foregroundStyle(.white, Look.on)
                Text(title).foregroundStyle(Look.ink)
            }
        }
    }

    private func remove(_ run: @escaping () -> Void) -> some View {
        Button { withAnimation { run() } } label: {
            Image(systemName: "minus.circle.fill").font(.system(size: 21)).symbolRenderingMode(.palette).foregroundStyle(.white, Look.end)
        }
        .buttonStyle(.borderless).accessibilityLabel(Text("Remove"))
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let c = contact {
            first = c.more?.first ?? (c.more?.last == nil ? c.name : ""); last = c.more?.last ?? ""
            company = c.more?.company ?? ""; address = c.more?.address; note = c.more?.note; birthday = c.more?.birthday
            phones = c.phones.map { p in
                let label = p.label.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
                return PhoneRow(number: p.n, type: label != nil ? Self.custom : (types.contains(p.type) ? p.type : "other"), label: label)
            }
            emails = c.emails.map { EmailRow(address: $0) }
        }
        if let adding { phones.append(PhoneRow(number: adding, type: "mobile")) } else if contact == nil { phones = [PhoneRow(number: "", type: "mobile")] }
    }

    private func save() {
        let ps = phones.map { Self.phone(from: $0) }.filter { !$0.n.isEmpty }
        let es = emails.map { trim($0.address) }.filter { !$0.isEmpty }
        // Only what changed: a contact with two addresses keeps both while the form shows the first and nobody touches it.
        func changed(_ now: String?, _ was: String?) -> String? { let n = trim(now ?? ""); return n == (was ?? "") ? nil : n }
        let was = contact?.more
        let more = ContactMore(first: trim(first), last: trim(last), company: changed(company, was?.company), address: changed(address, was?.address),
                               birthday: changed(birthday, was?.birthday), note: changed(note, was?.note), pic: picture)
        let shown = name.isEmpty ? trim(company) : name
        if let c = contact { model.updateContact(id: c.id, name: shown, phones: ps, emails: es, more: more) }
        else { model.addContact(name: shown, phones: ps, emails: es, more: more) }
    }

    /// Square, 320 points, small enough for one message.
    static func jpeg(_ img: UIImage) -> String? {
        let side: CGFloat = 320, scale = max(side / img.size.width, side / img.size.height)
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let out = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).image { _ in
            let w = img.size.width * scale, h = img.size.height * scale
            img.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }
        for q in [0.75, 0.55, 0.35, 0.2] as [CGFloat] {
            if let d = out.jpegData(compressionQuality: q), d.count <= 30_000 { return d.base64EncodedString() }
        }
        return nil
    }
}

private extension View {
    @ViewBuilder func listSectionSpacingCompat(_ v: CGFloat) -> some View {
        if #available(iOS 17.0, *) { listSectionSpacing(v) } else { self }
    }
}

/// A birthday as Android keeps it: always the Gregorian "yyyy-MM-dd", or "--MM-dd" without a year.
enum Birthday {
    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static func text(_ d: Date) -> String { format.string(from: d) }
    static func date(_ s: String) -> Date? { format.date(from: s.hasPrefix("--") ? "2000" + s.dropFirst(1) : s) }
    static func shown(_ s: String) -> String {
        guard let d = date(s) else { return s }
        return s.hasPrefix("--") ? d.formatted(Fa.dateTime.day().month(.wide)) : d.formatted(Fa.style(date: .long, time: .omitted))
    }
}

/// One contact out of the list.
struct ContactPicker: View {
    @Environment(\.appModel) private var model
    @Environment(\.dismiss) private var dismiss
    let pick: (Contact) -> Void
    @State private var search = ""

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        NavigationStack {
            List(model.data.contacts.filter { SearchText.matches(search, names: [$0.name], numbers: $0.phones.map(\.n)) }) { c in
                Button { pick(c) } label: { ContactLine(contact: c).foregroundStyle(Look.ink) }
            }
            .listStyle(.plain)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search"))
            .navigationTitle("Contacts").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(Text("Cancel")) }
            }
        }
    }
}

/// "Create New Contact" and "Add to Existing Contact" for a number.
struct SaveNumber: ViewModifier {
    enum Way: Identifiable { case new, existing; var id: Self { self } }
    let number: String
    @Binding var way: Way?

    func body(content: Content) -> some View {
        content.sheet(item: $way) { w in
            Sheet(number: number, way: w).environment(\.appModel, AppModel.shared).environment(\.router, Router.shared)
        }
    }

    private struct Sheet: View {
        let number: String
        let way: Way
        @State private var to: Contact?

        var body: some View {
            if way == .existing && to == nil { ContactPicker { to = $0 } } else { ContactForm(contact: to, adding: number) }
        }
    }
}
