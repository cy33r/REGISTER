import Perception
import SwiftUI
import TetherCore

struct ContactsView: View {
    @Environment(\.appModel) private var model
    @State private var search = ""
    @State private var adding = false
    @State private var importing = false

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        NavigationStack {
            let parts = sections
            ScrollViewReader { proxy in
            List {
                // By first letter with the last name bold, as in the iPhone's Contacts.
                ForEach(parts) { part in
                    Section {
                        ForEach(part.contacts) { c in
                            NavigationLink { ContactDetailView(contact: c) } label: { ContactLine(contact: c) }
                                .accessibilityIdentifier("contact.\(c.id)")
                        }
                    } header: { Text(verbatim: part.letter).id(part.id) }
                }
            }
            .overlay(alignment: .trailing) {
                if search.isEmpty && parts.count > 3 {
                    LetterIndex(letters: parts.map(\.letter)) { i in proxy.scrollTo(parts[i].id, anchor: .top) }
                }
            }
            .listStyle(.plain)
            .accessibilityIdentifier("contacts.list")
            .overlay {
                if model.data.contacts.isEmpty { EmptyStateView("No contacts", systemImage: "person.crop.circle") }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search"))
            .scrollDismissesKeyboard(.immediately)
            .refreshable { model.requestSync() }
            }
            .navigationTitle("Contacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { hideKeyboard(); adding = true } label: { Label("New contact", systemImage: "person.badge.plus") }
                        Button { hideKeyboard(); importing = true } label: { Label("Import from iPhone", systemImage: "square.and.arrow.down") }
                    } label: { Image(systemName: "plus").accessibilityLabel(Text("Add")) }
                    .disabled(!model.linkState.isConnected)
                    .accessibilityIdentifier("contacts.add")
                }
            }
            .sheet(isPresented: $adding) { ContactForm(contact: nil).environment(\.appModel, AppModel.shared).environment(\.router, Router.shared) }
            .sheet(isPresented: $importing) { ContactImportView().environment(\.appModel, AppModel.shared).environment(\.router, Router.shared) }
            #if DEBUG
            .onAppear { if ProcessInfo.processInfo.arguments.contains("-TetherDemoImport") { importing = true } }   // screenshots
            #endif
        }
    }

    private struct Part: Identifiable { let id: Int; let letter: String; var contacts: [Contact] }

    /// Contacts in a row with one first letter (the list comes sorted by name from the Android phone).
    private struct PartsKey: Equatable { let version: String; let count: Int; let search: String }
    @State private var partsMemo = Memo<PartsKey, [Part]>()
    private var sections: [Part] {
        partsMemo(PartsKey(version: model.data.contactsVersion, count: model.data.contacts.count, search: search)) { split() }
    }

    private func split() -> [Part] {
        var out: [Part] = []
        for c in filtered {
            let first = SearchText.fold(c.name.trimmingCharacters(in: .whitespaces)).first
            let letter = first.flatMap { $0.isLetter ? $0.uppercased() : nil } ?? "#"
            if out.last?.letter == letter { out[out.count - 1].contacts.append(c) } else { out.append(Part(id: out.count, letter: letter, contacts: [c])) }
        }
        return out
    }

    private var filtered: [Contact] {
        guard !search.isEmpty else { return model.data.contacts }
        return model.data.contacts.filter { c in
            SearchText.matches(search, names: [c.name] + c.emails, numbers: c.phones.map(\.n))
        }
    }
}

struct ContactLine: View {
    let contact: Contact

    var body: some View {
        HStack(spacing: 15) {
            Avatar(name: contact.name, photo: contact.photo, size: 45)
            name.lineLimit(1)
        }
    }

    /// "Sara **Mohammadi**"; a name Android keeps in one piece is all bold.
    private var name: Text {
        guard let first = contact.more?.first, let last = contact.more?.last, contact.name == first + " " + last else { return Text(verbatim: contact.name).bold() }
        return Text(verbatim: first + " ") + Text(verbatim: last).bold()
    }
}

/// The letters at the side of Contacts: a tap or a finger moved over them goes there.
private struct LetterIndex: View {
    let letters: [String]
    let go: (Int) -> Void
    @State private var last = -1

    var body: some View {
        GeometryReader { geo in
            let height = min(CGFloat(letters.count) * 15, geo.size.height - 40)
            VStack(spacing: 0) {
                ForEach(Array(letters.enumerated()), id: \.offset) { _, l in
                    Text(verbatim: l).font(.system(size: 11, weight: .semibold)).minimumScaleFactor(0.4).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .foregroundStyle(Look.accent)
            .frame(width: 20, height: height).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let i = min(letters.count - 1, max(0, Int(v.location.y / height * CGFloat(letters.count))))
                if i != last { last = i; go(i); UISelectionFeedbackGenerator().selectionChanged() }
            }.onEnded { _ in last = -1 })
            .frame(maxHeight: .infinity)
        }
        .frame(width: 20)
        .accessibilityHidden(true)
    }
}

struct ContactDetailView: View {
    @Environment(\.appModel) private var model
    /// The contact as it was when the row was tapped; the live copy follows edits and re-syncs.
    let original: Contact
    @State private var editing = false
    @State private var confirmBlock = false

    init(contact: Contact) { original = contact }
    private var contact: Contact { model.data.contacts.first { $0.id == original.id } ?? original }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        List {
            Section {
                ContactHeader(name: contact.name, photo: contact.photo,
                              message: contact.phones.first.map { p in { openThread(p.n) } },
                              call: contact.phones.first.map { p in { model.call(p.n, rememberedFor: p.n) } })
            }
            Section {
                ForEach(contact.phones, id: \.self) { p in
                    HStack {
                        VStack(alignment: .leading) {
                            Group {
                                if let label = p.label, !label.trimmingCharacters(in: .whitespaces).isEmpty { Text(verbatim: label) }
                                else { Text(LocalizedStringKey(p.type.capitalized)) }
                            }
                            .font(.v(.caption)).foregroundStyle(.secondary)
                            Text(model.formatted(p.n)).environment(\.layoutDirection, .leftToRight)
                        }
                        Spacer()
                        Button { openThread(p.n) } label: { Image(systemName: "message.fill").accessibilityLabel(Text("Message")) }.buttonStyle(.borderless)
                        Button { model.call(p.n, rememberedFor: p.n) } label: { Image(systemName: "phone.fill").accessibilityLabel(Text("Call")) }
                            .buttonStyle(.borderless).padding(.leading, 12)
                    }
                }
                ForEach(contact.emails, id: \.self) { e in
                    VStack(alignment: .leading) {
                        Text("Email").font(.v(.caption)).foregroundStyle(.secondary)
                        Text(e)
                    }
                }
            }
            if let m = contact.more, m.company ?? m.address ?? m.birthday ?? m.note != nil {
                Section {
                    detail("Company", m.company)
                    detail("Address", m.address)
                    detail("Birthday", m.birthday.map(Birthday.shown))
                    detail("Note", m.note)
                }
            }
            if !contact.phones.isEmpty {
                Section {
                    // Like Contacts: one row for the whole contact (all of its numbers).
                    let blocked = contact.phones.contains { model.isBlocked($0.n) }
                    Button(role: blocked ? nil : .destructive) {
                        if blocked { for p in contact.phones where model.isBlocked(p.n) { model.setBlocked(p.n, false) } }
                        else { confirmBlock = true }
                    } label: {
                        Text(blocked ? "Unblock this Caller" : "Block this Caller").foregroundStyle(blocked ? Color.accentColor : .red)
                    }
                    .disabled(!model.linkState.isConnected)
                    .accessibilityIdentifier("contact.block")
                }
            }
        }
        .accessibilityIdentifier("contact.detail")
        .confirmationDialog(contact.name, isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block Contact", role: .destructive) { for p in contact.phones { model.setBlocked(p.n, true) } }
        } message: {
            Text("You will not receive phone calls or messages from people on the block list.")
        }
        .edgeBack()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { model.setStarred(contact.id, !contact.starred) } label: {
                    Image(systemName: contact.starred ? "star.fill" : "star").foregroundStyle(contact.starred ? .yellow : .accentColor)
                }
                .accessibilityLabel(Text(contact.starred ? "Remove from Favourites" : "Add to Favourites"))
                .disabled(!model.linkState.isConnected)
                .accessibilityIdentifier("contact.star")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Edit") { editing = true }.disabled(!model.linkState.isConnected)
                    .accessibilityIdentifier("contact.edit")
            }
        }
        .sheet(isPresented: $editing) {
            ContactForm(contact: contact).environment(\.appModel, AppModel.shared).environment(\.router, Router.shared)
        }
    }

    @ViewBuilder private func detail(_ title: LocalizedStringKey, _ text: String?) -> some View {
        if let text {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.v(.caption)).foregroundStyle(.secondary)
                Text(verbatim: text).textSelection(.enabled)
            }
        }
    }

    private func openThread(_ number: String) {
        if let t = model.thread(for: number) {
            Router.shared.open(thread: t)
        } else {
            Router.shared.compose(to: number)   // no conversation yet: a new message to this number
        }
    }
}
