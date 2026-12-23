import AppKit
import Combine
import IOKit
import IOKit.ps
import SwiftUI

let luluPath = "/Applications/LuLu.app"

// MARK: - Measurements (only while the panel is open)
struct Proc: Identifiable { let id: String; var mem: Double; var cpu: Double }
struct Battery { var percent = 0, watts = 0, cycles = 0, minutes = -1; var charging = false, plugged = false, present = false }

func readBattery() -> Battery {
    var b = Battery()
    let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let list = IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef]
    for s in list {
        guard let d = IOPSGetPowerSourceDescription(blob, s)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
        b.present = true
        b.percent = d[kIOPSCurrentCapacityKey] as? Int ?? 0
        b.charging = d[kIOPSIsChargingKey] as? Bool ?? false
        b.plugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        b.minutes = d[b.charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
    }
    if let p = registry("AppleSmartBattery") {
        b.cycles = p["CycleCount"] as? Int ?? 0
        if b.plugged { b.watts = (p["AdapterDetails"] as? [String: Any])?["Watts"] as? Int ?? 0 }
        else {
            let ma = (p["Amperage"] as? NSNumber)?.int64Value ?? 0, mv = p["Voltage"] as? Int ?? 0
            b.watts = Int((Double(abs(ma)) * Double(mv) / 1_000_000).rounded())
        }
    }
    return b
}

func registry(_ cls: String) -> [String: Any]? {
    let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(cls))
    guard s != 0 else { return nil }
    defer { IOObjectRelease(s) }
    var p: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(s, &p, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
    return p?.takeRetainedValue() as? [String: Any]
}

final class Stats: ObservableObject {
    // Passed on by the app
    @Published var network = ""
    @Published var ip = "…"
    @Published var llm: String?
    @Published var profile: String?
    @Published var busy = false
    @Published var llmBusy = false
    @Published var chromeStale = false
    @Published var allowedDirectly = true
    // Measured
    @Published var cpu = 0.0
    @Published var gpu = 0.0
    @Published var gpuCores = 0
    @Published var load = 0.0
    @Published var memUsed = 0.0
    @Published var diskFree = 0.0
    @Published var diskTotal = 1.0
    @Published var down = 0.0
    @Published var up = 0.0
    @Published var cpuH: [Double] = []
    @Published var gpuH: [Double] = []
    @Published var memH: [Double] = []
    @Published var netH: [Double] = []
    @Published var battery = Battery()
    @Published var health = ""
    @Published var procs: [Proc] = []
    @Published var macFirewall: Bool?
    @Published var hasAI = hasLLM
    @Published var models: [LLMModel] = []
    @Published var lulu = "…"
    @Published var tps: Double?
    @Published var tpsBusy = false
    @Published var tpsError: String?
    let memTotal = Double(ProcessInfo.processInfo.physicalMemory)
    let cores = ProcessInfo.processInfo.activeProcessorCount
    let chip: String = {
        var n = 0; sysctlbyname("machdep.cpu.brand_string", nil, &n, nil, 0)
        var c = [CChar](repeating: 0, count: max(n, 1)); sysctlbyname("machdep.cpu.brand_string", &c, &n, nil, 0)
        return String(cString: c).replacingOccurrences(of: "Apple ", with: "")
    }()
    private var lastCPU: (busy: Double, total: Double)?, lastNet: (rx: UInt64, tx: UInt64, at: Date)?
    private var timer: Timer?, ticks = 0
    private let host = mach_host_self(), q = DispatchQueue(label: "vpn.stats")

    func start() {
        guard timer == nil else { return }
        lastCPU = nil; lastNet = nil; ticks = 0
        sample()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in if self?.timer != nil { self?.sample() } }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(t, forMode: .common); timer = t
    }
    func stop() { timer?.invalidate(); timer = nil }

    private func push(_ a: inout [Double], _ v: Double) { a.append(v); if a.count > 40 { a.removeFirst(a.count - 40) } }

    func sample() {
        var c = host_cpu_load_info(), n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &c) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n) } }
        if ok == KERN_SUCCESS {
            let b = Double(c.cpu_ticks.0) + Double(c.cpu_ticks.1) + Double(c.cpu_ticks.3), t = b + Double(c.cpu_ticks.2)
            if let l = lastCPU, t > l.total { cpu = (b - l.busy) / (t - l.total) * 100; push(&cpuH, cpu) }
            lastCPU = (b, t)
        }
        var la = [Double](repeating: 0, count: 3); getloadavg(&la, 3); load = la[0]

        var v = vm_statistics64(), m = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let ok2 = withUnsafeMutablePointer(to: &v) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(m)) { host_statistics64(host, HOST_VM_INFO64, $0, &m) } }
        if ok2 == KERN_SUCCESS {
            let pages = Double(v.internal_page_count) - Double(v.purgeable_count) + Double(v.wire_count) + Double(v.compressor_page_count)
            memUsed = pages * Double(vm_kernel_page_size); push(&memH, memUsed / memTotal * 100)
        }
        if let g = registry("IOAccelerator") {
            gpu = Double((g["PerformanceStatistics"] as? [String: Any])?["Device Utilization %"] as? Int ?? 0)
            gpuCores = g["gpu-core-count"] as? Int ?? 0; push(&gpuH, gpu)
        }
        let net = netBytes(), now = Date()
        if let l = lastNet, net.rx >= l.rx, net.tx >= l.tx {
            let s = max(now.timeIntervalSince(l.at), 0.1)
            down = Double(net.rx - l.rx) / s; up = Double(net.tx - l.tx) / s; push(&netH, down + up)
        }
        lastNet = (net.rx, net.tx, now)
        battery = readBattery()
        if ticks == 0, let r = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            diskFree = Double(r.volumeAvailableCapacityForImportantUsage ?? 0); diskTotal = Double(r.volumeTotalCapacity ?? 1)
        }
        if ticks % 2 == 0 { q.async { let p = Stats.top(); DispatchQueue.main.async { self.procs = p } } }
        if ticks == 0 { q.async {
            let f = run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"]).out
            let l = !FileManager.default.fileExists(atPath: luluPath) ? "not installed"
                : run("/usr/bin/pgrep", ["-f", "com.objective-see.lulu.extension"]).code == 0 ? "active" : "turned off"
            DispatchQueue.main.async { self.macFirewall = f.contains("enabled") ? true : f.contains("disabled") ? false : nil; self.lulu = l }
        } }
        if health.isEmpty { health = "…"; q.async { let h = Stats.readHealth(); DispatchQueue.main.async { self.health = h } } }
        ticks += 1
    }

    // Physical ports (en*), 64-bit counters; do not count tunnels, or traffic is counted twice.
    func netBytes() -> (rx: UInt64, tx: UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0 else { return (0, 0) }
        var buf = [UInt8](repeating: 0, count: len), rx: UInt64 = 0, tx: UInt64 = 0
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return (0, 0) }
        buf.withUnsafeBytes { raw in
            var o = 0
            while o + MemoryLayout<if_msghdr>.size <= len {
                let h = raw.loadUnaligned(fromByteOffset: o, as: if_msghdr.self)
                if h.ifm_msglen == 0 { break }
                if Int32(h.ifm_type) == RTM_IFINFO2, o + MemoryLayout<if_msghdr2>.size <= len {
                    let i = raw.loadUnaligned(fromByteOffset: o, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(i.ifm_index), &name) != nil, String(cString: name).hasPrefix("en") {
                        rx += i.ifm_data.ifi_ibytes; tx += i.ifm_data.ifi_obytes
                    }
                }
                o += Int(h.ifm_msglen)
            }
        }
        return (rx, tx)
    }

    static func top() -> [Proc] {
        var d: [String: Proc] = [:]
        for l in run("/bin/ps", ["-Aceo", "rss=,pcpu=,comm="]).out.split(separator: "\n") {
            let f = l.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard f.count == 3, let m = Double(f[0]), let c = Double(f[1].replacingOccurrences(of: ",", with: ".")) else { continue }
            var n = String(f[2]).trimmingCharacters(in: .whitespaces)
            if let r = n.range(of: " Helper") { n = String(n[..<r.lowerBound]) }
            d[n, default: Proc(id: n, mem: 0, cpu: 0)].mem += m * 1024
            d[n]!.cpu += c
        }
        return Array(d.values.sorted { $0.mem > $1.mem }.prefix(4))
    }

    static func readHealth() -> String {
        let o = run("/usr/sbin/system_profiler", ["SPPowerDataType"]).out
        guard let l = o.split(separator: "\n").first(where: { $0.contains("Maximum Capacity") }) else { return "-" }
        return l.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "-"
    }

    // The MLX server reports no speed itself: ask a short question and time the text from the first token.
    func measure() {
        guard !tpsBusy, llm != nil else { return }
        tpsBusy = true; tpsError = nil
        Task { @MainActor in
            do { tps = try await Stats.speedNow() } catch { tpsError = L("Measurement failed"); logLine("tokens/s: \(error)") }
            tpsBusy = false
        }
    }
    static func speedNow() async throws -> Double {
        let st = run(llmPath, ["status"]).out
        guard let a = st.firstIndex(of: "("), let b = st.firstIndex(of: ")"), a < b else { throw URLError(.cannotConnectToHost) }
        return try await speed("http://127.0.0.1:8800/v1", String(st[st.index(after: a)..<b]))
    }
    static func speed(_ url: String, _ model: String) async throws -> Double {
        guard let u = URL(string: url.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/chat/completions") else { throw URLError(.badURL) }
        var r = URLRequest(url: u, timeoutInterval: 90)
        r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "stream": true, "stream_options": ["include_usage": true], "max_tokens": 120,
            "messages": [["role": "user", "content": "Write a short paragraph about the history of the bicycle."]]])
        let (bytes, resp) = try await URLSession.shared.bytes(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var first: Date?, last = Date(), tokens = 0, pieces = 0
        for try await line in bytes.lines where line.hasPrefix("data: {") {
            guard let j = try JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any] else { continue }
            if let u = j["usage"] as? [String: Any], let n = u["completion_tokens"] as? Int { tokens = n }
            let delta = (j["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
            if let t = delta?["content"] as? String, !t.isEmpty { pieces += 1; last = Date(); if first == nil { first = last } }
        }
        if tokens == 0 { tokens = pieces }      // not every server reports the number
        guard let f = first, tokens > 1, last > f else { throw URLError(.cannotParseResponse) }
        return Double(tokens - 1) / last.timeIntervalSince(f)
    }
}

// MARK: - Views
enum C {
    // System colours: follow light, dark and the macOS accent colour.
    static let bg = Color(nsColor: .windowBackgroundColor), card = Color.primary.opacity(0.05), chip = Color.primary.opacity(0.09), accent = Color(nsColor: .controlAccentColor)
    static let onAccent = Color(nsColor: .alternateSelectedControlTextColor), dim = Color.primary.opacity(0.65)
    static let green = duo(.systemGreen, 0.35), amber = duo(.systemOrange, 0.35), blue = duo(.systemBlue, 0.1), red = duo(.systemRed, 0.15)
    /// A little darker in light mode, otherwise coloured text on white is hard to read.
    static func duo(_ c: NSColor, _ d: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c : c.blended(withFraction: d, of: .black) ?? c })
    }
}
func gb(_ b: Double, _ unit: Double = 1_073_741_824) -> String { let v = b / unit; return String(format: v < 10 ? "%.1f" : "%.0f", v) }
func rate(_ b: Double) -> (String, String) {
    b >= 1_000_000 ? (String(format: "%.1f", b / 1_000_000), "MB/s") : (String(format: "%.0f", b / 1000), "KB/s")
}

struct Spark: View {
    let data: [Double], color: Color; var top: Double? = nil
    var body: some View {
        GeometryReader { g in
            let hi = max(top ?? (data.max() ?? 1), 1), step = g.size.width / 39
            let pts = data.enumerated().map { CGPoint(x: g.size.width - CGFloat(data.count - 1 - $0.offset) * step, y: g.size.height * (1 - min($0.element / hi, 1) * 0.92) - 1) }
            if let f = pts.first, let l = pts.last, pts.count > 1 {
                Path { p in p.move(to: CGPoint(x: f.x, y: g.size.height)); pts.forEach { p.addLine(to: $0) }; p.addLine(to: CGPoint(x: l.x, y: g.size.height)); p.closeSubpath() }.fill(color.opacity(0.18))
                Path { p in p.addLines(pts) }.stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            } else { Rectangle().fill(color.opacity(0.3)).frame(height: 1).frame(maxHeight: .infinity, alignment: .bottom) }
        }.frame(height: 18)
    }
}
struct Bar: View {
    let part: Double, color: Color
    var body: some View {
        GeometryReader { g in ZStack(alignment: .leading) {
            Capsule().fill(C.chip); Capsule().fill(color).frame(width: g.size.width * min(max(part, 0.02), 1))
        } }.frame(height: 7).frame(height: 18)
    }
}
struct Card<V: View>: View {
    let icon: String, title: String, badge: String, color: Color
    @ViewBuilder let content: V
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color).font(.system(size: 11))
                Text(title).foregroundStyle(C.dim); Spacer(minLength: 2)
                if !badge.isEmpty { Text(badge).foregroundStyle(C.dim).padding(.horizontal, 6).padding(.vertical, 2).background(C.chip, in: RoundedRectangle(cornerRadius: 5)) }
            }.font(.system(size: 11, weight: .medium)).lineLimit(1)
            content
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(C.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
struct Big: View {
    let n: String, u: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(n).font(.system(size: 20, weight: .semibold)).monospacedDigit(); Text(u).font(.system(size: 11)).foregroundStyle(C.dim)
        }.lineLimit(1)
    }
}
struct Pill: View {
    let text: String, icon: String; var on = false, enabled = true; let act: () -> Void
    var body: some View {
        Button(action: act) {
            HStack(spacing: 5) { Image(systemName: icon).font(.system(size: 11)); Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1) }
                .frame(maxWidth: .infinity).padding(.vertical, 7)
                .foregroundStyle(on ? C.onAccent : .primary)
                .background(on ? C.accent : C.chip, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled && !on).allowsHitTesting(enabled).opacity(enabled || on ? 1 : 0.4)
        .accessibilityLabel(text).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct PanelView: View {
    @ObservedObject var s: Stats
    @ObservedObject var inst = AppSettings.shared
    var pick: (VPNProfile) -> Void = { _ in }, llmDo: (String) -> Void = { _ in }, more: () -> Void = {}, chrome: () -> Void = {}, clean: () -> Void = {}, fw: () -> Void = {}, chat: (() -> Void)?
    var wide: CGFloat? = 340
    var body: some View {
        VStack(spacing: 8) {
            header
            if inst.d.vpnOn, hasNetBird, !inst.d.profiles.isEmpty { profiles }
            grid
            if s.battery.present { battery }
            if s.hasAI { ai }
            HStack(spacing: 8) { firewall; cleaning }
            processes
        }
            .padding(12).frame(width: wide).foregroundStyle(.primary)
    }
    var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(s.network).font(.system(size: 15, weight: .semibold)).lineLimit(1); Spacer()
                if let chat { Button(action: chat) { Label("Chat", systemImage: "bubble.left.and.text.bubble.right").font(.system(size: 11, weight: .medium)).padding(.horizontal, 8).padding(.vertical, 4).background(C.chip, in: RoundedRectangle(cornerRadius: 6)) }.buttonStyle(.plain).help(L("Chat with the assistant (⌃⌥C)")) }
                Button(action: more) { Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundStyle(C.dim) }.buttonStyle(.plain).accessibilityLabel(L("More options and tools"))
            }
            Text((inst.d.publicIP ? L("Public IP \(s.ip)") + "  ·  " : "") + "\(s.chip)  ·  " + L("up \(uptime)")).font(.system(size: 11)).foregroundStyle(C.dim).lineLimit(1)
            if s.chromeStale {
                Button(action: chrome) { Label(L("Chrome must restart for an update"), systemImage: "exclamationmark.triangle.fill").font(.system(size: 11, weight: .medium)).foregroundStyle(C.amber) }.buttonStyle(.plain)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 2)
    }
    var uptime: String { let h = Int(ProcessInfo.processInfo.systemUptime / 3600); return h >= 48 ? L("\(h / 24) days") : L("\(h) h") }
    var profiles: some View {
        HStack(spacing: 6) {
            ForEach(inst.d.profiles) { p in Pill(text: p.short.isEmpty ? p.name : p.short, icon: p.icon, on: s.profile == p.id, enabled: !s.busy && (!p.direct || s.allowedDirectly)) { pick(p) } }
        }
    }
    func foot(_ t: String) -> some View { Text(t).font(.system(size: 11)).foregroundStyle(C.dim).lineLimit(1).monospacedDigit() }
    var grid: some View {
        let r = rate(s.down + s.up), d = rate(s.down), u = rate(s.up), mp = s.memUsed / s.memTotal
        return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Card(icon: "cpu", title: "CPU", badge: "\(s.cores) cores", color: C.green) { Big(n: "\(Int(s.cpu.rounded()))", u: "%"); Spark(data: s.cpuH, color: C.green, top: 100); foot(String(format: L("Load %.1f"), s.load)) }
                Card(icon: "display", title: "GPU", badge: "\(s.gpuCores) cores", color: C.amber) { Big(n: "\(Int(s.gpu))", u: "%"); Spark(data: s.gpuH, color: C.amber, top: 100); foot(s.gpu < 10 ? L("Idle") : L("Active")) }
            }
            GridRow {
                Card(icon: "memorychip", title: L("Memory"), badge: "\(gb(s.memTotal)) GB", color: mp > 0.85 ? C.red : C.amber) { Big(n: "\(Int(mp * 100))", u: "%"); Spark(data: s.memH, color: mp > 0.85 ? C.red : C.amber, top: 100); foot(L("\(gb(s.memUsed)) GB in use")) }
                Card(icon: "internaldrive", title: L("Disk"), badge: "\(gb(s.diskTotal, 1e9)) GB", color: C.blue) { Big(n: gb(s.diskFree, 1e9), u: L("GB free")); Bar(part: 1 - s.diskFree / s.diskTotal, color: C.blue); foot(L("\(Int((1 - s.diskFree / s.diskTotal) * 100))% in use")) }
            }
            GridRow {
                Card(icon: "network", title: L("Network"), badge: "↓ \(d.0) \(d.1)   ↑ \(u.0) \(u.1)", color: C.blue) { HStack(spacing: 12) { Big(n: r.0, u: r.1); Spark(data: s.netH, color: C.blue) } }.gridCellColumns(2)
            }
        }
    }
    var battery: some View {
        let b = s.battery, col = b.percent <= 20 && !b.plugged ? C.red : C.green
        let time = b.minutes > 0 && b.minutes < 6000 ? L(" · \(b.minutes / 60)h \(b.minutes % 60)m left") : ""
        return Card(icon: b.charging ? "battery.100percent.bolt" : "battery.75percent", title: L("Battery"), badge: L("Health \(s.health)"), color: col) {
            HStack(spacing: 12) { Big(n: "\(b.percent)", u: "%"); Bar(part: Double(b.percent) / 100, color: col) }
            foot((b.charging ? L("Charging") : b.plugged ? L("Plugged in") : L("On battery")) + (b.watts > 0 ? " · \(b.watts) W" : "") + time + L(" · \(b.cycles) cycles"))
        }
    }
    var ai: some View {
        Card(icon: "sparkles", title: L("Local AI"), badge: s.llmBusy ? L("Working…") : s.llm.map { L("\($0.capitalized) active") } ?? L("Off"), color: C.green) {
            HStack(spacing: 6) {
                ForEach(s.models, id: \.key) { m in
                    Pill(text: m.key.capitalized, icon: m.key == "standaard" ? "checkmark.seal" : "lock.open", on: s.llm == m.key, enabled: !s.llmBusy && s.llm != m.key) { llmDo(m.key) }
                }
                Pill(text: "Stop", icon: "stop.fill", enabled: !s.llmBusy && s.llm != nil) { llmDo("stop") }.frame(width: 66)
            }
            foot(s.llmBusy ? L("Model is loading or stopping…") : s.models.first { $0.key == s.llm }.map { "Model: \($0.label)" } ?? L("No model loaded. Choose one to start."))
            if s.llm != nil {
                HStack {
                    if let t = s.tps { Big(n: String(format: "%.1f", t), u: "tokens/s") } else { foot(s.tpsError ?? L("Speed not measured yet")) }
                    Spacer()
                    Pill(text: s.tpsBusy ? L("Measuring…") : L("Measure speed"), icon: "gauge.with.needle", enabled: !s.tpsBusy && !s.llmBusy) { s.measure() }.frame(width: 125)
                }
            }
        }
    }
    var firewall: some View {
        let inn = s.macFirewall.map { $0 ? L("on") : L("off") } ?? L("unknown"), ok = s.macFirewall == true && s.lulu == "active"
        return Card(icon: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill", title: "Firewall", badge: "", color: ok ? C.green : C.amber) {
            HStack { VStack(alignment: .leading, spacing: 3) { foot("In: \(inn)"); foot(L("Out: \(s.lulu == "active" ? "LuLu" : s.lulu == "…" ? "…" : "open")")) }.frame(height: 30); Spacer(minLength: 0)
                Pill(text: L("Manage"), icon: "slider.horizontal.3", act: fw).frame(width: 82)
            }
        }
    }
    var cleaning: some View {
        Card(icon: "trash", title: L("Clean up"), badge: "", color: C.blue) { Pill(text: L("See what can go"), icon: "magnifyingglass", act: clean).frame(height: 30) }
    }
    var processes: some View {
        Card(icon: "chart.bar.fill", title: L("Most memory"), badge: "", color: C.dim) {
            ForEach(s.procs) { p in
                HStack {
                    Text(p.id).lineLimit(1); Spacer()
                    Text(p.mem >= 1_073_741_824 ? "\(gb(p.mem)) GB" : "\(Int(p.mem / 1_048_576)) MB").foregroundStyle(C.dim)
                    Text(String(format: "%.0f%%", p.cpu)).foregroundStyle(p.cpu > 50 ? C.amber : C.dim).frame(width: 44, alignment: .trailing)
                }.font(.system(size: 12)).monospacedDigit()
            }
        }
    }
}

@MainActor func renderPanel(_ s: Stats, to path: String) -> Bool {
    let r = ImageRenderer(content: PanelView(s: s, chat: {}).background(C.bg)); r.scale = 2
    guard let i = r.nsImage, let t = i.tiffRepresentation, let b = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) else { return false }
    return (try? b.write(to: URL(fileURLWithPath: path))) != nil
}
