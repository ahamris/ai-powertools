import SwiftUI

/// A bot is an assistant with a fixed task and fixed rights. It only starts when the user clicks it.
struct Bot: Codable, Identifiable, Equatable {
    var id = UUID().uuidString, name = "", icon = "sparkles", task = "", start = "", allowed: [String] = [], apps: [BotApp] = []
    init(id: String = UUID().uuidString, name: String = "", icon: String = "sparkles", task: String = "", start: String = "", allowed: [String] = [], apps: [BotApp] = []) { self.id = id; self.name = name; self.icon = icon; self.task = task; self.start = start; self.allowed = allowed; self.apps = apps }
    /// Bots saved by an older version miss the newer fields.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); func s(_ k: CodingKeys) -> String? { try? c.decode(String.self, forKey: k) }
        self.init(id: s(.id) ?? UUID().uuidString, name: s(.name) ?? "", icon: s(.icon) ?? "sparkles", task: s(.task) ?? "", start: s(.start) ?? "", allowed: (try? c.decode([String].self, forKey: .allowed)) ?? [], apps: (try? c.decode([BotApp].self, forKey: .apps)) ?? [])
    }
    var complete: Bool { ![name, task].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    var forEngine: [String: Any] { ["id": id, "name": name, "task": task, "allowed": allowed, "apps": allowed.contains("screen") ? apps.filter { !ScreenControl.blocked($0.id) }.map(\.name) : []] }
    static let icons = ["sparkles", "sun.max.fill", "pencil.line", "note.text", "stethoscope", "briefcase.fill", "book.fill", "lightbulb.fill", "cart.fill", "heart.fill", "graduationcap.fill", "globe"]
    /// The engine uses the same names (`tools.rs`) and enforces the rights.
    static var rights: [(id: String, name: String)] {
        [("calendar", L("Read calendar")), ("tasks", L("Read and add tasks")), ("notes", L("Read and create notes")), ("memory", L("Memory and earlier conversations")), ("mac", L("Status of your Mac")), ("vpn", L("View and switch VPN")), ("web", L("Open websites")), ("screen", L("Work in apps and your browser"))]
            + ExtensionModel.shared.items.filter(ExtensionModel.shared.on).map { ("x:" + $0.id, $0.name) }
    }
    static var browser: [BotApp] { URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }.flatMap { u in Bundle(url: u)?.bundleIdentifier.map { [BotApp(id: $0, name: FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: ""))] } } ?? [] }
    static var examples: [Bot] {
        [Bot(id: "ex-morning", name: L("Morning briefing"), icon: "sun.max.fill", task: L("Give a short briefing of the day. First list today's appointments with their times, then the tasks due today or earlier. End with the most important thing to start with."), start: L("What is on for today?"), allowed: ["calendar", "tasks"]),
         Bot(id: "ex-writing", name: L("Writing helper"), icon: "pencil.line", task: L("Improve the text I send. Use plain words and short sentences, and keep my tone and the facts. Return only the improved text.")),
         Bot(id: "ex-notes", name: L("Notes helper"), icon: "note.text", task: L("Find the answer to my question in my notes and memos. Name the file where you found it. If it is not there, say so. Suggest a task if something needs to be done."), allowed: ["notes", "tasks"]),
         Bot(id: "ex-web", name: L("Web helper"), icon: "globe", task: L("Do what I ask in my web browser, step by step. Look at the page first and look again after every step. Tell me what you found, and stop when something has to be paid, sent or signed."), allowed: ["screen"], apps: Bot.browser),
         Bot(id: "ex-mac", name: L("Mac doctor"), icon: "stethoscope", task: L("Check the status of my Mac. Tell me in plain language what is fine and what needs attention, and give at most three tips."), start: L("How is my Mac doing?"), allowed: ["mac"])]
    }
}
final class BotModel: ObservableObject {
    @Published var editing: Bot?
    @Published var new = false
    let i = AppSettings.shared
    func create(_ b: Bot = Bot()) { var n = b; n.id = UUID().uuidString; new = true; editing = n; ExtensionModel.shared.refresh() }
    func edit(_ b: Bot) { new = false; editing = b; ExtensionModel.shared.refresh() }
    func add(_ a: BotApp) { if ScreenControl.blocked(a.id) { NSSound.beep() } else if editing?.apps.contains(a) == false { editing?.apps.append(a) } }
    static func running() -> [BotApp] { NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { r in r.bundleIdentifier.map { BotApp(id: $0, name: r.localizedName ?? $0) } }.filter { !ScreenControl.blocked($0.id) }.sorted { $0.name < $1.name } }
    func chooseApp() {
        let p = NSOpenPanel(); p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.applicationBundle]; p.level = .modalPanel; p.message = L("Apps for passwords and commands cannot be chosen."); NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK, let u = p.url, let id = Bundle(url: u)?.bundleIdentifier { add(BotApp(id: id, name: FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: ""))) }
    }
    func save() {
        guard let b = editing, b.complete else { return }
        if let n = i.d.bots.firstIndex(where: { $0.id == b.id }) { i.d.bots[n] = b } else { i.d.bots.append(b) }
        editing = nil
    }
    func erase(_ b: Bot) {
        let a = NSAlert(); a.messageText = L("Delete bot?"); a.informativeText = L("\(b.name) will be deleted. Your conversations are kept.")
        a.addButton(withTitle: L("Delete")); a.addButton(withTitle: L("Cancel")); a.buttons[0].hasDestructiveAction = true; a.window.level = .modalPanel
        if a.runModal() == .alertFirstButtonReturn { i.d.bots.removeAll { $0.id == b.id }; editing = nil }
    }
}
struct BotsView: View {
    @ObservedObject var m: BotModel
    @ObservedObject var i = AppSettings.shared
    let start: (Bot) -> Void, dismiss: () -> Void
    var body: some View {
        Page(o: .bots, subtitle: m.editing != nil ? (m.new ? L("New bot") : L("Edit bot")) : L("Assistants with a fixed task"), dismiss: dismiss) {
            if m.editing == nil { HeaderButton("plus", L("New bot (⌘N)")) { m.create() } }
        } content: {
            ScrollView { VStack(alignment: .leading, spacing: 10) { if m.editing != nil { maker } else { list } }.padding(.horizontal, 16).padding(.bottom, 16) }
        }
    }
    @ViewBuilder var list: some View {
        ForEach(i.d.bots) { b in
            HStack(spacing: 12) {
                picture(b.icon)
                VStack(alignment: .leading, spacing: 2) { Text(b.name).font(.system(size: 14, weight: .semibold)).lineLimit(1); Text(b.task).font(.system(size: 12)).foregroundStyle(C.dim).lineLimit(2) }
                Spacer(minLength: 0)
                HeaderButton("slider.horizontal.3", L("Edit \(b.name)")) { m.edit(b) }
                Button(L("Start")) { start(b) }.buttonStyle(.borderedProminent).accessibilityLabel(L("Start \(b.name)"))
            }.padding(12).background(C.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        Button { m.create() } label: { Label(L("Create a bot"), systemImage: "plus").frame(maxWidth: .infinity) }.controlSize(.large)
        let remaining = Bot.examples.filter { v in !i.d.bots.contains { $0.name == v.name } }
        if !remaining.isEmpty {
            group(L("Examples"))
            ForEach(remaining) { b in
                HStack(spacing: 12) {
                    picture(b.icon, soft: true)
                    VStack(alignment: .leading, spacing: 2) { Text(b.name).font(.system(size: 13, weight: .semibold)); Text(b.task).font(.system(size: 12)).foregroundStyle(C.dim).lineLimit(2) }
                    Spacer(minLength: 0)
                    Button(L("Add")) { m.create(b); m.save() }.accessibilityLabel(L("Add \(b.name)"))
                }.padding(12).background(C.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }
    func picture(_ ic: String, soft: Bool = false) -> some View {
        Image(systemName: ic).font(.system(size: 16, weight: .semibold)).foregroundStyle(soft ? Feature.bots.color : .white).frame(width: 36, height: 36)
            .background(soft ? AnyShapeStyle(C.chip) : AnyShapeStyle(Feature.bots.color.gradient), in: RoundedRectangle(cornerRadius: 10, style: .continuous)).accessibilityHidden(true)
    }
    func field(_ k: WritableKeyPath<Bot, String>) -> Binding<String> { Binding(get: { m.editing?[keyPath: k] ?? "" }, set: { m.editing?[keyPath: k] = $0 }) }
    @ViewBuilder func appPicker(_ b: Bot) -> some View {
        group(L("In which apps?"))
        VStack(alignment: .leading, spacing: 8) {
            ForEach(b.apps) { a in
                HStack(spacing: 8) {
                    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.id) { Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 22, height: 22).accessibilityHidden(true) }
                    Text(verbatim: a.name).font(.system(size: 13)); Spacer()
                    HeaderButton("minus.circle", L("Remove \(a.name)")) { m.editing?.apps.removeAll { $0.id == a.id } }
                }
            }
            Menu(L("Add app")) {
                ForEach(BotModel.running().filter { r in !b.apps.contains { $0.id == r.id } }) { a in Button(a.name) { m.add(a) } }
                Divider(); Button(L("Choose another app…")) { m.chooseApp() }
            }.fixedSize()
            if !WindowArranger.allowed { HStack { Text(L("macOS must allow this first.")).font(.system(size: 12)).foregroundStyle(C.amber); Spacer(); Button(L("Allow access")) { WindowArranger.askAccess() }.controlSize(.small) } }
            Text(L("The bot sees what is on the screen in these apps. It asks before it clicks or types; you can allow clicking until it is done. Sending, paying, deleting and web addresses are asked every time. It never fills in passwords.")).font(.system(size: 11)).foregroundStyle(C.dim).fixedSize(horizontal: false, vertical: true)
            if i.provider?.cloud == true { Text(L("You use an online provider: what is on the screen is sent to it.")).font(.system(size: 11)).foregroundStyle(C.amber).fixedSize(horizontal: false, vertical: true) }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(C.card, in: RoundedRectangle(cornerRadius: 12))
    }
    @ViewBuilder var maker: some View {
        let b = m.editing ?? Bot()
        group(L("Name"))
        TextField("", text: field(\.name), prompt: Text(L("For example: Travel helper"))).textFieldStyle(.plain).font(.system(size: 14)).padding(10).background(C.chip, in: RoundedRectangle(cornerRadius: 10)).accessibilityLabel(L("Name"))
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
            ForEach(Array(Bot.icons.enumerated()), id: \.element) { n, ic in
                Button { m.editing?.icon = ic } label: { Image(systemName: ic).font(.system(size: 15)).foregroundStyle(b.icon == ic ? .white : .primary).frame(maxWidth: .infinity, minHeight: 34).background(b.icon == ic ? AnyShapeStyle(Feature.bots.color.gradient) : AnyShapeStyle(C.chip), in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel(L("Icon \(n + 1)")).accessibilityAddTraits(b.icon == ic ? .isSelected : [])
            }
        }
        group(L("What should this bot do?"))
        TextField("", text: field(\.task), prompt: Text(L("Write it the way you would explain it to a colleague.")), axis: .vertical).textFieldStyle(.plain).font(.system(size: 13)).lineLimit(5...14).padding(10).background(C.chip, in: RoundedRectangle(cornerRadius: 10)).accessibilityLabel(L("What should this bot do?"))
        group(L("First question (optional)"))
        TextField("", text: field(\.start), prompt: Text(L("Asked right away when you click Start."))).textFieldStyle(.plain).font(.system(size: 13)).padding(10).background(C.chip, in: RoundedRectangle(cornerRadius: 10)).accessibilityLabel(L("First question (optional)"))
        group(L("What may this bot use?"))
        VStack(spacing: 0) {
            ForEach(Bot.rights.filter { $0.id != "vpn" || i.d.vpnOn }, id: \.id) { r in
                Toggle(isOn: Binding(get: { b.allowed.contains(r.id) }, set: { on in if on { m.editing?.allowed.append(r.id) } else { m.editing?.allowed.removeAll { $0 == r.id } } })) { Text(r.name).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small).padding(.vertical, 6)
            }
        }.padding(.horizontal, 12).padding(.vertical, 4).background(C.card, in: RoundedRectangle(cornerRadius: 12))
        if b.allowed.contains("screen") { appPicker(b) }
        Text(L("A bot only starts when you click it, and asks permission before it adds, opens or switches anything.")).font(.system(size: 11)).foregroundStyle(C.dim).fixedSize(horizontal: false, vertical: true)
        HStack {
            if !m.new { Button(L("Delete")) { m.erase(b) } }
            Spacer()
            Button(L("Cancel")) { m.editing = nil }
            Button(L("Save")) { m.save() }.buttonStyle(.borderedProminent).disabled(!b.complete)
        }.controlSize(.large).padding(.top, 4)
    }
}

// MARK: - Dashboard
struct DashboardView: View {
    let d: ChatDrawer
    @ObservedObject var p: Planner
    @ObservedObject var sch: SecurityModel
    @ObservedObject var i = AppSettings.shared
    static func greeting(_ hour: Int) -> String { hour < 6 ? L("Good night") : hour < 12 ? L("Good morning") : hour < 18 ? L("Good afternoon") : L("Good evening") }
    /// What is still to come today; if nothing is left, the next appointments.
    static func upcoming(_ l: [Appointment], _ now: Date) -> [Appointment] {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!, coming = l.filter { $0.until > now }, v = coming.filter { $0.from < tomorrow }
        return Array((v.isEmpty ? coming : v).prefix(3))
    }
    static func dueNow(_ l: [TaskItem], _ now: Date) -> [TaskItem] { let m = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!; return l.filter { $0.date.map { $0 < m } ?? false } }
    var body: some View {
        let shows = Feature.visible, now = Date()
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) { Text(Self.greeting(Calendar.current.component(.hour, from: now))).font(.system(size: 20, weight: .semibold)); Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(userLocale))).font(.system(size: 12)).foregroundStyle(C.dim) }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 2).padding(.bottom, 2)
            if shows.contains(.calendar) {
                card(.calendar, L("Calendar"), "") {
                    let l = Self.upcoming(p.appointments, now)
                    if !p.calendarAllowed { requestAccess { p.requestAccess(.event) } } else if l.isEmpty { empty(L("Nothing planned")) }
                    ForEach(l) { a in
                        HStack(spacing: 8) { RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: a.color)).frame(width: 3, height: 16); Text(a.title).lineLimit(1); Spacer(minLength: 4); Text((Calendar.current.isDateInToday(a.from) || a.from < now ? "" : a.from.formatted(.dateTime.weekday().day().month().locale(userLocale)) + " ") + (a.heleDag ? L("All day") : timeText(a.from))).foregroundStyle(C.dim).monospacedDigit() }.font(.system(size: 13))
                    }
                }
            }
            if shows.contains(.tasks) {
                let l = Self.dueNow(p.tasks, now)
                card(.tasks, L("Tasks for today"), l.isEmpty ? "" : "\(l.filter { !$0.done }.count)") {
                    if !p.tasksAllowed { requestAccess { p.requestAccess(.reminder) } } else if l.isEmpty { empty(L("Nothing due today")) }
                    ForEach(l.prefix(4)) { t in
                        HStack(spacing: 8) {
                            Button { p.toggleDone(t) } label: { Image(systemName: t.done ? "checkmark.circle.fill" : "circle").foregroundStyle(Color(nsColor: t.color)).contentShape(Circle()) }.buttonStyle(.plain).accessibilityLabel(t.done ? L("Reopen: \(t.title)") : L("Complete: \(t.title)"))
                            Text(t.title).strikethrough(t.done).lineLimit(1); Spacer(minLength: 4)
                            if let v = t.date, v < Calendar.current.startOfDay(for: now) { Text(L("Overdue")).foregroundStyle(C.red) } else if let v = t.date, t.hasTime { Text(timeText(v)).foregroundStyle(C.dim).monospacedDigit() }
                        }.font(.system(size: 13))
                    }
                }
            }
            if shows.contains(.security) {
                card(.security, L("Security"), "") {
                    let f = sch.items.filter { $0.status == .attention }
                    if sch.items.isEmpty { empty(L("Checking…")) } else if f.isEmpty { Label(L("Your Mac is well protected"), systemImage: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(C.green) }
                    ForEach(f) { x in Label(L("\(x.title) needs attention"), systemImage: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(C.amber) }
                }
            }
            if shows.contains(.bots), !i.d.bots.isEmpty {
                card(.bots, "Bots", "") { LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) { ForEach(i.d.bots) { b in Pill(text: b.name, icon: b.icon) { d.startBot(b) } } } }
            }
        }.padding(.horizontal, 12).padding(.top, 4)
    }
    func empty(_ t: String) -> some View { Text(t).font(.system(size: 13)).foregroundStyle(C.dim) }
    func requestAccess(_ f: @escaping () -> Void) -> some View { Button(L("Allow access"), action: f).controlSize(.small) }
    func card<V: View>(_ o: Feature, _ t: String, _ n: String, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Button { d.present(o) } label: { HStack(spacing: 6) { Image(systemName: o.icon).foregroundStyle(o.color); Text(t).foregroundStyle(C.dim); if !n.isEmpty { Text(n).foregroundStyle(C.dim) }; Spacer(); Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(C.dim) }.font(.system(size: 11, weight: .medium)).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(L("Open \(t)"))
            v()
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(C.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
func botTest() -> [(String, Bool)] {
    let now = parseDate("2026-12-23 12:00")!.0
    func a(_ t: String, _ from: String, _ until: String) -> Appointment { Appointment(id: t, title: t, from: parseDate(from)!.0, until: parseDate(until)!.0, heleDag: false, spot: "", calendar: "", color: .red, link: nil) }
    func t(_ n: String, _ d: String?) -> TaskItem { TaskItem(id: n, title: n, date: d.flatMap(parseDate)?.0, hasTime: false, list: "", color: .red) }
    let old = a("old", "2026-12-23 09:00", "2026-12-23 10:00"), mid = a("mid", "2026-12-23 14:00", "2026-12-23 15:00"), later = a("later", "2026-12-25 09:00", "2026-12-25 10:00")
    let std = Feature.allCases.map(\.rawValue)
    return [("bots: examples are complete and use known rights", Bot.examples.allSatisfy { b in b.complete && b.allowed.allSatisfy { r in Bot.rights.contains { $0.id == r } } }), ("bots: cannot be saved without a task", !Bot(name: "x", task: "  ").complete),
        ("dashboard: today's appointments, otherwise the next ones", DashboardView.upcoming([old, mid, later], now).map(\.id) == ["mid"] && DashboardView.upcoming([old, later], now).map(\.id) == ["later"]),
        ("dashboard: only tasks for today and overdue", DashboardView.dueNow([t("a", "2026-12-20"), t("b", "2026-12-23"), t("c", "2026-12-24"), t("d", nil)], now).map(\.id) == ["a", "b"]),
        ("order: drag down and up", Feature.shift(["a", "b", "c", "d"], "a", to: "c") == ["b", "c", "a", "d"] && Feature.shift(["a", "b", "c", "d"], "d", to: "b") == ["a", "d", "b", "c"] && Feature.shift(["a"], "x", to: "a") == ["a"]),
        ("order: unknown and missing features", Feature.ordered([]).map(\.rawValue) == std && Feature.ordered(["security", "gone", "security", "chat"]).map(\.rawValue) == ["security", "chat"] + std.filter { !["security", "chat"].contains($0) })]
}
