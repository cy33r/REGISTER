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
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search name or number"))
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
                        Avatar(name: name, photo: model.photo(for: e.num), size: 42)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(name + (g.count > 1 ? " (\(Fa.number(g.count)))" : "")).font(.v(.body).weight(.semibold)).lineLimit(1)
                                .foregroundStyle(missed ? Look.missed : Look.ink)
                            HStack(spacing: 5) {
                                Image(systemName: CallKind.icon(e.type)).font(.system(size: 11))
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
                        Button { info = g } label: { Image(systemName: "info.circle").font(.system(size: 21)).foregroundStyle(Look.accent) }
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

    private var rows: [RecentGroup] {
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
        .navigationBarTitleDisplayMode(.inline)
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

struct KeypadView: View {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router
    /// The number and the place in it where the next key goes.
    @State private var typed = DialText()
    @State private var longPressedZero = false

    private let keys = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]]
    private var number: String { typed.text }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let matches = self.matches
        GeometryReader { geo in
            // The iPhone's round keys, smaller only where the screen is too low for them.
            let gap: CGFloat = 13
            let key = max(52, min(82, (geo.size.width - 2 * 26 - 48) / 3, (geo.size.height - 118 - 5 * gap) / 5))
            VStack(spacing: 0) {
                // Contacts that fit what is typed, as many as the screen has room for.
                ViewThatFits(in: .vertical) {
                    matchRows(Array(matches.prefix(3)))
                    matchRows(Array(matches.prefix(2)))
                    matchRows(Array(matches.prefix(1)))
                    Color.clear.frame(height: 0)
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        // As wide as the button, so the number stands in the middle.
                        Color.clear.frame(width: 44, height: 1)
                        NumberField(typed: $typed, format: model.formatted, pasted: paste)
                            .frame(maxWidth: .infinity).frame(height: 54)
                        // iOS's own button: pastes at once, without the "Allow Paste" question; grey while nothing is copied.
                        PasteButton(payloadType: String.self) { strings in
                            DispatchQueue.main.async { paste(strings.joined(separator: "\n"), replacing: true) }
                        }
                        .labelStyle(.iconOnly).buttonBorderShape(.capsule).controlSize(.small).tint(Look.paste)
                        .frame(width: 44)
                        .accessibilityIdentifier("keypad.paste")
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    // Always there, so the number does not jump when a name appears.
                    Text(number.isEmpty ? " " : model.name(for: number) ?? " ")
                        .font(.v(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.bottom, 14)
                VStack(spacing: gap) {
                    ForEach(keys, id: \.self) { line in
                        HStack(spacing: 26) { ForEach(line, id: \.self) { k in keyButton(k, size: key) } }
                    }
                    bottomRow(size: key)
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.horizontal, 24).padding(.bottom, 14)
            .frame(width: geo.size.width, height: geo.size.height)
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
            guard out.count < 3, seen.insert(PhoneNumber.matchKey(num)).inserted else { return }
            out.append(Match(name: name, number: num, range: range))
        }
        for s in model.keypadIndex.suggestions(number) where s.kind == .name { if out.count == 3 { break }; add(s.name, s.number, s.nameRange) }
        for e in DialMatches.find(number, in: model.dialIndex) { add(e.name, e.number, nil) }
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
            KeyFace(key: k, size: size * 0.44).foregroundStyle(Look.ink)
                .frame(width: size, height: size)
                .background(Look.fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: k))
        .accessibilityIdentifier("key.\(k)")
        // Hold 0 for "+" (the tap that ends the hold must not add a 0 as well).
        .simultaneousGesture(LongPressGesture().onEnded { _ in if k == "0" { typed.insert("+"); longPressedZero = true } })
    }

    /// The green call button in the middle, or one per SIM: the call goes out with one tap, on a line that is plain to see.
    private func bottomRow(size: CGFloat) -> some View {
        let sims = Array(model.sims.sorted { $0.slot < $1.slot }.prefix(2))
        return HStack(spacing: 26) {
            if sims.count > 1 {
                ForEach(sims) { sim in
                    callButton(size: size, sub: sim.sub) {
                        VStack(spacing: 3) {
                            Image(systemName: "phone.fill").font(.system(size: size * 0.32))
                            Text(verbatim: sim.shortTitle).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .padding(.horizontal, 8)
                    }
                    .accessibilityLabel(Text("Call") + Text(verbatim: " " + sim.shortTitle))
                    .accessibilityIdentifier("keypad.call.\(sim.slot)")
                }
            } else {
                Color.clear.frame(width: size, height: size)
                callButton(size: size, sub: model.keypadSim) { Image(systemName: "phone.fill").font(.system(size: size * 0.42)) }
                    .accessibilityLabel(Text("Call"))
                    .accessibilityIdentifier("keypad.call")
            }
            Button { typed.deleteBack() } label: {
                Image(systemName: "delete.left").font(.system(size: size * 0.32)).foregroundStyle(.secondary)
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

    /// A number from a link the owner did not call yet (cancelled, or the Android phone was not connected).
    private func takeRouted() {
        guard let n = router.keypadNumber else { return }
        typed = DialText(n)
        router.keypadNumber = nil
    }

    /// A carrier code (*100#, *140*1#…) is a USSD request, answered in the USSD sheet, not a call: dialed as a call it ran
    /// on the Android phone's own screen and nothing came back here (owner, 2026-12-01).
    private func callButton<L: View>(size: CGFloat, sub: Int?, @ViewBuilder label: () -> L) -> some View {
        let off = number.isEmpty || !model.linkState.isConnected
        return Button {
            hideKeyboard()
            if UssdCode.isValid(number) { model.startUssd(number, sub: sub) } else { model.dial(number, sub: sub) }
            // REGISTER: the number goes once it is dialed (the call screen or the code's sheet has it now).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { typed = DialText(); longPressedZero = false }
        } label: {
            label().foregroundStyle(.white)
                .frame(width: size, height: size).background(Look.on, in: Circle())
        }
        .buttonStyle(.plain).opacity(off ? 0.45 : 1).disabled(off)
    }

    @ViewBuilder private func matchRows(_ list: [Match]) -> some View {
        if list.isEmpty { Color.clear.frame(height: 0) } else {
            VStack(spacing: 0) {
                ForEach(list) { e in
                    Button { typed = DialText(DialText.clean(e.number)) } label: {
                        HStack(spacing: 12) {
                            Avatar(name: e.name, photo: model.photo(for: e.number), size: 34)
                            e.title.font(.v(.body)).foregroundStyle(Look.ink).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: model.formatted(e.number)).font(.v(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        .frame(height: 48).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("keypad.match")
                    Divider().padding(.leading, 46)
                }
            }
        }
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
        if changed { f.text = shown }
        guard f.isFirstResponder else { return }
        if let (a, b) = c.offsets(f), !changed, a == typed.start, b == typed.end { return }
        if let a = f.position(from: f.beginningOfDocument, offset: DialText.shownOffset(in: shown, of: typed.start)),
           let b = f.position(from: f.beginningOfDocument, offset: DialText.shownOffset(in: shown, of: typed.end)) {
            f.selectedTextRange = f.textRange(from: a, to: b)
        }
    }
}
