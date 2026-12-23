import AppKit
import SwiftUI

// Save Chrome tabs as txt and restore them, all or a selection.
struct Tab: Equatable { var title: String, url: String }
typealias TabWindows = [[Tab]]
struct TabError: LocalizedError { let errorDescription: String? }

enum Tabs {
    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AI PowerTools/Saved tabs")

    static func js(_ code: String) throws -> String {
        let r = run("/usr/bin/osascript", ["-l", "JavaScript", "-e", code])
        guard r.code == 0 else {
            throw TabError(errorDescription: r.out.contains("-1743") || r.out.contains("not authorized")
                ? L("AI PowerTools may not control Chrome yet. Turn this on in System Settings → Privacy & Security → Automation.") : r.out)
        }
        return r.out
    }

    // Incognito windows are deliberately never saved, only counted.
    static func read() throws -> (windows: TabWindows, incognito: Int) {
        let o = try js("""
        const c = Application('Google Chrome'), out = [];
        for (const w of c.windows()) { const p = w.mode() === 'incognito'; out.push({p: p, t: p ? [] : w.tabs.title(), u: p ? [] : w.tabs.url()}) }
        JSON.stringify(out)
        """)
        guard let a = try JSONSerialization.jsonObject(with: Data(o.utf8)) as? [[String: Any]] else { throw TabError(errorDescription: L("Unreadable answer from Chrome.")) }
        var win: TabWindows = [], inc = 0
        for w in a {
            if w["p"] as? Bool == true { inc += 1; continue }
            let t = w["t"] as? [Any] ?? [], u = w["u"] as? [Any] ?? []
            guard t.count == u.count else { throw TabError(errorDescription: L("Chrome changed while saving. Try again.")) }
            let tabs = zip(t, u).map { Tab(title: clean($0 as? String ?? ""), url: clean($1 as? String ?? "")) }.filter { !$0.url.isEmpty && !$0.url.hasPrefix("chrome://newtab") }
            if !tabs.isEmpty { win.append(tabs) }
        }
        return (win, inc)
    }
    static func clean(_ s: String) -> String { s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces) }

    static func text(_ w: TabWindows) -> String {
        w.enumerated().map { i, t in "== Window \(i + 1) (\(t.count) tabs)\n" + t.map { "- \($0.title)\n  \($0.url)\n" }.joined() }.joined(separator: "\n")
    }
    static func parse(_ s: String) -> TabWindows {
        var w: TabWindows = [], title = ""
        for l in s.components(separatedBy: "\n") {
            if l.hasPrefix("== Window ") { w.append([]) }
            else if l.hasPrefix("- ") { title = String(l.dropFirst(2)) }
            else if l.hasPrefix("  "), !w.isEmpty { w[w.count - 1].append(Tab(title: title, url: String(l.dropFirst(2)))) }
        }
        return w.filter { !$0.isEmpty }
    }

    // Readable only by you (addresses can contain login codes); read back at once as a check.
    static func save(_ w: TabWindows, in d: URL = dir) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let u = d.appendingPathComponent("Chrome \(f.string(from: Date())).txt")
        guard fm.createFile(atPath: u.path, contents: Data(text(w).utf8), attributes: [.posixPermissions: 0o600]),
              parse(try String(contentsOf: u, encoding: .utf8)) == w else { throw TabError(errorDescription: L("The tabs file could not be saved correctly.")) }
        return u
    }
    static func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "txt" }.sorted { $0.path > $1.path }
    }

    static func open(_ w: TabWindows) throws {
        let ok = ["http", "https", "file", "chrome", "chrome-extension", "about"]
        let urls = w.map { $0.map(\.url).filter { ok.contains(URL(string: $0)?.scheme?.lowercased() ?? String($0.prefix { $0 != ":" }).lowercased()) } }.filter { !$0.isEmpty }
        guard !urls.isEmpty else { return }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: urls), as: UTF8.self)
        _ = try js("""
        const c = Application('Google Chrome'), W = \(json);
        for (const u of W) {
          let w = c.windows().find(x => x.mode() !== 'incognito' && x.tabs.length === 1 && x.tabs[0].url().startsWith('chrome://newtab'));
          if (!w) { w = c.Window().make() }
          w.activeTab.url = u[0];
          for (const x of u.slice(1)) w.tabs.push(c.Tab({url: x}));
        }
        c.activate();
        """)
    }
}

// MARK: - Selection window
final class PickModel: ObservableObject {
    let windows: TabWindows, already: Set<String>
    @Published var on: Set<Int>
    init(_ w: TabWindows, already a: Set<String>) {
        windows = w; already = a
        on = Set(w.flatMap { $0 }.enumerated().filter { !a.contains($0.element.url) }.map(\.offset))
    }
    var total: Int { windows.reduce(0) { $0 + $1.count } }
    func start(_ w: Int) -> Int { windows.prefix(w).reduce(0) { $0 + $1.count } }
    var selected: TabWindows { windows.indices.map { w in windows[w].indices.filter { on.contains(start(w) + $0) }.map { windows[w][$0] } }.filter { !$0.isEmpty } }
    func toggle(_ ids: [Int], _ v: Bool) { if v { on.formUnion(ids) } else { on.subtract(ids) } }
}
struct PickView: View {
    @ObservedObject var m: PickModel
    let open: (TabWindows) -> Void, later: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Which tabs do you want to open?")).font(.title3.weight(.semibold))
            if !m.already.isEmpty { Text(L("Tabs that are already open are not selected.")).foregroundStyle(.secondary) }
            List {
                ForEach(m.windows.indices, id: \.self) { w in
                    let s = m.start(w), ids = Array(s..<(s + m.windows[w].count))
                    Section {
                        ForEach(m.windows[w].indices, id: \.self) { t in
                            let tab = m.windows[w][t]
                            Toggle(isOn: Binding(get: { m.on.contains(s + t) }, set: { m.toggle([s + t], $0) })) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(tab.title.isEmpty ? tab.url : tab.title).lineLimit(1)
                                    Text((URL(string: tab.url)?.host ?? tab.url) + (m.already.contains(tab.url) ? L(" · already open") : "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }.help(tab.url)
                        }
                    } header: {
                        Toggle(L("Window \(w + 1) (\(ids.count))"), isOn: Binding(get: { ids.allSatisfy(m.on.contains) }, set: { m.toggle(ids, $0) }))
                    }
                }
            }.toggleStyle(.checkbox)
            HStack {
                Button(L("Select all")) { m.toggle(Array(0..<m.total), true) }
                Button(L("Select none")) { m.on = [] }
                Spacer()
                Button("Later", action: later).keyboardShortcut(.cancelAction)
                Button(L("Open \(m.on.count) of \(m.total)")) { open(m.selected) }.keyboardShortcut(.defaultAction).disabled(m.on.isEmpty)
            }
        }.padding(16).frame(minWidth: 520, minHeight: 460)
    }
}

final class TabPicker {
    static let shared = TabPicker()
    private var window: NSWindow?
    func show(_ w: TabWindows, already: Set<String>, fail: @escaping (String) -> Void) {
        window?.close()
        let v = PickView(m: PickModel(w, already: already), open: { [weak self] sel in
            self?.window?.close()
            DispatchQueue.global().async { do { try Tabs.open(sel) } catch { DispatchQueue.main.async { fail(error.localizedDescription) } } }
        }, later: { [weak self] in self?.window?.close() })
        let win = NSWindow(contentViewController: NSHostingController(rootView: v))
        win.title = L("Restore tabs"); win.styleMask = [.titled, .closable, .resizable]; win.isReleasedWhenClosed = false
        win.setContentSize(NSSize(width: 560, height: 560)); win.center(); window = win
        NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil)
    }
}
