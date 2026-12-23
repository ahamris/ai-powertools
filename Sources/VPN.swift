import Foundation

// VPN profiles through NetBird. Which networks and exit nodes belong to them is in the user's settings.
struct Place: Equatable { var kind = "offline", key = "" }
struct VPNState: Equatable {
    var connected = false, homeLAN = false, profile = ""
    static func parse(connected: Bool, list: String, _ i: SettingsData) -> VPNState {
        var s = VPNState(connected: connected, profile: i.direct?.id ?? ""), id = ""
        for raw in list.split(separator: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("- ID: ") { id = String(l.dropFirst(6)) }
            guard l == "Status: Selected" else { continue }
            if i.homeRoutes.contains(id) { s.homeLAN = true }
            if let p = i.profiles.first(where: { !$0.direct && $0.route == id }) { s.profile = p.id }
        }
        return s
    }
}
enum Action: Equatable { case none, reapply(String), suggest(String) }
/// Only when the user has set a home network; otherwise never do anything unasked.
func decide(home: Bool, _ s: VPNState, _ i: SettingsData) -> Action {
    guard i.vpnOn, !i.homeRouter.isEmpty, let out = i.exitNode else { return .none }
    if !s.connected { return home ? .none : .suggest(out.id) }
    let problem = !i.homeRoutes.isEmpty && s.homeLAN == home
    if s.profile != out.id, i.profile(s.profile)?.direct == false { return problem ? .reapply(s.profile) : .none }      // deliberate choice: leave it
    if home { return s.profile == out.id || s.homeLAN ? i.direct.map { .suggest($0.id) } ?? .none : .none }
    if s.profile != out.id { return .suggest(out.id) }
    return problem ? .reapply(out.id) : .none
}
private func field(_ t: String, _ k: String) -> String { t.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix(k + ":") }.map { $0.dropFirst(k.count + 1).trimmingCharacters(in: .whitespaces) } ?? "" }
/// Router and netmask of the current connection. Deliberately no MAC address or ping: macOS asks permission for those.
func routerNu() -> (router: String, mask: String, card: String) {
    let r = run("/sbin/route", ["-n", "get", "default"]).out, k = field(r, "interface")
    guard !field(r, "gateway").isEmpty, k.hasPrefix("en") else { return (field(r, "gateway"), "", k) }
    return (field(r, "gateway"), run("/usr/sbin/ipconfig", ["getoption", k, "subnet_mask"]).out.trimmingCharacters(in: .whitespacesAndNewlines), k)
}
func readPlace(_ i: SettingsData = AppSettings.shared.d) -> Place {
    let n = routerNu(); guard !n.router.isEmpty else { return Place() }
    let ip = run("/usr/sbin/ipconfig", ["getifaddr", n.card]).out.trimmingCharacters(in: .whitespacesAndNewlines)
    let home = !i.homeRouter.isEmpty && n.router == i.homeRouter && n.card.hasPrefix("en") && (i.homeMask.isEmpty || n.mask == i.homeMask)
    return Place(kind: home ? "home" : "outside", key: n.router + "|" + ip)
}
func readState(_ i: SettingsData = AppSettings.shared.d) -> VPNState {
    guard i.vpnOn, hasNetBird, run(netbirdPath, ["status"]).out.contains("Management: Connected") else { return VPNState() }
    return VPNState.parse(connected: true, list: run(netbirdPath, ["networks", "list"]).out, i)
}
func vpnNetworks() -> [(id: String, reach: String)] {
    var r: [(String, String)] = [], id = ""
    for raw in run(netbirdPath, ["networks", "list"]).out.split(separator: "\n") {
        let l = raw.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("- ID: ") { id = String(l.dropFirst(6)) } else if l.hasPrefix("Network: ") || l.hasPrefix("Domains: ") { r.append((id, String(l.dropFirst(9)))) }
    }
    return r
}
/// Which networks belong to a profile. At home, the own network is reached directly, never through the tunnel.
func desired(_ p: VPNProfile, home: Bool, _ i: SettingsData) -> [String] { i.always + (home ? [] : i.homeRoutes) + (p.direct ? [] : [p.route]) }
func setVPN(_ p: VPNProfile, _ i: SettingsData = AppSettings.shared.d) -> (code: Int32, out: String) {
    if !run(netbirdPath, ["status"]).out.contains("Management: Connected") {
        let r = run(netbirdPath, ["up"] + (i.manage.isEmpty ? [] : ["--management-url", i.manage])); if r.code != 0 { return r }
    }
    let w = desired(p, home: readPlace(i).kind == "home", i)
    let r = w.isEmpty ? run(netbirdPath, ["networks", "deselect", "all"]) : run(netbirdPath, ["networks", "select"] + w)
    if r.code == 0 { Thread.sleep(forTimeInterval: 4) }
    return r
}
func readIP() -> String {
    guard AppSettings.shared.d.publicIP else { return "" }
    let t = run("/usr/bin/curl", ["-4", "-s", "-m", "8", "https://www.cloudflare.com/cdn-cgi/trace"]).out
    func v(_ k: String) -> String? { t.split(separator: "\n").first { $0.hasPrefix(k + "=") }.map { String($0.dropFirst(k.count + 1)) } }
    return v("ip").map { "\($0) (\(v("loc") ?? "?"))" } ?? L("no internet")
}
func testAll() -> String {
    let t = [("Internet", "1.1.1.1")] + AppSettings.shared.d.tests.map { ($0.name, URL(string: $0.address)?.host() ?? $0.address) }.filter { !$0.1.isEmpty && !$0.1.hasPrefix("-") }
    var ok = [Bool](repeating: false, count: t.count); let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: t.count) { i in
        let r = run("/sbin/ping", ["-c", "2", "-t", "5", t[i].1]).code == 0
        lock.lock(); ok[i] = r; lock.unlock()
    }
    return zip(t, ok).map { "\($1 ? "✓" : "✗") \($0.0): \($1 ? L("reachable") : L("no answer"))" }.joined(separator: "\n")
}

func vpnTest() -> [(String, Bool)] {
    let i = SettingsData(vpnOn: true, always: ["LAN work"], homeRoutes: ["LAN home"], homeRouter: "10.0.0.1", profiles: [VPNProfile(id: "home"), VPNProfile(id: "outside", route: "Exit home"), VPNProfile(id: "dc", route: "Exit dc")])
    func s(_ p: String, lan: Bool, on: Bool = true) -> VPNState { VPNState(connected: on, homeLAN: lan, profile: p) }
    let c: [(String, Bool, VPNState, Action)] = [
        ("home, correct", true, s("home", lan: false), .none), ("arriving home with outside", true, s("outside", lan: true), .suggest("home")), ("home with home route in tunnel", true, s("home", lan: true), .suggest("home")),
        ("leaving home", false, s("home", lan: false), .suggest("outside")), ("outside, correct", false, s("outside", lan: true), .none), ("outside without home route", false, s("outside", lan: false), .reapply("outside")),
        ("dc home, correct", true, s("dc", lan: false), .none), ("arriving home with dc", true, s("dc", lan: true), .reapply("dc")), ("leaving with dc", false, s("dc", lan: false), .reapply("dc")), ("dc outside, correct", false, s("dc", lan: true), .none),
        ("vpn off, home", true, s("", lan: false, on: false), .none), ("vpn off, outside", false, s("", lan: false, on: false), .suggest("outside"))]
    var empty = i; empty.homeRouter = ""
    let l = "Available Networks:\n\n  - ID: Exit dc\n    Network: 0.0.0.0/0\n    Status: Selected\n\n  - ID: LAN home\n    Network: 10.0.0.0/24\n    Status: Not Selected\n"
    return c.map { ("vpn: " + $0.0, decide(home: $0.1, $0.2, i) == $0.3) } + [("vpn: never unasked without a home network", c.allSatisfy { decide(home: $0.1, $0.2, empty) == .none }), ("vpn: read status", VPNState.parse(connected: true, list: l, i) == s("dc", lan: false)),
        ("vpn: at home never route the own network through the tunnel", desired(i.profiles[2], home: true, i) == ["LAN work", "Exit dc"] && desired(i.profiles[1], home: false, i) == ["LAN work", "LAN home", "Exit home"])]
}
