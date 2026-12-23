import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Administrator commands (macOS itself asks for the password; the app never sees or stores it)
enum AdminResult { case ok, cancelled, failed(String) }
func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
func scriptQuote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
func runAdmin(_ cmds: [String], prompt: String) -> AdminResult {
    var e: NSDictionary?
    NSAppleScript(source: "do shell script \(scriptQuote(cmds.joined(separator: " && "))) with prompt \(scriptQuote(prompt)) with administrator privileges")?.executeAndReturnError(&e)
    guard let e = e else { return .ok }
    return e[NSAppleScript.errorNumber] as? Int == -128 ? .cancelled : .failed(e[NSAppleScript.errorMessage] as? String ?? L("Unknown error"))
}

// MARK: - Built-in macOS firewall (incoming traffic)
let fwTool = "/usr/libexec/ApplicationFirewall/socketfilterfw"
struct FWRule: Identifiable, Equatable {
    let path: String, allow: Bool
    var id: String { path }
    var name: String { let l = (path as NSString).lastPathComponent; return l.hasSuffix(".app") ? String(l.dropLast(4)) : l }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}
struct FWState: Equatable { var on = false, stealth = false, blockAll = false }
func parseRules(_ s: String) -> [FWRule] {
    var out: [FWRule] = [], path: String?
    for l in s.components(separatedBy: "\n") {
        if let r = l.range(of: #"^\d+ *: *"#, options: .regularExpression) { path = String(l[r.upperBound...]).trimmingCharacters(in: .whitespaces) }
        else if let p = path, l.contains("incoming connections") { out.append(FWRule(path: p, allow: l.contains("Allow"))); path = nil }
    }
    return out
}
func readFW() -> (FWState, [FWRule]) {
    let st = FWState(on: run(fwTool, ["--getglobalstate"]).out.contains("enabled"), stealth: run(fwTool, ["--getstealthmode"]).out.contains("is on"),
                     blockAll: { let o = run(fwTool, ["--getblockall"]).out; return o.contains("enabled") || o.contains("block all non-essential") }())
    return (st, parseRules(run(fwTool, ["--listapps"]).out))
}

// MARK: - Who is connected right now (idea from LuLu, read only)
struct Conn: Identifiable, Equatable { let app: String; var out: Set<String> = [], inc = 0, listen: Set<String> = [], local: Set<String> = []; var id: String { app } }
func parseConns(_ s: String) -> [Conn] {
    var d: [String: Conn] = [:], app = "", items: [(app: String, name: String)] = []
    for l in s.split(separator: "\n") {
        let v = String(l.dropFirst())
        if l.first == "c" { app = v.replacingOccurrences(of: "\\x20", with: " "); if let r = app.range(of: " Helper") { app = String(app[..<r.lowerBound]) } }
        else if l.first == "n" { items.append((app, v)) }
    }
    func port(_ a: String) -> String { a.split(separator: ":").last.map(String.init) ?? "" }
    func host(_ a: String) -> String { a.lastIndex(of: ":").map { String(a[..<$0]) } ?? a }
    func isLocal(_ h: String) -> Bool { h.hasPrefix("127.") || h == "[::1]" || h == "localhost" }
    for i in items where !i.name.contains("->") {
        let h = host(i.name), p = port(i.name); guard p != "*" else { continue }
        if isLocal(h) { d[i.app, default: Conn(app: i.app)].local.insert(p) } else { d[i.app, default: Conn(app: i.app)].listen.insert(p) }
    }
    for i in items { let a = i.name.components(separatedBy: "->"); guard a.count == 2, !isLocal(host(a[1])) else { continue }
        if d[i.app]?.listen.contains(port(a[0])) == true { d[i.app]!.inc += 1 } else { d[i.app, default: Conn(app: i.app)].out.insert(a[1]) } }
    return d.values.sorted { ($0.out.count, $1.app) > ($1.out.count, $0.app) }
}
func readConns() -> [Conn] { parseConns(run("/usr/sbin/lsof", ["+c", "0", "-nP", "-iTCP", "-sTCP:LISTEN,ESTABLISHED", "-Fcn"]).out) }

final class FWModel: ObservableObject {
    @Published var state = FWState()
    @Published var want = FWState()
    @Published var rules: [FWRule] = []
    @Published var conns: [Conn] = []
    @Published var note = ""
    @Published var tab = 0
    @Published var find = ""
    var stale: [FWRule] { rules.filter { !$0.exists } }
    func load(_ done: (() -> Void)? = nil) {
        DispatchQueue.global().async {
            let (s, r) = readFW(), c = readConns()
            DispatchQueue.main.async { self.state = s; self.want = s; self.rules = r.sorted { $0.name.lowercased() < $1.name.lowercased() }; self.conns = c; done?() }
        }
    }
    func admin(_ args: [String], _ prompt: String, _ ok: String, check: @escaping (FWModel) -> Bool) {
        note = ""
        switch runAdmin(args.map { "\(fwTool) \($0)" }, prompt: prompt) {
        case .cancelled: want = state
        case .failed(let m): note = L("Failed: \(m)"); load()
        case .ok: load { self.note = check(self) ? ok : L("macOS did not apply the change."); logLine("firewall: \(self.note)") }
        }
    }
    func applySettings() {
        let w = want; var a: [String] = []
        if w.on != state.on { a.append("--setglobalstate \(w.on ? "on" : "off")") }
        if w.stealth != state.stealth { a.append("--setstealthmode \(w.stealth ? "on" : "off")") }
        if w.blockAll != state.blockAll { a.append("--setblockall \(w.blockAll ? "on" : "off")") }
        if !a.isEmpty { admin(a, L("AI PowerTools wants to change the firewall settings."), L("Settings applied.")) { $0.state == w } }
    }
    func set(_ path: String, allow: Bool) {
        let q = shellQuote(path)
        admin(["--add \(q)", "\(allow ? "--unblockapp" : "--blockapp") \(q)"], L("AI PowerTools wants to change a firewall rule."), L("Rule saved.")) { m in m.rules.contains { $0.path == path && $0.allow == allow } }
    }
    func remove(_ r: [FWRule]) {
        admin(r.map { "--remove \(shellQuote($0.path))" }, L("AI PowerTools wants to remove \(r.count) firewall rule(s)."), L("\(r.count) rule(s) removed.")) { m in !m.rules.contains { x in r.contains { $0.path == x.path } } }
    }
    func pickApp() {
        let p = NSOpenPanel(); p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application, .unixExecutable]; p.prompt = L("Block")
        p.message = L("Choose an app that may not receive incoming connections.")
        if p.runModal() == .OK, let u = p.url { set(u.path, allow: false) }
    }
}

struct FWView: View {
    @ObservedObject var m: FWModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $m.tab) { Text(L("Protection")).tag(0); Text(L("Rules per app")).tag(1); Text(L("Connected now")).tag(2) }.pickerStyle(.segmented).labelsHidden()
            if m.tab == 0 { settings } else if m.tab == 1 { rules } else { connections }
            HStack { Text(m.note).foregroundStyle(.secondary); Spacer(); Button(L("Refresh")) { m.note = ""; m.load() } }
        }.padding(16).frame(minWidth: 580, minHeight: 480)
    }
    func row(_ t: String, _ d: String, _ b: Binding<Bool>) -> some View {
        Toggle(isOn: b) { VStack(alignment: .leading, spacing: 2) { Text(t); Text(d).font(.caption).foregroundStyle(.secondary) } }.toggleStyle(.switch)
    }
    var settings: some View {
        Form {
            Section(L("Incoming traffic: built-in macOS firewall")) {
                row(L("Firewall on"), L("macOS decides per app who may connect to your Mac."), $m.want.on)
                row(L("Stealth mode"), L("Your Mac does not respond to pings and probes. Useful on public Wi-Fi."), $m.want.stealth).disabled(!m.want.on)
                row(L("Block all incoming connections"), L("Sharing and AirDrop stop working too."), $m.want.blockAll).disabled(!m.want.on)
                HStack { Spacer(); Button(L("Apply")) { m.applySettings() }.keyboardShortcut(.defaultAction).disabled(m.want == m.state) }
            }
            Section(L("Outgoing traffic: LuLu")) {
                HStack {
                    Text(FileManager.default.fileExists(atPath: luluPath) ? L("The macOS firewall cannot block outgoing traffic per app. LuLu does that.") : L("The macOS firewall cannot block outgoing traffic per app. Install LuLu for that (free).")).font(.callout)
                    Spacer()
                    Button(FileManager.default.fileExists(atPath: luluPath) ? "Open LuLu" : L("Get LuLu")) {
                        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: luluPath) ? URL(fileURLWithPath: luluPath) : URL(string: "https://objective-see.org/products/lulu.html")!)
                    }
                }
            }
        }.formStyle(.grouped)
    }
    var rules: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(L("Search app"), text: $m.find).textFieldStyle(.roundedBorder)
                Button(L("Block app…")) { m.pickApp() }
                Button(L("Remove \(m.stale.count) outdated")) { m.remove(m.stale) }.disabled(m.stale.isEmpty).help(L("Rules for apps that are no longer on this Mac"))
            }
            List(m.rules.filter { m.find.isEmpty || $0.path.localizedCaseInsensitiveContains(m.find) }) { r in
                HStack {
                    VStack(alignment: .leading, spacing: 1) { Text(r.name); Text(r.exists ? r.path : L("No longer on this Mac")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }.help(r.path)
                    Spacer()
                    Picker("", selection: Binding(get: { r.allow }, set: { m.set(r.path, allow: $0) })) { Text(L("Allow")).tag(true); Text(L("Block")).tag(false) }.labelsHidden().frame(width: 120).disabled(!r.exists)
                    Button { m.remove([r]) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel(L("Remove rule for \(r.name)"))
                }
            }
        }
    }
    var connections: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Apps in your account that are connected right now. System services are not listed.")).font(.callout).foregroundStyle(.secondary)
            List(m.conns) { c in
                VStack(alignment: .leading, spacing: 2) {
                    HStack { Text(c.app); Spacer(); Text(L("\(c.out.count) outgoing") + (c.inc > 0 ? L(" · \(c.inc) incoming") : "")).foregroundStyle(.secondary).monospacedDigit() }
                    if !c.listen.isEmpty { Text(L("Reachable from your network on port \(c.listen.sorted().joined(separator: ", "))")).font(.caption).foregroundStyle(.orange) }
                    if !c.local.isEmpty { Text(L("Only on this Mac: port \(c.local.sorted().prefix(8).joined(separator: ", "))")).font(.caption).foregroundStyle(.secondary) }
                    if !c.out.isEmpty { Text(c.out.sorted().prefix(4).joined(separator: "  ") + (c.out.count > 4 ? "  …" : "")).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(c.out.sorted().joined(separator: "\n")) }
                }.padding(.vertical, 2)
            }
        }
    }
}
final class FirewallWindow {
    static let shared = FirewallWindow()
    private var window: NSWindow?, model = FWModel()
    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: FWView(m: model)))
            w.title = "Firewall"; w.styleMask = [.titled, .closable, .resizable]; w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 640, height: 580)); w.center(); window = w
        }
        model.note = ""; model.load()
        NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
    }
}

func firewallTest() -> [(String, Bool)] {
    let r = parseRules("Total number of apps = 2 \n1 : /Applications/An app (x).app \n             (Allow incoming connections)\n2 : /usr/bin/b \n             (Block incoming connections)\n")
    let odd = "/tmp/a 'b' \"c\" $(id) \\ `d`"
    var e: NSDictionary?
    let echo = NSAppleScript(source: "do shell script \(scriptQuote("/usr/bin/printf %s " + shellQuote(odd)))")?.executeAndReturnError(&e).stringValue
    let c = parseConns("p1\ncChrome\\x20Helper\nn10.0.0.2:500->1.2.3.4:443\nn127.0.0.1:5->127.0.0.1:6\np2\ncServer\nn*:80\nn10.0.0.2:80->10.0.0.9:999\nn127.0.0.1:9000\n")
    return [("firewall: read rules", r == [FWRule(path: "/Applications/An app (x).app", allow: true), FWRule(path: "/usr/bin/b", allow: false)]),
            ("firewall: odd file names are safe", echo == odd),
            ("firewall: group connections", c.first { $0.app == "Chrome" }?.out == ["1.2.3.4:443"] && c.first { $0.app == "Server" } == Conn(app: "Server", inc: 1, listen: ["80"], local: ["9000"]))]
}
