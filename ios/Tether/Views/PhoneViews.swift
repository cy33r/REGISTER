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
    @State private var number = ""
    @State private var longPressedZero = false
    @State private var sub: Int?
    /// Something is on the clipboard (asking that shows no question; what it is is read only when Paste is tapped).
    @State private var canPaste = false

    private let keys = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]]

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Text(number.isEmpty ? " " : model.formatted(number))
                .font(.system(size: 40, weight: .bold, design: .rounded)).foregroundStyle(Look.ink)
                .lineLimit(1).minimumScaleFactor(0.5)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityIdentifier("keypad.number")
            if let name = model.name(for: number), !number.isEmpty {
                Text(name).font(.v(.subheadline)).foregroundStyle(.secondary)
            } else if canPaste && number.isEmpty {
                // iOS's own button: pastes at once, without the "Allow Paste" question.
                PasteButton(payloadType: String.self) { strings in
                    let found = strings.lazy.compactMap(PastedNumber.find(in:)).first
                    DispatchQueue.main.async {
                        if let found { number = found } else { model.flash(String(localized: "No phone number in the copied text")) }
                    }
                }
                .buttonBorderShape(.capsule)
                .labelStyle(.titleAndIcon)
                .accessibilityIdentifier("keypad.paste")
            }
            SimPicker(sub: $sub)
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                ForEach(keys, id: \.self) { line in
                    HStack(spacing: 10) {
                        ForEach(line, id: \.self) { k in
                            Button { if k == "0" && longPressedZero { longPressedZero = false } else { longPressedZero = false; number.append(k) } } label: {
                                KeyFace(key: k).foregroundStyle(Look.ink)
                                    .frame(maxWidth: .infinity).frame(height: 74)
                                    .background(Look.card, in: Look.round(28))
                                    .contentShape(Look.round(28))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: k))
                            .accessibilityIdentifier("key.\(k)")
                            // Hold 0 for "+" (the tap that ends the hold must not add a 0 as well).
                            .simultaneousGesture(LongPressGesture().onEnded { _ in if k == "0" { number.append("+"); longPressedZero = true } })
                        }
                    }
                }
                GeometryReader { geo in
                    let third = (geo.size.width - 20) / 3
                    HStack(spacing: 10) {
                        // A carrier code (*100#, *140*1#…) is a USSD request, answered in the USSD sheet, not a call: dialed as a
                        // call it ran on the Android phone's own screen and nothing came back here (owner, 2026-12-01).
                        Button {
                            if UssdCode.isValid(number) { model.startUssd(number, sub: sub) } else { model.dial(number, sub: sub) }
                            // REGISTER: the number goes once it is dialed (the call screen or the code's sheet has it now).
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { number = ""; longPressedZero = false }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "phone.fill").font(.system(size: 24))
                                Text("Call").font(.v(.title3).weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .frame(width: third * 2 + 10, height: 72).background(Look.bubble, in: Look.round(28))
                        }
                        .buttonStyle(.plain)
                        .opacity(number.isEmpty || !model.linkState.isConnected ? 0.45 : 1)
                        .disabled(number.isEmpty || !model.linkState.isConnected)
                        .accessibilityIdentifier("keypad.call")
                        Button { if !number.isEmpty { number.removeLast() } } label: {
                            Image(systemName: "delete.left").font(.system(size: 24, weight: .semibold)).foregroundStyle(Look.ink)
                                .frame(width: third, height: 72).background(Look.fill, in: Look.round(28))
                                .accessibilityLabel(Text("Delete"))
                        }
                        .buttonStyle(.plain)
                        // Held: clears the whole number, as in Tether Client and the Phone app (#101).
                        .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in number = "" })
                        .accessibilityIdentifier("keypad.delete")
                        .accessibilityAction(named: Text("Clear")) { number = "" }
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
        .onAppear {
            if sub == nil { sub = model.keypadSim }
            #if DEBUG
            // -TetherDemoKeypad <digits>: a typed number, to check the as-you-type grouping.
            let args = ProcessInfo.processInfo.arguments
            if number.isEmpty, let i = args.firstIndex(of: "-TetherDemoKeypad"), i + 1 < args.count { number = args[i + 1] }
            #endif
            takeRouted()
        }
        .onChangeCompat(of: router.keypadNumber) { _ in takeRouted() }
        .onAppear { canPaste = UIPasteboard.general.hasStrings }
        .onChangeCompat(of: model.appActive) { on in if on { canPaste = UIPasteboard.general.hasStrings } }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in canPaste = UIPasteboard.general.hasStrings }
    }

    /// A number from a link the owner did not call yet (cancelled, or the Android phone was not connected).
    private func takeRouted() {
        guard let n = router.keypadNumber else { return }
        number = n
        router.keypadNumber = nil
    }
}
