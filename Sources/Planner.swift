import AppKit
import EventKit
import SwiftUI

/// Language of the app with the user's regional settings.
let userLocale = Locale.current
struct Appointment: Identifiable, Equatable { let id: String, title: String, from: Date, until: Date, heleDag: Bool, spot: String, calendar: String, color: NSColor, link: URL? }
struct TaskItem: Identifiable, Equatable { let id: String, title: String, date: Date?, hasTime: Bool, list: String, color: NSColor; var done = false }

/// Calendar and Reminders of macOS. The calendar is read only.
final class Planner: ObservableObject {
    @Published var appointments: [Appointment] = []
    @Published var tasks: [TaskItem] = []
    @Published var problem: String?
    @Published var calendarAllowed = EKEventStore.authorizationStatus(for: .event) == .fullAccess
    @Published var tasksAllowed = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    private let store = EKEventStore()
    private var observer: Any?

    func start() {
        calendarAllowed = EKEventStore.authorizationStatus(for: .event) == .fullAccess; tasksAllowed = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        if observer == nil { observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in self?.reload() } }
        reload()
    }
    func stop() { if let w = observer { NotificationCenter.default.removeObserver(w) }; observer = nil }
    func requestAccess(_ s: EKEntityType) {
        if [.denied, .restricted, .writeOnly].contains(EKEventStore.authorizationStatus(for: s)) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(s == .event ? "Calendars" : "Reminders")")!); return
        }
        let reply: (Bool, Error?) -> Void = { [weak self] _, _ in DispatchQueue.main.async { self?.store.reset(); self?.start() } }
        s == .event ? store.requestFullAccessToEvents(completion: reply) : store.requestFullAccessToReminders(completion: reply)
    }
    func reload() {
        let now = Calendar.current.startOfDay(for: Date())
        if calendarAllowed { appointments = read(now, Calendar.current.date(byAdding: .day, value: 14, to: now)!) }
        if tasksAllowed { readTasks { t in self.tasks = t } }
    }
    private func read(_ a: Date, _ b: Date) -> [Appointment] {
        store.events(matching: store.predicateForEvents(withStart: a, end: b, calendars: nil)).map { e in
            Appointment(id: "\(e.eventIdentifier ?? "")\(e.startDate.timeIntervalSince1970)", title: e.title ?? L("Untitled"), from: e.startDate, until: e.endDate, heleDag: e.isAllDay, spot: e.location ?? "", calendar: e.calendar?.title ?? "", color: e.calendar?.color ?? .systemGray, link: meetingLink([e.url?.absoluteString, e.location, e.notes].compactMap { $0 }.joined(separator: "\n")))
        }.sorted { ($0.from, $0.title) < ($1.from, $1.title) }
    }
    private func readTasks(_ reply: @escaping ([TaskItem]) -> Void) {
        store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)) { r in
            let t = (r ?? []).map { TaskItem(id: $0.calendarItemIdentifier, title: $0.title ?? "", date: $0.dueDateComponents.flatMap { Calendar.current.date(from: $0) }, hasTime: $0.dueDateComponents?.hour != nil, list: $0.calendar?.title ?? "", color: $0.calendar?.color ?? .systemGray) }
                .sorted { ($0.date ?? .distantFuture, $0.title) < ($1.date ?? .distantFuture, $1.title) }
            DispatchQueue.main.async { reply(t) }
        }
    }
    @discardableResult func create(_ title: String, _ date: Date?, hasTime: Bool) -> Bool {
        guard tasksAllowed, let c = store.defaultCalendarForNewReminders() else { problem = L("No list found in Reminders."); return false }
        let r = EKReminder(eventStore: store); r.title = title; r.calendar = c
        if let d = date {
            r.dueDateComponents = Calendar.current.dateComponents(hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: d)
            if hasTime { r.addAlarm(EKAlarm(absoluteDate: d)) }
        }
        do { try store.save(r, commit: true); problem = nil; reload(); return true } catch { problem = L("Could not save: \(error.localizedDescription)"); return false }
    }
    func toggleDone(_ t: TaskItem) {
        guard let r = store.calendarItem(withIdentifier: t.id) as? EKReminder else { return reload() }
        r.isCompleted.toggle()
        do { try store.save(r, commit: true); if let i = tasks.firstIndex(where: { $0.id == t.id }) { tasks[i].done = r.isCompleted } } catch { problem = L("Could not save: \(error.localizedDescription)") }
    }
    /// Answer to a tool of the assistant.
    func answer(_ name: String, _ a: [String: Any], _ reply: @escaping (String) -> Void) {
        start()
        let s = { (k: String) in (a[k] as? String ?? "").trimmingCharacters(in: .whitespaces) }
        switch name {
        case "calendar_read":
            guard calendarAllowed else { return reply(L("No access to the calendar. The user can allow it in the Calendar tab.")) }
            let v = parseDate(s("from"))?.0 ?? Date(), b = Calendar.current.startOfDay(for: v), t = parseDate(s("until"))?.0 ?? v
            let e = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: max(t, v)))!
            let l = read(b, e).prefix(60).map { "\($0.from.formatted(.dateTime.weekday().day().month().locale(userLocale))) \($0.heleDag ? L("all day") : timeText($0.from) + "-" + timeText($0.until)): \($0.title)\($0.spot.isEmpty ? "" : " (\($0.spot))")" }
            reply(l.isEmpty ? L("No events in this period.") : l.joined(separator: "\n"))
        case "tasks_read":
            guard tasksAllowed else { return reply(L("No access to Reminders. The user can allow it in the Tasks tab.")) }
            readTasks { t in reply(t.isEmpty ? L("No open tasks.") : t.prefix(60).map { "\($0.title)\($0.date.map { " (\($0.formatted(.dateTime.weekday().day().month().locale(userLocale))))" } ?? "")" }.joined(separator: "\n")) }
        case "task_create":
            guard tasksAllowed else { return reply(L("No access to Reminders. The user can allow it in the Tasks tab.")) }
            let d = parseDate(s("date"))
            if d == nil, !s("date").isEmpty { return reply(L("Failed: date not recognised. Use YYYY-MM-DD.")) }
            reply(create(s("title"), d?.0, hasTime: d?.1 ?? false) ? L("Task added: \(s("title"))") : L("Failed: \(problem ?? "")"))
        default: reply("Unknown.")
        }
    }
}
func timeText(_ d: Date) -> String { d.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: userLocale)) }
func parseDate(_ s: String) -> (Date, Bool)? {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.isLenient = false
    for (p, t) in [("yyyy-MM-dd HH:mm", true), ("yyyy-MM-dd'T'HH:mm", true), ("yyyy-MM-dd'T'HH:mm:ss", true), ("yyyy-MM-dd", false)] { f.dateFormat = p; if let d = f.date(from: s) { return (d, t) } }
    return nil
}
func meetingLink(_ t: String) -> URL? {
    guard let r = t.range(of: #"https://([\w-]+\.)*(meet\.google\.com|zoom\.us|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com)/[^\s<>"]+"#, options: .regularExpression) else { return nil }
    return URL(string: String(t[r]))
}
/// "Tomorrow 10:00 call the dentist" -> title, date (Dutch and English). Only loose day words at the start or end, so titles stay whole.
func quickTask(_ t: String, now: Date = Date()) -> (title: String, date: Date?, hasTime: Bool) {
    var w = t.split(separator: " ").map(String.init), day: Int?, hour: (Int, Int)?
    let c = Calendar.current, days = [["zondag", "maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag"], ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]]
    func take(_ s: String) -> Bool {
        let k = s.lowercased()
        if day == nil {
            if let i = ["vandaag", "morgen", "overmorgen"].firstIndex(of: k) ?? ["today", "tomorrow"].firstIndex(of: k) { day = i; return true }
            if let i = days.lazy.compactMap({ $0.firstIndex(of: k) }).first { let d = (i + 1 - c.component(.weekday, from: now) + 7) % 7; day = d == 0 ? 7 : d; return true }
        }
        if hour == nil, k.hasSuffix("am") || k.hasSuffix("pm") {      // 10am, 2:30pm
            let d = k.dropLast(2).split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
            if (1...2).contains(d.count), let u = d[0], (1...12).contains(u), let n = d.count == 2 ? d[1] : 0, (0..<60).contains(n) { hour = (u % 12 + (k.hasSuffix("pm") ? 12 : 0), n); return true }
        }
        let m = k.split(separator: ":", omittingEmptySubsequences: false)
        if hour == nil, m.count == 2, (1...2).contains(m[0].count), m[1].count == 2, let u = Int(m[0]), let n = Int(m[1]), (0..<24).contains(u), (0..<60).contains(n) { hour = (u, n); return true }
        return false
    }
    while w.count > 1, let f = w.first, take(f) || (["om", "at"].contains(f.lowercased()) && w[1].contains { $0.isNumber }) { w.removeFirst() }
    while w.count > 1, let l = w.last, take(l) { w.removeLast(); if w.count > 1, hour != nil, ["om", "at"].contains(w.last?.lowercased()) { w.removeLast() } }
    guard day != nil || hour != nil else { return (t, nil, false) }
    var d = c.date(byAdding: .day, value: day ?? 0, to: c.startOfDay(for: now))!
    if let u = hour { d = c.date(bySettingHour: u.0, minute: u.1, second: 0, of: d)!; if day == nil, d < now { d = c.date(byAdding: .day, value: 1, to: d)! } }
    let s = w.joined(separator: " "); return (s.prefix(1).uppercased() + s.dropFirst(), d, hour != nil)
}
func dayTitle(_ d: Date) -> String {
    let c = Calendar.current, t = d.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(userLocale))
    return c.isDateInToday(d) ? L("Today, \(t)") : c.isDateInTomorrow(d) ? L("Tomorrow, \(t)") : t.prefix(1).uppercased() + t.dropFirst()
}

struct CalendarView: View {
    @ObservedObject var p: Planner
    let dismiss: () -> Void
    var body: some View {
        Page(o: .calendar, subtitle: L("Next 14 days"), dismiss: dismiss) { HeaderButton("arrow.up.forward.app", L("Open Calendar")) { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app")) } } content: {
            if !p.calendarAllowed { EmptyState(icon: "calendar.badge.lock", title: L("See your calendar here"), explanation: L("AI PowerTools reads all calendars in the Calendar app, including Google or Outlook if you added them there. It changes nothing."), iconButton: L("Allow access")) { p.requestAccess(.event) } }
            else if p.appointments.isEmpty { EmptyState(icon: "calendar", title: L("Nothing planned"), explanation: L("There are no events in your calendar for the next 14 days.")) }
            else { ScrollView { LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Dictionary(grouping: p.appointments) { Calendar.current.startOfDay(for: max($0.from, Calendar.current.startOfDay(for: Date()))) }.sorted { $0.key < $1.key }, id: \.key) { d, l in
                    group(dayTitle(d), Calendar.current.isDateInToday(d) ? Feature.calendar.color : C.dim)
                    ForEach(l) { rowView($0) }
                }
            }.padding(.horizontal, 16).padding(.bottom, 16) } }
        }
    }
    func rowView(_ a: Appointment) -> some View {
        let now = !a.heleDag && a.from <= Date() && a.until > Date(), past = !a.heleDag && a.until < Date()
        return HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: a.color)).frame(width: 4)
            VStack(alignment: .leading, spacing: 1) { if a.heleDag { Text(L("All day")) } else { Text(timeText(a.from)); Text(timeText(a.until)).foregroundStyle(C.dim) } }.font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1).frame(width: 62, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(a.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                Text([now ? L("Now") : "", a.spot.components(separatedBy: "\n")[0], a.calendar].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(C.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let u = a.link, !past { Button(L("Join")) { NSWorkspace.shared.open(u) }.controlSize(.small) }
        }.padding(10).fixedSize(horizontal: false, vertical: true).background(now ? Feature.calendar.color.opacity(0.14) : C.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).opacity(past ? 0.5 : 1)
    }
}
final class TaskInput: ObservableObject { @Published var text = "" }
struct TasksView: View {
    @ObservedObject var p: Planner
    @ObservedObject var i: TaskInput
    let dismiss: () -> Void
    @FocusState var focus: Bool
    var body: some View {
        Page(o: .tasks, subtitle: p.tasksAllowed ? L("\(p.tasks.filter { !$0.done }.count) open in Reminders") : L("Reminders"), dismiss: dismiss) { HeaderButton("arrow.up.forward.app", L("Open Reminders")) { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app")) } } content: {
            if !p.tasksAllowed { EmptyState(icon: "checklist", title: L("Keep track of your tasks here"), explanation: L("Your tasks live in macOS Reminders, so they stay in sync with your iPhone."), iconButton: L("Allow access")) { p.requestAccess(.reminder) } }
            else { VStack(spacing: 6) {
                HStack { Image(systemName: "plus").foregroundStyle(C.dim)
                    TextField(L("New task, for example: tomorrow 10am call the bank"), text: $i.text).textFieldStyle(.plain).focused($focus).onSubmit(addNew)
                }.font(.system(size: 13)).padding(11).background(C.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                let s = quickTask(i.text)
                if let d = s.date { Text("\(s.title): \(dayTitle(d))\(s.hasTime ? L(" at \(timeText(d))") : "")").font(.system(size: 11)).foregroundStyle(C.dim).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6) }
                if let f = p.problem { Text(f).font(.system(size: 12)).foregroundStyle(C.amber) }
                ScrollView { LazyVStack(alignment: .leading, spacing: 4) {
                    let c = Calendar.current, from = c.startOfDay(for: Date()), until = c.date(byAdding: .day, value: 1, to: from)!
                    part(L("Overdue"), C.red, p.tasks.filter { ($0.date ?? .distantFuture) < from })
                    part(L("Today"), Feature.tasks.color, p.tasks.filter { $0.date.map { $0 >= from && $0 < until } ?? false })
                    part("Later", C.dim, p.tasks.filter { $0.date.map { $0 >= until } ?? false })
                    part(L("No date"), C.dim, p.tasks.filter { $0.date == nil })
                    if p.tasks.isEmpty { EmptyState(icon: "checkmark.circle", title: L("All done"), explanation: L("Type your next task above.")) }
                } }
            }.padding(.horizontal, 16).padding(.bottom, 12) }
        }.onAppear { focus = true }
    }
    func addNew() {
        let s = quickTask(i.text.trimmingCharacters(in: .whitespaces)); guard !s.title.isEmpty else { return }
        if p.create(s.title, s.date, hasTime: s.hasTime) { i.text = "" }; focus = true
    }
    @ViewBuilder func part(_ t: String, _ k: Color, _ l: [TaskItem]) -> some View {
        if !l.isEmpty {
            group("\(t) (\(l.count))", k)
            ForEach(l) { t in
                HStack(alignment: .top, spacing: 9) {
                    Button { p.toggleDone(t) } label: { Image(systemName: t.done ? "checkmark.circle.fill" : "circle").font(.system(size: 17)).foregroundStyle(Color(nsColor: t.color)).contentShape(Circle()) }.buttonStyle(.plain).accessibilityLabel(t.done ? L("Reopen: \(t.title)") : L("Complete: \(t.title)"))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.system(size: 13)).strikethrough(t.done).foregroundStyle(t.done ? C.dim : .primary)
                        Text([t.date.map { $0.formatted(.dateTime.weekday().day().month().locale(userLocale)) + (t.hasTime ? " \(timeText($0))" : "") } ?? "", t.list].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(C.dim)
                    }
                    Spacer(minLength: 0)
                }.padding(.vertical, 6).padding(.horizontal, 4)
            }
        }
    }
}

func plannerTest() -> [(String, Bool)] {
    let now = parseDate("2026-12-23 12:00")!.0       // woensdag
    func t(_ s: String) -> String { let r = quickTask(s, now: now); let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return r.title + "|" + (r.date.map(f.string) ?? "-") + "|\(r.hasTime)" }
    return [("tasks: tomorrow with time (Dutch)", t("morgen 10:00 bank bellen") == "Bank bellen|12-24 10:00|true"), ("tasks: day at the end (Dutch)", t("rapport af vrijdag om 9:30") == "Rapport af|12-25 09:30|true"),
            ("tasks: same weekday means next week (Dutch)", t("woensdag markt") == "Markt|12-30 00:00|false"), ("tasks: day word inside a title stays (Dutch)", t("mail over maandag sturen") == "mail over maandag sturen|-|false"),
            ("tasks: English input", t("Call the bank tomorrow at 2:30pm") == "Call the bank|12-24 14:30|true" && t("friday 9am report") == "Report|12-25 09:00|true"), ("tasks: time already past", t("9:00 bellen") == "Bellen|12-24 09:00|true"), ("calendar: meeting link", meetingLink("x https://us02web.zoom.us/j/12?pwd=a y")?.host == "us02web.zoom.us" && meetingLink("https://zoom.us.kwaad.nl/j/1") == nil),
            ("calendar: parse date", parseDate("2026-02-30") == nil && parseDate("2026-12-24")?.1 == false)]
}
