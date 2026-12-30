import Perception
import SwiftUI
import TetherCore

struct RecentsView: View {
    @Environment(\.appModel) private var model
    @State private var missedOnly = false
    @State private var search = ""
    @State private var blocking: String?
    @State private var clearing = false
    @State private var selected = Set<Int64>()
    @State private var editMode: EditMode = .inactive
    /// The line whose ⓘ was tapped.
    @State private var info: RecentGroup?

    private func open(_ p: Router.Page) { withAnimation(.easeInOut(duration: 0.25)) { Router.shared.page = p } }

    private func message(_ num: String) {
        Router.shared.tab = .messages
        if let t = model.thread(for: num) { Router.shared.openThread = t } else { Router.shared.compose(to: num) }
    }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        NavigationStack {
            List(selection: editMode.isEditing ? $selected : nil) {
                // REGISTER: calls in a row from one number in the same direction are one line with a count, per day.
                ForEach(rows) { g in row(g).tag(g.id) }
            }
            .environment(\.editMode, $editMode)
            .listStyle(.plain)
            .accessibilityIdentifier("recents.list")
            .navigationDestination(isPresented: Binding(get: { info != nil }, set: { if !$0 { info = nil } })) {
                if let g = info { CallInfoView(num: g.first.num, ids: g.ids, message: message) }
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable { model.requestSync() }
            .onAppear { model.markRecentsSeen() }
            // Seen only while the user can see it: a call missed in the background keeps its badge.
            .onChangeCompat(of: model.data.recents.first?.id) { _ in if Router.shared.tab == .recents && model.appActive { model.markRecentsSeen() } }
            .onChangeCompat(of: model.appActive) { on in if on && Router.shared.tab == .recents { model.markRecentsSeen() } }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search"))
            .overlay {
                if !search.isEmpty && entries.isEmpty { EmptyStateView(searchText: search) }
            }
            .overlay {
                if model.data.recents.isEmpty { EmptyStateView("No recent calls", systemImage: "clock") }
            }
            .navigationTitle("Recents")
            .confirmationDialog(blocking.map { model.displayName($0) } ?? "",
                                isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } }), titleVisibility: .visible) {
                if let n = blocking { Button("Block Contact", role: .destructive) { model.setBlocked(n, true) } }
            } message: {
                Text("You will not receive phone calls or messages from people on the block list.")
            }
            .confirmationDialog("Clear All Recents", isPresented: $clearing, titleVisibility: .hidden) {
                Button("Clear All Recents", role: .destructive) { model.clearRecents() }
            } message: {
                Text("The call history will be deleted from your Android phone and all your devices.")
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if editMode.isEditing {
                        if selected.isEmpty {
                            Button("Clear") { clearing = true }.disabled(!model.linkState.isConnected)
                                .accessibilityIdentifier("recents.clear")
                        } else {
                            Button("Delete (\(Fa.number(selected.count)))", role: .destructive) {
                                let ids = rows.filter { selected.contains($0.id) }.flatMap(\.ids)
                                model.deleteRecents(ids); selected = []; editMode = .inactive
                            }
                            .disabled(!model.linkState.isConnected)
                        }
                    } else {
                        Button("Edit") { withAnimation { editMode = .active; selected = [] } }
                            .disabled(model.data.recents.isEmpty)
                            .accessibilityIdentifier("recents.edit")
                    }
                }
                ToolbarItem(placement: .principal) {
                    if !editMode.isEditing {
                        Picker("Filter", selection: $missedOnly) {
                            Text("All").tag(false)
                            Text("Missed").tag(true)
                        }
                        .pickerStyle(.segmented).frame(width: 190)
                        .accessibilityIdentifier("recents.filter")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if editMode.isEditing {
                        Button { withAnimation { editMode = .inactive; selected = [] } } label: { Text("Done").fontWeight(.semibold) }
                    } else {
                        Menu {
                            Button { Router.shared.tab = .recents } label: { Label("Calls", systemImage: "checkmark") }
                            Button { open(.voicemail) } label: { Label("Voicemail", systemImage: "recordingtape") }
                            Button { open(.recordings) } label: { Label("Call recordings", systemImage: "waveform") }
                            Button { open(.files) } label: { Label("Files", systemImage: "folder") }
                            Divider()
                            Button { open(.settings) } label: { Label("Settings and link", systemImage: "gearshape") }
                        } label: { Image(systemName: "line.3.horizontal.decrease") }
                        .accessibilityLabel(Text("More")).accessibilityIdentifier("recents.menu")
                    }
                }
            }
        }
    }

    private func row(_ g: RecentGroup) -> some View {
        let e = g.first
        let missed = e.type == 3 || e.type == 5
        let name = model.callName(e)
        return HStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Avatar(name: name, photo: model.photo(for: e.num), size: 45)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(name + (g.count > 1 ? " (\(Fa.number(g.count)))" : "")).font(.v(.body).weight(.semibold)).lineLimit(1)
                                .foregroundStyle(missed ? Look.missed : Look.ink)
                            HStack(spacing: 5) {
                                if e.type == 2 { Image(systemName: "arrow.up.forward").font(.system(size: 11, weight: .medium)) }
                                if let sim = model.simName(e.sub) { Text(verbatim: sim).lineLimit(1) } else { Text(CallKind.title(e.type)) }
                            }
                            .font(.v(.subheadline)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Text(recentTime(e.date)).font(.v(.subheadline)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    // In Edit a tap selects the line (the List's own selection) instead of calling.
                    .simultaneousGesture(TapGesture().onEnded { if !editMode.isEditing { model.dial(e.num, sub: e.sub) } })
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("recent.\(e.id)")
                    if !editMode.isEditing {
                        Button { info = g } label: { InfoSign() }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("Call details"))
                            .accessibilityIdentifier("recent.info.\(e.id)")
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    // Like Phone: a swipe deletes the entry at once (from the Android phone and every device).
                    Button(role: .destructive) { model.deleteRecents(g.ids) } label: { Label("Delete", systemImage: "trash") }
                    Button { message(e.num) } label: { Label("Message", systemImage: "message") }.tint(.blue)
                }
                .contextMenu {
                    Button { model.dial(e.num, sub: e.sub) } label: { Label("Call", systemImage: "phone") }
                    Button { message(e.num) } label: { Label("Message", systemImage: "message") }
                    Button { UIPasteboard.general.string = e.num } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Menu {
                        ForEach(CallReminder.choices) { c in
                            Button(c.title) {
                                CallReminder.set(number: e.num, name: name, minutes: c.minutes)
                                model.flash(String(localized: "Reminder set"))
                            }
                        }
                    } label: { Label("Remind me to call", systemImage: "bell.badge") }
                    if model.isBlocked(e.num) {
                        Button { model.setBlocked(e.num, false) } label: { Label("Unblock this Caller", systemImage: "hand.raised.slash") }
                    } else {
                        Button(role: .destructive) { blocking = e.num } label: { Label("Block this Caller", systemImage: "hand.raised") }
                    }
                    Button(role: .destructive) { model.deleteRecents(g.ids) } label: { Label("Delete from Recents", systemImage: "trash") }
                }
    }

    /// One line of Recents: a call, or several in a row from one number in the same direction.
    struct RecentGroup: Identifiable {
        var first: CallEntry
        var ids: [Int64]
        var count: Int { ids.count }
        var id: Int64 { first.id }
    }

    private struct RowsKey: Equatable { let calls: [CallEntry]; let day: Date }
    @State private var rowsMemo = Memo<RowsKey, [RecentGroup]>()
    private var rows: [RecentGroup] {
        let list = entries
        return rowsMemo(RowsKey(calls: list, day: Calendar.current.startOfDay(for: Date()))) { grouped(list) }
    }

    private func grouped(_ entries: [CallEntry]) -> [RecentGroup] {
        let cal = Fa.calendar
        var out: [RecentGroup] = []
        var day: DateComponents?
        for e in entries {
            let key = cal.dateComponents([.year, .month, .day], from: Date(millis: e.date))
            let missed = e.type == 3 || e.type == 5
            if key == day, var last = out.last, last.first.num == e.num,
               (last.first.type == 3 || last.first.type == 5) == missed, last.first.type == e.type || missed {
                last.ids.append(e.id); out[out.count - 1] = last
            } else {
                out.append(RecentGroup(first: e, ids: [e.id]))
            }
            day = key
        }
        return out
    }

    /// "14:20" today, then "Yesterday", the weekday within a week, else the date: as Phone writes it.
    private func recentTime(_ ms: Int64) -> String {
        let d = Date(millis: ms), cal = Fa.calendar
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day, (2..<7).contains(days) {
            return d.formatted(Fa.dateTime.weekday(.wide))
        }
        return shortTime(ms)
    }

    private var entries: [CallEntry] {
        var list = model.data.recents
        if missedOnly { list = list.filter { $0.type == 3 || $0.type == 5 } }
        if !search.isEmpty {
            list = list.filter { e in SearchText.matches(search, names: [e.name ?? "", model.name(for: e.num) ?? ""], numbers: [e.num]) }
        }
        return Array(list.prefix(500))
    }
}

/// The round ⓘ at the end of a line.
struct InfoSign: View {
    var body: some View {
        Image(systemName: "info").font(.system(size: 16, weight: .semibold)).foregroundStyle(Look.accent)
            .frame(width: 36, height: 36).background(Look.fill.opacity(0.6), in: Circle())
    }
}

/// The Android phone's starred contacts, a tab of their own as in Phone: a tap calls, ⓘ opens the contact.
struct FavouritesView: View {
    @Environment(\.appModel) private var model
    @State private var info: Contact?
    @State private var adding = false
    @State private var editMode: EditMode = .inactive

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        NavigationStack {
            List {
                ForEach(model.favourites) { c in
                    HStack(spacing: 12) {
                        HStack(spacing: 12) {
                            Avatar(name: c.name, photo: c.photo, size: 45)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.name).font(.v(.body).weight(.semibold)).lineLimit(1)
                                if let p = c.phones.first {
                                    HStack(spacing: 5) {
                                        Image(systemName: "phone.fill").font(.system(size: 11))
                                        Text(LocalizedStringKey(p.type.capitalized))
                                    }
                                    .font(.v(.subheadline)).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if !editMode.isEditing, let p = c.phones.first { model.call(p.n, rememberedFor: p.n) } }
                        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                        if !editMode.isEditing {
                            Button { info = c } label: { InfoSign() }.buttonStyle(.borderless)
                                .accessibilityLabel(Text("Contact details")).accessibilityIdentifier("favourite.info.\(c.id)")
                        }
                    }
                }
                .onDelete { at in for c in at.map({ model.favourites[$0] }) { model.setStarred(c.id, false) } }
            }
            .listStyle(.plain)
            .environment(\.editMode, $editMode)
            .overlay { if model.favourites.isEmpty { EmptyStateView("No Favourites", systemImage: "star") } }
            .navigationTitle("Favourites")
            .navigationDestination(isPresented: Binding(get: { info != nil }, set: { if !$0 { info = nil } })) {
                if let c = info { ContactDetailView(contact: c) }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(editMode.isEditing ? "Done" : "Edit") { withAnimation { editMode = editMode.isEditing ? .inactive : .active } }
                        .disabled(model.favourites.isEmpty || !model.linkState.isConnected)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { adding = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel(Text("Add")).disabled(!model.linkState.isConnected)
                }
            }
            .sheet(isPresented: $adding) {
                ContactPicker { c in adding = false; model.setStarred(c.id, true) }.environment(\.appModel, AppModel.shared)
            }
        }
    }
}

/// A call-log entry's kind, in signs and words.
enum CallKind {
    static func icon(_ type: Int) -> String {
        switch type {
        case 1: "phone.arrow.down.left.fill"
        case 2: "phone.arrow.up.right.fill"
        case 3, 5: "phone.down.fill"
        case 6: "nosign"
        default: "phone.fill"
        }
    }

    static func title(_ type: Int) -> LocalizedStringKey {
        switch type {
        case 1: "Incoming call"
        case 2: "Outgoing call"
        case 3, 5: "Missed call"
        case 6: "Blocked"
        default: "Call"
        }
    }
}

/// ⓘ on a line of Recents: who it was, Message and Call, and each call with its time and length.
struct CallInfoView: View {
    @Environment(\.appModel) private var model
    @Environment(\.dismiss) private var dismiss
    let num: String
    let ids: [Int64]
    let message: (String) -> Void
    @State private var confirmBlock = false
    @State private var saving: SaveNumber.Way?

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let calls = model.data.recents.filter { ids.contains($0.id) }
        let name = calls.first.map { model.callName($0) } ?? model.displayName(num)
        let contact = model.contact(for: num)
        List {
            Section {
                ContactHeader(name: name, photo: model.photo(for: num)) { message(num) } call: { model.dial(num, sub: calls.first?.sub) }
            }
            Section {
                ForEach(calls) { c in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CallKind.title(c.type)).foregroundStyle(c.type == 3 || c.type == 5 ? Look.missed : Look.ink)
                            Text(verbatim: transcriptTime(c.date) + (model.simName(c.sub).map { " · " + $0 } ?? ""))
                                .font(.v(.subheadline)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if c.dur > 0 { Text(Fa.duration(Int(c.dur))).foregroundStyle(.secondary).monospacedDigit() }
                    }
                }
            }
            Section {
                if let contact {
                    NavigationLink { ContactDetailView(contact: contact) } label: { Text("Contact details") }
                } else if !num.isEmpty {
                    Button("Create New Contact") { saving = .new }.disabled(!model.linkState.isConnected)
                    Button("Add to Existing Contact") { saving = .existing }.disabled(!model.linkState.isConnected)
                }
                Button { UIPasteboard.general.string = num; model.flash(String(localized: "Copied")) } label: {
                    HStack {
                        Text(model.formatted(num)).environment(\.layoutDirection, .leftToRight)
                        Spacer()
                        Image(systemName: "doc.on.doc")
                    }
                }
            }
            Section {
                let blocked = model.isBlocked(num)
                Button(role: blocked ? nil : .destructive) { if blocked { model.setBlocked(num, false) } else { confirmBlock = true } } label: {
                    Text(blocked ? "Unblock this Caller" : "Block this Caller").foregroundStyle(blocked ? Look.accent : Look.end)
                }
                Button(role: .destructive) { dismiss(); model.deleteRecents(ids) } label: { Text("Delete from Recents").foregroundStyle(Look.end) }
            }
            .disabled(!model.linkState.isConnected)
        }
        .edgeBack()
        .navigationBarTitleDisplayMode(.inline)
        .modifier(SaveNumber(number: num, way: $saving))
        .confirmationDialog(name, isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block Contact", role: .destructive) { model.setBlocked(num, true) }
        } message: {
            Text("You will not receive phone calls or messages from people on the block list.")
        }
    }
}

/// The top of a person's page: picture, name, and the round Message and Call buttons.
struct ContactHeader: View {
    let name: String
    let photo: String?
    var message: (() -> Void)?
    var call: (() -> Void)?

    init(name: String, photo: String?, message: (() -> Void)?, call: (() -> Void)?) {
        self.name = name; self.photo = photo; self.message = message; self.call = call
    }

    var body: some View {
        VStack(spacing: 10) {
            Avatar(name: name, photo: photo, size: 100)
            Text(name).font(.v(.title).weight(.semibold)).multilineTextAlignment(.center)
            HStack(spacing: 14) {
                if let message { action("Message", icon: "message.fill", message) }
                if let call { action("Call", icon: "phone.fill", call) }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }

    private func action(_ title: LocalizedStringKey, icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.v(.caption))
            }
            .foregroundStyle(Look.accent)
            .frame(width: 104, height: 60)
            .background(Look.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.borderless)
    }
}

/// Where the green button stands: the SIMs come up above it.
private struct CallSpot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

struct KeypadView: View {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router
    /// The number and the place in it where the next key goes.
    @State private var typed = DialText()
    @State private var longPressedZero = false
    @State private var showMore = false
    @State private var askSim = false
    @State private var saving: SaveNumber.Way?

    private let keys = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]]
    private var number: String { typed.text }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let matches = self.matches
        GeometryReader { geo in
            // The iPhone's own measures (88-point keys on a 440-point screen), smaller only where the screen is too low.
            let scale = min(1, geo.size.width / 440, (geo.size.height - 10) / 700)
            let key = 88 * scale, column = 24 * scale, row = 20 * scale
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                NumberField(typed: $typed, format: model.formatted, pasted: paste)
                    .frame(height: 52).padding(.horizontal, 30)
                    .environment(\.layoutDirection, .leftToRight)
                // Its room is always there, so nothing moves while typing.
                ZStack(alignment: .top) {
                    Color.clear
                    if let name = model.name(for: number), !number.isEmpty {
                        Text(name).font(.v(.title3)).foregroundStyle(Look.accent).lineLimit(1).frame(maxHeight: .infinity, alignment: .top)
                    } else if number.isEmpty {
                        // iOS's own button: pastes at once, without the "Allow Paste" question; only there while something can be.
                        PasteButton(payloadType: String.self) { strings in
                            DispatchQueue.main.async { paste(strings.joined(separator: "\n"), replacing: true) }
                        }
                        .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).controlSize(.small).tint(Color(.systemGray))
                        .accessibilityIdentifier("keypad.paste")
                    } else if let first = matches.first {
                        matchCard(first, more: matches.count - 1)
                    }
                }
                .frame(width: key * 3 + column * 2, height: 88)
                .padding(.bottom, 28 * scale)
                VStack(spacing: row) {
                    ForEach(keys, id: \.self) { line in
                        HStack(spacing: column) { ForEach(line, id: \.self) { k in keyButton(k, size: key) } }
                    }
                    bottomRow(size: key, gap: column).padding(.top, 5 * scale)
                }
                .environment(\.layoutDirection, .leftToRight)
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .sheet(isPresented: $showMore) {
            NavigationStack {
                List(matches) { m in Button { pick(m); showMore = false } label: { matchLine(m) }.buttonStyle(.plain) }
                    .listStyle(.plain)
                    .navigationTitle("Results").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button { showMore = false } label: { Image(systemName: "xmark") }.accessibilityLabel(Text("Close")) } }
            }
        }
        .modifier(SaveNumber(number: number, way: $saving))
        .overlayPreferenceValue(CallSpot.self) { spot in
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    if askSim, let spot {
                        TapAway { askSim = false }
                        SimChooser(sims: model.sims, id: "keypad.sim") { sim in askSim = false; place(sim.sub) }
                            .padding(.bottom, geo.size.height - geo[spot].minY + 12)
                            .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
                .animation(.spring(response: 0.32, dampingFraction: 0.74), value: askSim)
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .ignoresSafeArea(.keyboard)
        .onAppear {
            #if DEBUG
            // -TetherDemoKeypad <digits>: a typed number, to check the as-you-type grouping.
            let args = ProcessInfo.processInfo.arguments
            if number.isEmpty, let i = args.firstIndex(of: "-TetherDemoKeypad"), i + 1 < args.count { typed = DialText(args[i + 1]) }
            #endif
            takeRouted()
        }
        .onChangeCompat(of: router.keypadNumber) { _ in takeRouted() }
    }

    /// By name spelled on the keys (from the first key of a number that can be a name), then by number; one line each.
    private var matches: [Match] {
        guard number.count >= 2, model.name(for: number) == nil else { return [] }
        var out: [Match] = []
        var seen = Set<String>()
        func add(_ name: String, _ num: String, _ range: Range<Int>?) {
            guard out.count < 200, seen.insert(PhoneNumber.matchKey(num)).inserted else { return }
            out.append(Match(name: name, number: num, range: range))
        }
        for s in model.keypadIndex.suggestions(number) where s.kind == .name { add(s.name, s.number, s.nameRange) }
        for e in DialMatches.find(number, in: model.dialIndex, limit: 200) { add(e.name, e.number, nil) }
        return out
    }

    private struct Match: Identifiable {
        let name: String
        let number: String
        /// The letters of the name the keys spelled (UTF-16).
        let range: Range<Int>?
        var id: String { number + name }

        var title: Text {
            let u = name.utf16
            guard let r = range, r.upperBound <= u.count, let a = String(u.prefix(r.lowerBound)),
                  let b = String(u.dropFirst(r.lowerBound).prefix(r.count)), let c = String(u.dropFirst(r.upperBound)) else { return Text(verbatim: name) }
            // One attributed text: pieces joined side by side would break the joined Persian letters.
            var t = AttributedString(a + b + c)
            let from = t.characters.index(t.startIndex, offsetBy: a.count), to = t.characters.index(from, offsetBy: min(b.count, t.characters.count - a.count))
            t[from..<to].foregroundColor = Look.accent
            return Text(t)
        }
    }

    private func keyButton(_ k: String, size: CGFloat) -> some View {
        Button { if k == "0" && longPressedZero { longPressedZero = false } else { longPressedZero = false; typed.insert(k) } } label: {
            KeyFace(key: k, size: size * 0.43).foregroundStyle(Look.ink)
                .frame(width: size, height: size)
                .background(Look.fill.opacity(0.7), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: k))
        .accessibilityIdentifier("key.\(k)")
        // Hold 0 for "+" (the tap that ends the hold must not add a 0 as well).
        .simultaneousGesture(LongPressGesture().onEnded { _ in if k == "0" { typed.insert("+"); longPressedZero = true } })
    }

    /// Add contact, the one green Call, and delete. With two SIMs a tap shows both above the
    /// button, and the one tapped calls.
    private func bottomRow(size: CGFloat, gap: CGFloat) -> some View {
        let off = number.isEmpty || !model.linkState.isConnected
        return HStack(spacing: gap) {
            Menu {
                Button { saving = .existing } label: { Label("Add to Existing Contact", systemImage: "person.text.rectangle") }
                Button { saving = .new } label: { Label("Create New Contact", systemImage: "plus") }
            } label: {
                Image(systemName: "person.crop.circle.badge.plus").font(.system(size: size * 0.29)).foregroundStyle(Look.ink)
                    .frame(width: size, height: size).contentShape(Circle())
            }
            .accessibilityLabel(Text("Add to Contacts")).accessibilityIdentifier("keypad.addContact")
            .opacity(number.isEmpty || model.name(for: number) != nil ? 0 : 1)
            .disabled(number.isEmpty || model.name(for: number) != nil || !model.linkState.isConnected)
            Button { startCall() } label: {
                Image(systemName: "phone.fill").font(.system(size: size * 0.4)).foregroundStyle(.white)
                    .frame(width: size, height: size).background(Look.on, in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain).opacity(off ? 0.55 : 1).disabled(off)
            .anchorPreference(key: CallSpot.self, value: .bounds) { $0 }
            .accessibilityLabel(Text("Call"))
            .accessibilityIdentifier("keypad.call")
            Button { typed.deleteBack() } label: {
                Image(systemName: "delete.backward.fill").font(.system(size: size * 0.29))
                    .symbolRenderingMode(.palette).foregroundStyle(Look.ink, Look.fill)
                    .frame(width: size, height: size).contentShape(Circle())
                    .accessibilityLabel(Text("Delete"))
            }
            .buttonStyle(.plain)
            // Held: clears the whole number, as in Tether Client and the Phone app (#101).
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in typed = DialText() })
            .accessibilityIdentifier("keypad.delete")
            .accessibilityAction(named: Text("Clear")) { typed = DialText() }
            // Nothing to delete: no sign, as on the iPhone.
            .opacity(number.isEmpty ? 0 : 1).disabled(number.isEmpty)
        }
    }

    private func startCall() { if model.sims.count > 1 { askSim = true } else { place(model.keypadSim) } }

    /// A number from a link the owner did not call yet (cancelled, or the Android phone was not connected).
    private func takeRouted() {
        guard let n = router.keypadNumber else { return }
        typed = DialText(n)
        router.keypadNumber = nil
    }

    /// A carrier code (*100#, *140*1#…) is a USSD request, answered in the USSD sheet, not a call: dialed as a call it ran
    /// on the Android phone's own screen and nothing came back here (owner, 2026-12-01).
    private func place(_ sub: Int?) {
        guard !number.isEmpty else { return }
        hideKeyboard()
        if UssdCode.isValid(number) { model.startUssd(number, sub: sub) } else { model.dial(number, sub: sub) }
        // REGISTER: the number goes once it is dialed (the call screen or the code's sheet has it now).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { typed = DialText(); longPressedZero = false }
    }

    private func pick(_ m: Match) { typed = DialText(DialText.clean(m.number)) }

    private func matchLine(_ m: Match) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle").font(.system(size: 20))
            m.title.lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: model.formatted(m.number)).lineLimit(1).layoutPriority(1).environment(\.layoutDirection, .leftToRight)
        }
        .font(.system(size: 16)).contentShape(Rectangle())
    }

    /// The best fit under the number, and how many more there are.
    private func matchCard(_ m: Match, more: Int) -> some View {
        VStack(spacing: 0) {
            Button { pick(m) } label: { matchLine(m).foregroundStyle(.secondary).frame(maxHeight: .infinity) }
                .buttonStyle(.plain).accessibilityIdentifier("keypad.match")
            if more > 0 {
                Divider()
                Button { showMore = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").font(.system(size: 18)).frame(width: 22)
                        Text("\(Fa.number(more)) More Results")
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 16)).foregroundStyle(.secondary).frame(maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("keypad.more")
            }
        }
        .padding(.horizontal, 15)
        .frame(height: more > 0 ? 88 : 46)
        .background(Look.fill.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Only the number of a copied text. The button puts it in place of what is there, the menu at the cursor.
    private func paste(_ text: String, replacing: Bool) {
        guard let found = PastedNumber.find(in: text) else {
            model.flash(String(localized: "No phone number in the copied text")); return
        }
        if replacing { typed = DialText(found) } else { typed.insert(found) }
    }
}

/// REGISTER: the Keypad's number as a real text field (cursor, selection, Copy / Paste menu) without the iPhone's
/// keyboard: the keys below type into it. It shows the number grouped ("0912 345 6789"); `DialText` keeps it plain.
private struct NumberField: UIViewRepresentable {
    @Binding var typed: DialText
    let format: @MainActor (String) -> String
    let pasted: @MainActor (String, Bool) -> Void

    final class Field: UITextField {
        var onPaste: (String) -> Void = { _ in }
        var onCut: () -> Void = {}
        var plainSelection: () -> String = { "" }

        override func paste(_ sender: Any?) { if let s = UIPasteboard.general.string { onPaste(s) } }
        override func copy(_ sender: Any?) { let s = plainSelection(); if !s.isEmpty { UIPasteboard.general.string = s } }
        override func cut(_ sender: Any?) { let s = plainSelection(); if !s.isEmpty { UIPasteboard.general.string = s; onCut() } }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: NumberField
        /// The field is being changed by the app, not by the owner.
        var updating = false
        init(_ parent: NumberField) { self.parent = parent }

        func offsets(_ f: UITextField) -> (Int, Int)? {
            guard let r = f.selectedTextRange, let shown = f.text else { return nil }
            return (DialText.plainOffset(in: shown, at: f.offset(from: f.beginningOfDocument, to: r.start)),
                    DialText.plainOffset(in: shown, at: f.offset(from: f.beginningOfDocument, to: r.end)))
        }

        func textFieldDidChangeSelection(_ f: UITextField) {
            guard !updating, f.isFirstResponder, let (a, b) = offsets(f) else { return }
            if a != parent.typed.start || b != parent.typed.end { parent.typed.select(a, b) }
        }

        func textFieldDidEndEditing(_ f: UITextField) {
            let n = parent.typed.text.count
            DispatchQueue.main.async { self.parent.typed.select(n, n) }
        }

        // A hardware keyboard, dictation or AutoFill.
        func textField(_ f: UITextField, shouldChangeCharactersIn range: NSRange, replacementString s: String) -> Bool {
            let shown = f.text ?? ""
            parent.typed.select(DialText.plainOffset(in: shown, at: range.location),
                                DialText.plainOffset(in: shown, at: range.location + range.length))
            if s.isEmpty { parent.typed.deleteBack() } else { parent.typed.insert(s) }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let f = Field()
        f.font = .systemFont(ofSize: 38, weight: .regular)
        f.adjustsFontSizeToFitWidth = true; f.minimumFontSize = 18
        f.textAlignment = .center; f.semanticContentAttribute = .forceLeftToRight
        f.textColor = .label; f.tintColor = .systemBlue
        // "*21#" has no letters: without this a Persian iPhone lays it out from the right.
        let p = NSMutableParagraphStyle(); p.baseWritingDirection = .leftToRight; p.alignment = .center
        f.defaultTextAttributes[.paragraphStyle] = p
        f.defaultTextAttributes[.writingDirection] = [NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.override.rawValue]
        f.inputView = UIView()   // the keys on the screen type, not the iPhone's keyboard
        f.autocorrectionType = .no; f.spellCheckingType = .no
        f.delegate = context.coordinator
        f.accessibilityIdentifier = "keypad.number"
        f.accessibilityLabel = String(localized: "Number")
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return f
    }

    func updateUIView(_ f: Field, context: Context) {
        let c = context.coordinator
        c.parent = self
        f.onPaste = { pasted($0, false) }
        f.onCut = { typed.deleteBack() }
        f.plainSelection = { typed.selected }
        c.updating = true; defer { c.updating = false }
        let shown = DialText.shown(typed.text, formatted: format(typed.text))
        let changed = f.text != shown
        if changed {
            f.text = shown
            if let all = f.textRange(from: f.beginningOfDocument, to: f.endOfDocument) { f.setBaseWritingDirection(.leftToRight, for: all) }
        }
        guard f.isFirstResponder else { return }
        if let (a, b) = c.offsets(f), !changed, a == typed.start, b == typed.end { return }
        if let a = f.position(from: f.beginningOfDocument, offset: DialText.shownOffset(in: shown, of: typed.start)),
           let b = f.position(from: f.beginningOfDocument, offset: DialText.shownOffset(in: shown, of: typed.end)) {
            f.selectedTextRange = f.textRange(from: a, to: b)
        }
    }
}
