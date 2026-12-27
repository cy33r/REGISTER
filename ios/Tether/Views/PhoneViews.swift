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

    /// Calls back on the SIM the call used (as Phone does); an entry without one goes by Link › SIM for calls.
    private func callBack(_ e: CallEntry) {
        if let sub = e.sub { model.dial(e.num, sub: sub) } else { model.call(e.num) }
    }

    private func message(_ num: String) {
        Router.shared.tab = .messages
        if let t = model.thread(for: num) { Router.shared.openThread = t } else { Router.shared.compose(to: num) }
    }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        NavigationStack {
            List(selection: editMode.isEditing ? $selected : nil) {
                if !editMode.isEditing {
                    HStack(spacing: 8) {
                        FilterChip(title: "All", on: !missedOnly) { missedOnly = false }
                        FilterChip(title: "Missed", on: missedOnly) { missedOnly = true }
                    }
                    .accessibilityIdentifier("recents.filter")
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
                // REGISTER: a section per day ("Today", "Yesterday", "Mon 24 Nov"), and calls in a row from one number
                // with the same direction as one line with a count, as the Phone app does.
                ForEach(days, id: \.title) { day in
                    Section {
                        ForEach(day.rows) { g in row(g).tag(g.id).cardRow() }
                    } header: {
                        Text(day.title).font(.v(.subheadline).weight(.bold)).foregroundStyle(Look.muted)
                            .padding(.horizontal, 6)
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .listStyle(.plain)
            .lookList()
            .accessibilityIdentifier("recents.list")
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
                        Button("Delete (\(Fa.number(selected.count)))", role: .destructive) {
                            let ids = days.flatMap(\.rows).filter { selected.contains($0.id) }.flatMap(\.ids)
                            model.deleteRecents(ids); selected = []; editMode = .inactive
                        }
                        .disabled(selected.isEmpty || !model.linkState.isConnected)
                    } else {
                        Button("Clear") { clearing = true }
                            .disabled(model.data.recents.isEmpty || !model.linkState.isConnected)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(editMode.isEditing ? "Done" : "Select") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active; selected = [] }
                    }
                    .disabled(model.data.recents.isEmpty)
                }
            }
        }
    }


    private func row(_ g: RecentGroup) -> some View {
        let e = g.first
        return Group {
                let missed = e.type == 3 || e.type == 5
                let name = e.name ?? model.displayName(e.num)
                HStack(spacing: 14) {
                    Avatar(name: name, photo: model.photo(for: e.num), size: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name + (g.count > 1 ? " (\(Fa.number(g.count)))" : "")).font(.v(.body).weight(.bold)).lineLimit(1)
                            .foregroundStyle(missed ? Look.missed : Look.ink)
                        HStack(spacing: 7) {
                            Image(systemName: icon(e.type)).font(.system(size: 12, weight: .bold)).foregroundStyle(missed ? Look.missed : Look.accent)
                            if e.dur > 0 {
                                Text(Fa.duration(Int(e.dur)))
                                // As long as the talk was: 4 points a minute, 110 at most.
                                Capsule().fill(Look.accent).frame(width: min(110, max(8, CGFloat(e.dur) / 15)), height: 5).accessibilityHidden(true)
                            }
                            if let sim = model.simName(e.sub) { Text(sim).lineLimit(1) }
                        }
                        .font(.v(.footnote)).foregroundStyle(Look.muted)
                    }
                    Spacer(minLength: 4)
                    Text(shortTime(e.date)).font(.v(.footnote)).foregroundStyle(Look.muted)
                }
                .contentShape(Rectangle())
                // In Select mode a tap selects the line (the List's own selection) instead of calling.
                .simultaneousGesture(TapGesture().onEnded { if !editMode.isEditing { model.dial(e.num, sub: e.sub) } })
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    // Like Phone: a swipe deletes the entry at once (from the Android phone and every device).
                    Button(role: .destructive) { model.deleteRecents(g.ids) } label: { Label("Delete", systemImage: "trash") }
                    Button { message(e.num) } label: { Label("Message", systemImage: "message") }.tint(.teal)
                }
                .contextMenu {
                    Button { model.dial(e.num, sub: e.sub) } label: { Label("Call", systemImage: "phone") }
                    Button { message(e.num) } label: { Label("Message", systemImage: "message") }
                    Button { UIPasteboard.general.string = e.num } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Menu {
                        ForEach(CallReminder.choices) { c in
                            Button(c.title) {
                                CallReminder.set(number: e.num, name: e.name ?? model.displayName(e.num), minutes: c.minutes)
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
    }

    /// One line of Recents: a call, or several in a row from one number in the same direction.
    struct RecentGroup: Identifiable {
        var first: CallEntry
        var ids: [Int64]
        var count: Int { ids.count }
        var id: Int64 { first.id }
    }

    private struct Day { let title: String; let rows: [RecentGroup] }

    private var days: [Day] {
        let cal = Fa.calendar
        var out: [Day] = []
        var current: (key: DateComponents, title: String, rows: [RecentGroup])?
        for e in entries {
            let d = Date(millis: e.date)
            let key = cal.dateComponents([.year, .month, .day], from: d)
            if current?.key != key {
                if let c = current { out.append(Day(title: c.title, rows: c.rows)) }
                current = (key, dayTitle(d), [])
            }
            let missed = e.type == 3 || e.type == 5
            if var last = current!.rows.last, last.first.num == e.num,
               (last.first.type == 3 || last.first.type == 5) == missed, last.first.type == e.type || missed {
                last.ids.append(e.id); current!.rows[current!.rows.count - 1] = last
            } else {
                current!.rows.append(RecentGroup(first: e, ids: [e.id]))
            }
        }
        if let c = current { out.append(Day(title: c.title, rows: c.rows)) }
        return out
    }

    private func dayTitle(_ d: Date) -> String {
        let cal = Fa.calendar
        if cal.isDateInToday(d) { return String(localized: "Today") }
        if cal.isDateInYesterday(d) { return String(localized: "Yesterday") }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day, days < 7 {
            return d.formatted(Fa.dateTime.weekday(.wide))
        }
        return d.formatted(Fa.dateTime.weekday(.abbreviated).day().month(.wide))
    }

    private var entries: [CallEntry] {
        var list = model.data.recents
        if missedOnly { list = list.filter { $0.type == 3 || $0.type == 5 } }
        if !search.isEmpty {
            list = list.filter { e in SearchText.matches(search, names: [e.name ?? "", model.name(for: e.num) ?? ""], numbers: [e.num]) }
        }
        return Array(list.prefix(500))
    }

    private func icon(_ type: Int) -> String {
        switch type {
        case 1: "phone.arrow.down.left"
        case 2: "phone.arrow.up.right"
        case 3, 5: "phone.down"
        case 6: "nosign"
        default: "phone"
        }
    }
}

/// One of a few choices above a list, dark while chosen.
struct FilterChip: View {
    let title: LocalizedStringKey
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.v(.subheadline).weight(.bold)).foregroundStyle(on ? Look.mint : Look.ink)
                .padding(.horizontal, 20).frame(minHeight: 44).background(on ? Look.dock : Look.card, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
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
        let matches = DialMatches.find(number, in: model.dialIndex)
        VStack(spacing: 12) {
            // Contacts that fit what is typed, as many as the screen has room for.
            ViewThatFits(in: .vertical) {
                matchRows(Array(matches.prefix(3)))
                matchRows(Array(matches.prefix(2)))
                matchRows(Array(matches.prefix(1)))
                Color.clear.frame(height: 0)
            }
            .frame(maxWidth: 440, maxHeight: .infinity, alignment: .bottom)
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    NumberField(typed: $typed, format: model.formatted, pasted: paste)
                        .frame(maxWidth: .infinity).frame(height: 56)
                    // iOS's own button: pastes at once, without the "Allow Paste" question; grey while nothing is copied.
                    PasteButton(payloadType: String.self) { strings in
                        DispatchQueue.main.async { paste(strings.joined(separator: "\n"), replacing: true) }
                    }
                    .labelStyle(.iconOnly).buttonBorderShape(.roundedRectangle(radius: 16)).controlSize(.large).tint(Look.paste)
                    .accessibilityIdentifier("keypad.paste")
                }
                .environment(\.layoutDirection, .leftToRight)
                // Always there, so the number does not jump when a name appears.
                Text(number.isEmpty ? " " : model.name(for: number) ?? " ")
                    .font(.v(.subheadline)).foregroundStyle(Look.muted).lineLimit(1)
            }
            .frame(maxWidth: 440)
            VStack(spacing: 10) {
                ForEach(keys, id: \.self) { line in
                    HStack(spacing: 10) {
                        ForEach(line, id: \.self) { k in
                            Button { if k == "0" && longPressedZero { longPressedZero = false } else { longPressedZero = false; typed.insert(k) } } label: {
                                KeyFace(key: k).foregroundStyle(Look.ink)
                                    .frame(maxWidth: .infinity).frame(height: 74)
                                    .background(Look.card, in: Look.round(28))
                                    .contentShape(Look.round(28))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: k))
                            .accessibilityIdentifier("key.\(k)")
                            // Hold 0 for "+" (the tap that ends the hold must not add a 0 as well).
                            .simultaneousGesture(LongPressGesture().onEnded { _ in if k == "0" { typed.insert("+"); longPressedZero = true } })
                        }
                    }
                }
                GeometryReader { geo in
                    let third = (geo.size.width - 20) / 3
                    HStack(spacing: 10) {
                        // One button per SIM: the call goes out with one tap, on a line that is plain to see.
                        let sims = Array(model.sims.sorted { $0.slot < $1.slot }.prefix(2))
                        if sims.count > 1 {
                            ForEach(sims) { sim in
                                callButton(width: third, sub: sim.sub) {
                                    VStack(spacing: 4) {
                                        Image(systemName: "phone.fill").font(.system(size: 22))
                                        Text(verbatim: sim.shortTitle).font(.v(.footnote).weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                                    }
                                    .padding(.horizontal, 6)
                                }
                                .accessibilityLabel(Text("Call") + Text(verbatim: " " + sim.shortTitle))
                                .accessibilityIdentifier("keypad.call.\(sim.slot)")
                            }
                        } else {
                            callButton(width: third * 2 + 10, sub: model.keypadSim) {
                                HStack(spacing: 12) {
                                    Image(systemName: "phone.fill").font(.system(size: 24))
                                    Text("Call").font(.v(.title3).weight(.bold))
                                }
                            }
                            .accessibilityIdentifier("keypad.call")
                        }
                        Button { typed.deleteBack() } label: {
                            Image(systemName: "delete.left").font(.system(size: 24, weight: .semibold)).foregroundStyle(Look.ink)
                                .frame(width: third, height: 72).background(Look.fill, in: Look.round(28))
                                .accessibilityLabel(Text("Delete"))
                        }
                        .buttonStyle(.plain)
                        // Held: clears the whole number, as in Tether Client and the Phone app (#101).
                        .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in typed = DialText() })
                        .accessibilityIdentifier("keypad.delete")
                        .accessibilityAction(named: Text("Clear")) { typed = DialText() }
                    }
                }
                .frame(height: 72)
            }
            .frame(maxWidth: 440)
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.horizontal, 20).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.bg.ignoresSafeArea())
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

    /// A number from a link the owner did not call yet (cancelled, or the Android phone was not connected).
    private func takeRouted() {
        guard let n = router.keypadNumber else { return }
        typed = DialText(n)
        router.keypadNumber = nil
    }

    /// A carrier code (*100#, *140*1#…) is a USSD request, answered in the USSD sheet, not a call: dialed as a call it ran
    /// on the Android phone's own screen and nothing came back here (owner, 2026-12-01).
    private func callButton<L: View>(width: CGFloat, sub: Int?, @ViewBuilder label: () -> L) -> some View {
        let off = number.isEmpty || !model.linkState.isConnected
        return Button {
            hideKeyboard()
            if UssdCode.isValid(number) { model.startUssd(number, sub: sub) } else { model.dial(number, sub: sub) }
            // REGISTER: the number goes once it is dialed (the call screen or the code's sheet has it now).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { typed = DialText(); longPressedZero = false }
        } label: {
            label().foregroundStyle(.white)
                .frame(width: width, height: 72).background(Look.bubble, in: Look.round(28))
        }
        .buttonStyle(.plain).opacity(off ? 0.45 : 1).disabled(off)
    }

    @ViewBuilder private func matchRows(_ list: [DialMatches.Entry]) -> some View {
        if list.isEmpty { Color.clear.frame(height: 0) } else {
            VStack(spacing: 6) {
                ForEach(list) { e in
                    Button { typed = DialText(DialText.clean(e.number)) } label: {
                        HStack(spacing: 12) {
                            Avatar(name: e.name, photo: model.photo(for: e.number), size: 36)
                            Text(verbatim: e.name).font(.v(.body).weight(.semibold)).foregroundStyle(Look.ink).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: model.formatted(e.number)).font(.v(.footnote)).foregroundStyle(Look.muted).lineLimit(1)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        .padding(.horizontal, 12).frame(height: 52)
                        .background(Look.card, in: Look.round(20)).contentShape(Look.round(20))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("keypad.match")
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
        let base = UIFont.systemFont(ofSize: 38, weight: .bold)
        f.font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 38) } ?? base
        f.adjustsFontSizeToFitWidth = true; f.minimumFontSize = 18
        f.textAlignment = .center; f.semanticContentAttribute = .forceLeftToRight
        f.textColor = UIColor(Look.ink); f.tintColor = UIColor(Look.accent)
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
