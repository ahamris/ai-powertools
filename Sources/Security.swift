import AppKit
import SwiftUI

/// Security at a glance. Read only; the user makes changes, in macOS or in one of the app's own windows.
struct CheckItem: Identifiable, Equatable {
    enum CheckStatus { case good, attention, info }
    let id: String, icon: String, title: String; var status: CheckStatus, explanation: String, iconButton = "", target = ""
}
func panelView(_ p: String) -> String { "x-apple.systempreferences:com.apple.\(p)" }

enum Probe {
    static func vpn() -> CheckItem {
        let i = AppSettings.shared.d, target = "app:vpn"
        guard i.vpnOn, hasNetBird else { return CheckItem(id: "vpn", icon: "network", title: "VPN", status: .info, explanation: L("Not set up. Useful on public Wi-Fi."), iconButton: L("Set Up"), target: target) }
        let s = readState(i)
        return CheckItem(id: "vpn", icon: "network", title: "VPN", status: s.connected ? .good : .attention, explanation: s.connected ? L("On: \(i.profile(s.profile)?.name ?? "NetBird")") : L("Off. Your traffic goes to the internet without a VPN."), iconButton: s.connected ? "" : L("Choose Profile"), target: "app:system")
    }
    static func firewall(_ t: String) -> CheckItem {
        let on = t.contains("enabled") || t.contains("State = 1") || t.contains("State = 2")
        return CheckItem(id: "firewall", icon: "shield.lefthalf.filled", title: "Firewall", status: on ? .good : .attention, explanation: on ? L("On. Unwanted incoming connections are blocked.") : L("Off. Other devices can connect to your Mac."), iconButton: on ? L("Manage") : L("Turn On"), target: "app:firewall")
    }
    static func filevault(_ t: String) -> CheckItem {
        let on = t.contains("FileVault is On")
        return CheckItem(id: "filevault", icon: "lock.fill", title: L("Disk encryption"), status: on ? .good : .attention, explanation: on ? L("On. Your files cannot be read without your password.") : L("Off. Anyone who has your Mac can read your files."), iconButton: on ? "" : L("Turn On"), target: panelView("settings.PrivacySecurity.extension?FileVault"))
    }
    static func system(_ sip: String, _ gk: String) -> CheckItem {
        let ok = sip.contains("enabled"), g = gk.contains("enabled")
        return CheckItem(id: "system", icon: "apple.logo", title: L("macOS protection"), status: ok && g ? .good : .attention, explanation: ok && g ? L("On. Only checked apps can run, and system files are protected.") : !g ? L("The check for unknown apps is turned off.") : L("Protection of system files is turned off."), iconButton: ok && g ? "" : L("Open"), target: panelView("settings.PrivacySecurity.extension?Security"))
    }
    static func updates(_ d: [String: Any]) -> CheckItem {
        func on(_ k: String) -> Bool { (d[k] as? NSNumber)?.boolValue ?? true }
        let ok = on("AutomaticCheckEnabled") && on("CriticalUpdateInstall")
        let w = (d["LastSuccessfulDate"] as? Date).map { " " + L("Last checked: \($0.formatted(date: .abbreviated, time: .shortened)).") } ?? ""
        return CheckItem(id: "updates", icon: "arrow.triangle.2.circlepath", title: L("Updates"), status: ok ? .good : .attention, explanation: (ok ? L("Security updates are installed automatically.") : L("Security updates are not installed automatically.")) + w, iconButton: ok ? "" : L("Open"), target: panelView("Software-Update-Settings.extension"))
    }
    static func slot(_ t: String) -> CheckItem {
        let never = t.contains("is off"), direct = t.contains("immediate"), s = t.components(separatedBy: "delay is ").last?.split(separator: " ").first.flatMap { Int($0) }
        let good = direct || (s.map { $0 <= 300 } ?? false), known = never || direct || s != nil
        let u = never ? L("Your Mac does not ask for a password after sleep.") : direct ? L("Your Mac asks for your password immediately.") : s.map { L("Your Mac asks for your password \($0 / 60) min after the display turns off.") } ?? L("Could not read this.")
        return CheckItem(id: "slot", icon: "lock.display", title: L("Screen lock"), status: !known ? .info : good ? .good : .attention, explanation: u, iconButton: good && direct ? "" : L("Edit"), target: panelView("Lock-Screen-Settings.extension"))
    }
    /// The app's own backup counts when it is set up and recent; otherwise Time Machine decides.
    static func ownBackup(_ ready: Bool, _ last: Date?, _ problem: String?, _ now: Date = Date()) -> CheckItem? {
        guard ready else { return nil }
        let good = problem == nil && (last.map { now.timeIntervalSince($0) < 7 * 86400 } ?? false)
        return CheckItem(id: "backup", icon: "externaldrive.badge.icloud", title: L("Backup"), status: good ? .good : .attention, explanation: problem ?? last.map { L("Last backup to your storage: \($0.formatted(date: .abbreviated, time: .shortened)).") } ?? L("Your storage is connected, but there is no backup yet."), iconButton: L("Open"), target: "app:s3backup")
    }
    static func backup(_ target: String, _ latest: String, _ now: Date = Date()) -> CheckItem {
        let p = panelView("Time-Machine-Settings.extension"), name = target.split(separator: "\n").first { $0.hasPrefix("Name") }?.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let name else { return CheckItem(id: "backup", icon: "externaldrive.badge.timemachine", title: L("Backup"), status: .attention, explanation: L("No backup set up. If your Mac breaks or gets lost, you lose everything that is stored only here."), iconButton: L("Set Up"), target: "app:s3backup") }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"
        let d = latest.split(separator: "/").last.flatMap { f.date(from: String($0.prefix(17))) }
        guard let d else { return CheckItem(id: "backup", icon: "externaldrive.badge.timemachine", title: L("Backup"), status: .info, explanation: L("Set up on \(name). The date of the last backup cannot be read; the disk may not be connected."), iconButton: L("Back Up Now"), target: "app:backup") }
        let old = now.timeIntervalSince(d) > 7 * 86400
        return CheckItem(id: "backup", icon: "externaldrive.badge.timemachine", title: L("Backup"), status: old ? .attention : .good, explanation: L("Last backup on \(name): \(d.formatted(date: .abbreviated, time: .shortened))."), iconButton: L("Back Up Now"), target: "app:backup")
    }
    static func parts(_ open: [Int]) -> CheckItem {
        let n = open.map { [22: L("remote login"), 445: L("file sharing"), 5900: L("screen sharing")][$0] ?? "\($0)" }.joined(separator: ", ")
        return CheckItem(id: "parts", icon: "person.2.fill", title: L("Sharing"), status: open.isEmpty ? .good : .info, explanation: open.isEmpty ? L("You are not sharing anything with other devices.") : L("Turned on: \(n). Turn off what you do not use."), iconButton: open.isEmpty ? "" : L("Review"), target: panelView("Sharing-Settings.extension"))
    }
    static func space(_ vrij: Double, _ total: Double) -> CheckItem {
        let tight = total > 0 && vrij / total < 0.1
        return CheckItem(id: "space", icon: "trash", title: L("Clean up"), status: tight ? .attention : .good, explanation: L("\(gb(vrij, 1e9)) GB free of \(gb(total, 1e9)) GB.") + (tight ? " " + L("Too little space prevents updates.") : ""), iconButton: L("Review"), target: "app:cleanup")
    }
    static func portOpen(_ p: Int) -> Bool { run("/usr/bin/nc", ["-z", "-G", "1", "-w", "1", "127.0.0.1", "\(p)"]).code == 0 }
    /// Everything at once, so as fast as the slowest check.
    static func everything() -> [CheckItem] {
        let l: [() -> CheckItem] = [vpn, { firewall(run(fwTool, ["--getglobalstate"]).out) },
            { let own = ownBackup(AppSettings.shared.d.backup.ready, BackupModel.last, BackupModel.failed); if let own, own.status == .good { return own }
              let d = run("/usr/bin/tmutil", ["destinationinfo"]).out; if let own, !d.contains("Name") { return own }; return backup(d, d.contains("Name") ? run("/usr/bin/tmutil", ["latestbackup"]).out.trimmingCharacters(in: .whitespacesAndNewlines) : "") },
            { filevault(run("/usr/bin/fdesetup", ["status"]).out) }, { slot(run("/usr/sbin/sysadminctl", ["-screenLock", "status"]).out) },
            { updates(NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.SoftwareUpdate.plist") as? [String: Any] ?? [:]) },
            { system(run("/usr/bin/csrutil", ["status"]).out, run("/usr/sbin/spctl", ["--status"]).out) }, { parts([22, 445, 5900].filter(portOpen)) },
            { let r = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]); return space(Double(r?.volumeAvailableCapacityForImportantUsage ?? 0), Double(r?.volumeTotalCapacity ?? 0)) }]
        var out = [CheckItem?](repeating: nil, count: l.count); let fence = NSLock()
        DispatchQueue.concurrentPerform(iterations: l.count) { n in let p = l[n](); fence.lock(); out[n] = p; fence.unlock() }
        return out.compactMap { $0 }
    }
}
final class SecurityModel: ObservableObject {
    @Published var items: [CheckItem] = []
    @Published var busy = false
    @Published var notice: String?
    var perform: (String) -> Void = { _ in }
    var attention: Int { items.filter { $0.status == .attention }.count }
    func check() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { let p = Probe.everything(); DispatchQueue.main.async { self.items = p; self.busy = false } }
    }
    func choose(_ p: CheckItem) {
        if p.target == "app:backup" {
            DispatchQueue.global().async { let r = run("/usr/bin/tmutil", ["startbackup", "--auto"]); DispatchQueue.main.async { self.notice = r.code == 0 ? L("The backup has started.") : L("The backup could not start. Is the disk connected?") } }
        } else if p.target.hasPrefix("app:") { perform(String(p.target.dropFirst(4))) } else if let u = URL(string: p.target) { NSWorkspace.shared.open(u) }
    }
}
struct SecurityView: View {
    @ObservedObject var m: SecurityModel
    let dismiss: () -> Void
    var body: some View {
        Page(o: .security, subtitle: m.items.isEmpty ? L("Checking…") : m.attention == 0 ? L("All good") : L("Needs attention: \(m.attention)"), dismiss: dismiss) {
            HeaderButton("arrow.clockwise", L("Check again")) { m.check() }.disabled(m.busy)
        } content: {
            ScrollView { VStack(spacing: 10) {
                if !m.items.isEmpty { heading }
                if let t = m.notice { Text(t).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(C.chip, in: RoundedRectangle(cornerRadius: 10)) }
                ForEach(m.items.sorted { rang($0) < rang($1) }) { rowView($0) }
                if m.items.isEmpty { ProgressView().padding(40) }
            }.padding(.horizontal, 16).padding(.bottom, 16) }
        }
    }
    func rang(_ p: CheckItem) -> Int { p.status == .attention ? 0 : p.status == .info ? 1 : 2 }
    var heading: some View {
        let ok = m.attention == 0
        return HStack(spacing: 14) {
            Image(systemName: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill").font(.system(size: 38)).foregroundStyle(ok ? C.green : C.amber).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) { Text(ok ? L("Your Mac is well protected") : L("This needs your attention")).font(.system(size: 16, weight: .semibold)); Text(L("\(m.items.filter { $0.status == .good }.count) of \(m.items.count) OK")).font(.system(size: 12)).foregroundStyle(C.dim) }
            Spacer(minLength: 0)
        }.padding(14).background(C.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    func rowView(_ p: CheckItem) -> some View {
        let k = p.status == .good ? C.green : p.status == .attention ? C.amber : C.dim
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: p.icon).font(.system(size: 16)).foregroundStyle(k).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) { Text(p.title).font(.system(size: 13, weight: .semibold)); Image(systemName: p.status == .good ? "checkmark.circle.fill" : p.status == .attention ? "exclamationmark.triangle.fill" : "info.circle").font(.system(size: 11)).foregroundStyle(k).accessibilityLabel(p.status == .good ? L("OK") : p.status == .attention ? L("Attention") : L("For your information")) }
                Text(p.explanation).font(.system(size: 12)).foregroundStyle(C.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if !p.iconButton.isEmpty { Button(p.iconButton) { m.choose(p) }.controlSize(.regular) }
        }.padding(12).background(C.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
func securityTest() -> [(String, Bool)] {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"; let now = f.date(from: "2026-12-23-120000")!
    let target = "====\nName          : Backup\nKind          : Local\n"
    return [("security: read firewall", Probe.firewall("Firewall is enabled. (State = 1)").status == .good && Probe.firewall("Firewall is disabled. (State = 0)").status == .attention),
        ("security: own backup", Probe.ownBackup(false, now, nil, now) == nil && Probe.ownBackup(true, now, nil, now)?.status == .good && Probe.ownBackup(true, now.addingTimeInterval(-9 * 86400), nil, now)?.status == .attention && Probe.ownBackup(true, now, "x", now)?.status == .attention),
        ("security: no backup needs attention", Probe.backup("tmutil: No destinations configured.", "").status == .attention),
        ("security: old and recent backup", Probe.backup(target, "/Volumes/x/2026-12-22-101500.backup", now).status == .good && Probe.backup(target, "/Volumes/x/2026-12-01-101500.backup", now).status == .attention && Probe.backup(target, "error", now).status == .info),
        ("security: screen lock", Probe.slot("screenLock delay is 300 seconds").status == .good && Probe.slot("screenLock delay is 3600 seconds").status == .attention && Probe.slot("screenLock is off").status == .attention && Probe.slot("screenLock delay is immediate").status == .good && Probe.slot("?").status == .info),
        ("security: encryption, updates and macOS", Probe.filevault("FileVault is Off.").status == .attention && Probe.updates(["CriticalUpdateInstall": 0]).status == .attention && Probe.updates([:]).status == .good && Probe.system("status: enabled.", "assessments disabled").status == .attention)]
}
