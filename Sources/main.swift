import AppKit
import CoreLocation
import CoreWLAN
import IOKit.ps
import Network
import ServiceManagement
import SwiftUI

// MARK: - Shell
let netbirdPath = ["/usr/local/bin/netbird", "/opt/homebrew/bin/netbird"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/local/bin/netbird"
var hasNetBird: Bool { FileManager.default.isExecutableFile(atPath: netbirdPath) }
var hasLLM: Bool { FileManager.default.isExecutableFile(atPath: llmPath) }
let logURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/AIPowerTools.log")

@discardableResult
func run(_ exe: String, _ args: [String]) -> (code: Int32, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    p.environment = env
    p.standardOutput = pipe; p.standardError = pipe
    do { try p.run() } catch { return (127, "\(error.localizedDescription)") }
    let d = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}

func logLine(_ s: String) {
    let line = Data("\(ISO8601DateFormatter().string(from: Date())) \(s)\n".utf8)
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(line); try? h.close() }
    else { try? line.write(to: logURL) }
}

// MARK: - Model
// Models of the optional `llm` switch, a script on the user's Mac that prints Dutch ("Actief: …"). Only read when the menu opens; nothing starts by itself.
let llmPath = NSHomeDirectory() + "/.local/bin/llm"
func parseLLM(_ s: String) -> String? {
    guard let l = s.split(separator: "\n").first(where: { $0.hasPrefix("Actief: ") }) else { return nil }
    return l.dropFirst(8).split(separator: " ").first.map(String.init)
}
struct LLMModel: Equatable { let key: String, label: String, repo: String }
func parseModels(_ s: String) -> [LLMModel] {
    s.split(separator: "\n").compactMap { let f = $0.components(separatedBy: "|"); return f.count == 3 && !f[0].isEmpty && !(f[0] + f[2]).contains(where: \.isWhitespace) ? LLMModel(key: f[0], label: f[1], repo: f[2]) : nil }
}
/// The first versions of the switch only know the Dutch word.
func listModels(_ ask: (String) -> String = { run(llmPath, [$0]).out }) -> [LLMModel] { let l = parseModels(ask("list")); return l.isEmpty ? parseModels(ask("lijst")) : l }
func readLLM() -> String? { parseLLM(run(llmPath, ["status"]).out) }

// MARK: - App
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate, CLLocationManagerDelegate {
    let stats = Stats(), popover = NSPopover()
    lazy var chat = ChatDrawer(stats) { [weak self] in self?.llmRun($0) }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu(), work = DispatchQueue(label: "vpn.work"), loc = CLLocationManager()
    let monitor = NWPathMonitor()
    var place = Place(), state = VPNState(), ip = "…", busy = false
    var llm: String?, llmBusy = false, models: [LLMModel] = []
    let llmWork = DispatchQueue(label: "vpn.llm")
    var handledKey: String?, pending: DispatchWorkItem?, refreshing = false
    var auto: Bool {
        get { UserDefaults.standard.bool(forKey: "auto") }
        set { UserDefaults.standard.set(newValue, forKey: "auto") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        mainMenu()
        menu.delegate = self; loc.delegate = self
        item.button?.target = self; item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageLeading
        popover.behavior = .transient; popover.delegate = self; appearance()
        let host = NSHostingController(rootView: PanelView(s: stats, pick: { [weak self] in self?.apply($0) }, llmDo: { [weak self] in self?.llmRun($0) },
            more: { [weak self] in self?.showMenu() }, chrome: { [weak self] in self?.popover.close(); self?.restartChrome() }, clean: { [weak self] in self?.cleanUp() }, fw: { [weak self] in self?.firewall() }, chat: { [weak self] in self?.openChat() }))
        setUpPanel()
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        // Battery percentage: macOS reports changes itself, so no polling.
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ c in Unmanaged<App>.fromOpaque(c!).takeUnretainedValue().updateIcon() }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        }
        if inst.d.wifiName { askLocation() }
        SettingsWindow.shared.model.app = self
        inst.modified = { [weak self] old in DispatchQueue.main.async { self?.settingsChanged(old) } }
        chat.model.speed = { [weak self] in self?.stats.tps = $0; self?.stats.tpsError = nil }
        chat.vpnTool = { [weak self] n, a, reply in self?.vpnAnswer(n, a, reply) }
        chat.onOpen = { [weak self] in self?.refreshLLM() }
        chat.shortcut(); WindowArranger.shared.assign(inst.d.windows); chat.strip.build(); chat.stickies.restore()
        updateIcon()
        monitor.pathUpdateHandler = { [weak self] _ in DispatchQueue.main.async { self?.schedule(4) } }
        monitor.start(queue: DispatchQueue(label: "vpn.path"))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.schedule(6) }
        if !inst.d.done { SettingsWindow.shared.welcome() }
        BackupModel.shared.reschedule()
        logLine("started")
    }
    let inst = AppSettings.shared
    func askLocation() { if loc.authorizationStatus == .notDetermined { loc.requestWhenInUseAuthorization() } }
    func settingsChanged(_ old: SettingsData) {
        let n = inst.d
        if old.hidden != n.hidden || old.order != n.order { chat.rearrange() }
        if old.windows != n.windows { WindowArranger.shared.assign(n.windows) }
        // A conversation with a local model never goes to an online provider; the engine refuses it too.
        if Provider(rawValue: n.ai)?.cloud == true, Provider(rawValue: old.ai)?.cloud != true || (old.personal && !n.personal), !chat.model.messages.isEmpty { chat.model.new() }
        if (old.vpnOn, old.profiles, old.homeRouter, old.publicIP, old.wifiName) != (n.vpnOn, n.profiles, n.homeRouter, n.publicIP, n.wifiName) { if !n.publicIP { ip = "" }; updateIcon(); refresh() }
    }
    /// Invisible for a menu bar app, but needed for paste, copy and close in ordinary windows.
    func mainMenu() {
        let m = NSMenu(), a = NSMenu(), e = NSMenu(title: L("Edit"))
        func append(_ n: NSMenu, _ t: String, _ s: Selector, _ k: String) { n.addItem(NSMenuItem(title: t, action: s, keyEquivalent: k)) }
        let i = NSMenuItem(title: L("Settings…"), action: #selector(settings), keyEquivalent: ","); i.target = self; a.addItem(i)
        append(a, L("Close window"), #selector(NSWindow.performClose(_:)), "w"); append(a, L("Quit AI PowerTools"), #selector(NSApplication.terminate(_:)), "q")
        append(e, L("Undo"), Selector(("undo:")), "z"); append(e, L("Redo"), Selector(("redo:")), "Z")
        append(e, L("Cut"), #selector(NSText.cut(_:)), "x"); append(e, L("Copy"), #selector(NSText.copy(_:)), "c"); append(e, L("Paste"), #selector(NSText.paste(_:)), "v"); append(e, L("Select all"), #selector(NSText.selectAll(_:)), "a")
        for s in [a, e] { let h = NSMenuItem(); h.submenu = s; m.addItem(h) }
        NSApp.mainMenu = m
    }
    @objc func settings() { popover.close(); SettingsWindow.shared.present() }
    /// A profile without an exit node only works at home, when a home network is set.
    func allowed(_ p: VPNProfile) -> Bool { !p.direct || inst.d.homeRouter.isEmpty || place.kind == "home" }
    func vpnAnswer(_ name: String, _ a: [String: Any], _ reply: @escaping (String) -> Void) {
        if name == "vpn_status" {
            work.async {
                let s = readState(), p = readPlace(), ip = readIP(), n = AppSettings.shared.d.profile(s.profile)?.name ?? "-"
                DispatchQueue.main.async { reply("VPN: \(s.connected ? n : "off")\nNetwork: \(p.kind == "home" ? "home" : p.kind == "outside" ? "not home" : "offline")" + (ip.isEmpty ? "" : "\nPublic IP: \(ip)")) }
            }
            return
        }
        let w = (a["profile"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        guard let p = inst.d.profiles.first(where: { $0.name.lowercased() == w || (!w.isEmpty && $0.short.lowercased() == w) }) else { return reply(L("Failed: this profile does not exist.")) }
        guard allowed(p), !busy else { return reply(L("Failed: this profile is not available now.")) }
        apply(p) { r in reply(r.code == 0 ? "OK: \(p.name)" : L("Failed: \(r.out.prefix(300))")) }
    }

    var network: String {
        let ssid = inst.d.wifiName ? CWWiFiClient.shared().interface()?.ssid() : nil
        switch place.kind {
        case "home": return L("You are home") + (ssid.map { L(" (Wi-Fi \($0))") } ?? "")
        case "outside": return ssid.map { L("You are on Wi-Fi \($0)") } ?? (inst.d.homeRouter.isEmpty ? L("Connected to the internet") : L("You are on another network"))
        case L("unknown"): return L("Recognising network…")
        default: return L("No network")
        }
    }

    // Network change: wait until the network is stable, then decide once per network.
    func schedule(_ delay: Double) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.evaluate() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    func evaluate() {
        if busy { schedule(5); return }
        work.async {
            let p = readPlace(), s = readState()
            DispatchQueue.main.async {
                self.place = p; self.state = s; self.updateIcon()
                if p.kind == L("unknown") { self.schedule(5); return }
                guard self.inst.d.vpnOn, hasNetBird, p.kind != "offline", p.key != self.handledKey, !self.busy else { return }
                self.handledKey = p.key
                let a = decide(home: p.kind == "home", s, self.inst.d)
                logLine("network \(p.kind) \(p.key), profile \(s.connected ? s.profile : "off") -> \(a)")
                switch a {
                case .none: break
                case .reapply(let x): if let p = self.inst.d.profile(x) { self.apply(p) }
                case .suggest(let x): if let p = self.inst.d.profile(x) { self.auto ? self.apply(p) : self.ask(p) }
                }
            }
        }
    }

    func ask(_ p: VPNProfile) {
        let a = NSAlert()
        a.messageText = network
        a.icon = NSImage(systemSymbolName: p.icon, accessibilityDescription: nil)
        a.showsSuppressionButton = true
        a.suppressionButton?.title = L("Do this automatically from now on")
        let otherwise = p.direct ? nil : inst.d.profiles.first { !$0.direct && $0.id != p.id }
        if p.direct {
            a.informativeText = L("Switch to the \(p.name) profile?")
            a.addButton(withTitle: L("Switch"))
        } else {
            a.informativeText = L("Use your VPN? If you need to sign in to this Wi-Fi first, choose Not now and switch later from the menu bar.")
            a.addButton(withTitle: p.name)
            if let x = otherwise { a.addButton(withTitle: x.name) }
        }
        let no = a.addButton(withTitle: L("Not now")); no.keyEquivalent = "\u{1b}"
        a.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        let r = a.runModal()
        let chosen: VPNProfile? = r == .alertFirstButtonReturn ? p : (r == .alertSecondButtonReturn ? otherwise : nil)
        guard let c = chosen else { return }
        if a.suppressionButton?.state == .on { auto = true }
        apply(c)
    }

    func apply(_ p: VPNProfile, _ reply: (((code: Int32, out: String)) -> Void)? = nil) {
        guard !busy else { return }
        busy = true; updateIcon()
        work.async {
            let r = setVPN(p), s = readState(), ip = readIP(), pl = readPlace()
            DispatchQueue.main.async {
                self.busy = false; self.state = s; self.ip = ip; self.place = pl; self.updateIcon()
                logLine("switch \(p.id): code \(r.code)")
                if let reply { reply(r) } else if r.code != 0 { self.message(L("Could not switch"), r.out) }
            }
        }
    }

    func message(_ t: String, _ b: String) {
        let a = NSAlert(); a.messageText = t; a.informativeText = b
        a.window.level = .floating
        NSApp.activate(ignoringOtherApps: true); a.runModal()
    }

    func updateIcon() {
        let name = busy ? "arrow.triangle.2.circlepath" : (!inst.d.vpnOn ? "square.stack.3d.up.fill" : state.connected ? inst.d.profile(state.profile)?.icon ?? "network" : "network.slash")
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "AI PowerTools"); img?.isTemplate = true
        let rec = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: L("Recording memo"))?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
        item.button?.image = chat.memos.isRecording ? rec : img
        item.button?.toolTip = network
        let b = readBattery()
        item.button?.title = b.present ? " \(b.percent)%\(b.plugged ? "⚡︎" : "")" : ""
        sync()
    }

    func sync() {
        stats.network = network; stats.ip = ip; stats.busy = busy; stats.allowedDirectly = inst.d.homeRouter.isEmpty || place.kind == "home"
        stats.profile = state.connected ? state.profile : nil
        if stats.llm != llm { stats.tps = nil; stats.tpsError = nil }
        inst.activeRepo = models.first { $0.key == llm }?.repo ?? ""; stats.models = models; stats.llm = llm; stats.llmBusy = llmBusy; stats.chromeStale = chromeStale
    }
    @objc func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp { showMenu(); return }
        if popover.isShown { popover.close(); return }
        guard let b = item.button else { return }
        sync(); refresh()
        popover.appearance = NSApp.effectiveAppearance      // otherwise it follows the menu bar, which can be dark in light mode
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY); updateMeters()
        popover.contentViewController?.view.window?.makeKey()
    }
    func popoverDidClose(_ n: Notification) { updateMeters() }
    func showMenu() {
        popover.close()
        item.menu = menu; item.button?.performClick(nil); item.menu = nil
    }

    // MARK: Menu
    func menuNeedsUpdate(_ m: NSMenu) { build() }
    func menuWillOpen(_ m: NSMenu) { refresh() }
    func refresh() {
        refreshLLM()
        guard !refreshing, !busy else { return }
        refreshing = true
        work.async {
            let p = readPlace(), s = readState(), ip = readIP()
            DispatchQueue.main.async { self.refreshing = false; self.place = p; self.state = s; self.ip = ip; self.updateIcon(); self.build() }
        }
    }
    func refreshLLM() {
        if !llmBusy, hasLLM {
            llmWork.async {
                let l = readLLM(), ms = listModels()
                DispatchQueue.main.async { if !self.llmBusy { self.models = ms; self.llm = l; self.sync(); self.build() } }
            }
        }
    }

    func add(_ t: String, _ sel: Selector?, icon: String? = nil, on: Bool = false, obj: Any? = nil, to m: NSMenu? = nil) {
        let i = NSMenuItem(title: t, action: sel, keyEquivalent: "")
        i.target = self; i.state = on ? .on : .off; i.representedObject = obj
        if let n = icon { i.image = NSImage(systemSymbolName: n, accessibilityDescription: nil) }
        (m ?? menu).addItem(i)
    }

    func build() {
        menu.removeAllItems()
        add(network, nil)
        if busy { add(L("Switching…"), nil) } else if inst.d.publicIP { add(L("Public IP: \(ip)"), nil) }
        if chromeStale { add(L("Restart Chrome for an update…"), #selector(restartChrome), icon: "exclamationmark.triangle.fill") }
        menu.addItem(.separator())
        if inst.d.vpnOn, hasNetBird {
            for p in inst.d.profiles where allowed(p) { add(p.name, busy ? nil : #selector(pick(_:)), icon: p.icon, on: state.connected && state.profile == p.id, obj: p.id) }
            add(L("Turn VPN off"), busy || !state.connected ? nil : #selector(off), icon: "power")
            menu.addItem(.separator())
        }
        let shows = Feature.visible
        if shows.contains(.chat) { add(L("Chat with assistant (⌃⌥C)"), #selector(openChat), icon: "bubble.left.and.text.bubble.right") }
        for o in shows where o != .chat { add(o.title, #selector(openPart(_:)), icon: o.icon, obj: o.rawValue) }
        if shows.contains(.stickies) { add(L("New sticky note (⌃⌥N)"), #selector(newSticky), icon: "plus.square") }
        if shows.contains(.memos) { add(chat.memos.isRecording ? L("Stop recording (⌃⌥M)") : L("Record memo (⌃⌥M)"), #selector(memo), icon: chat.memos.isRecording ? "stop.fill" : "mic") }
        if shows.contains(.chat) { add(L("Voice conversation (⌃⌥V)"), #selector(openVoice), icon: "waveform") }
        let wm = NSMenu(), wn = UserDefaults.standard.string(forKey: "appearance") ?? "auto"
        for (k, n) in [("auto", L("Automatic (follows macOS)")), ("light", L("Light")), ("dark", L("Dark"))] { add(n, #selector(chooseAppearance(_:)), on: wn == k, obj: k, to: wm) }
        let wi = NSMenuItem(title: L("Appearance"), action: nil, keyEquivalent: ""); wi.submenu = wm; menu.addItem(wi)
        add(L("Tabs at screen edge"), #selector(toggleStrip), on: chat.strip.on)
        menu.addItem(.separator())

        let tools = NSMenu()
        add("Firewall…", #selector(firewall), icon: "shield", to: tools)
        add(L("Clean up…"), #selector(cleanUp), icon: "trash", to: tools)
        add(L("Test connections"), #selector(test), icon: "stethoscope", to: tools)
        add(L("Flush DNS cache…"), #selector(flushDNS), icon: "arrow.clockwise", to: tools)
        if inst.d.publicIP { add(L("Copy public IP"), #selector(copyIP), icon: "doc.on.doc", to: tools) }
        add(L("Open log"), #selector(openLog), icon: "doc.text", to: tools)
        let t = NSMenuItem(title: "Tools", action: nil, keyEquivalent: ""); t.submenu = tools; menu.addItem(t)

        let tb = NSMenu(), files = Tabs.files()
        add(L("Save now"), chrome == nil ? nil : #selector(saveTabs), icon: "square.and.arrow.down", to: tb)
        add(L("Restart Chrome…"), chrome == nil ? nil : #selector(restartChrome), icon: "arrow.clockwise", to: tb)
        if !files.isEmpty {
            tb.addItem(.separator()); add(L("Restore from:"), nil, to: tb)
            for f in files.prefix(8) { add(f.deletingPathExtension().lastPathComponent, #selector(restoreTabs(_:)), obj: f, to: tb) }
            add(L("Open folder"), #selector(openTabDir), icon: "folder", to: tb)
        }
        let tm = NSMenuItem(title: L("Chrome tabs"), action: nil, keyEquivalent: ""); tm.submenu = tb; if hasChrome { menu.addItem(tm) }

        let ai = NSMenu()
        add(llmBusy ? L("Working…") : (llm.map { L("Active: \($0.capitalized)") } ?? L("Idle, no model active")), nil, to: ai)
        ai.addItem(.separator())
        for m in models {
            add("\(m.key.capitalized) (\(m.label))", llmBusy || llm == m.key ? nil : #selector(llmDo(_:)), on: llm == m.key, obj: m.key, to: ai)
        }
        add("Stop model", llmBusy || llm == nil ? nil : #selector(llmDo(_:)), icon: "stop.fill", obj: "stop", to: ai)
        ai.addItem(.separator())
        add(L("Copy API address"), #selector(copyAPI), icon: "doc.on.doc", to: ai)
        let am = NSMenuItem(title: llm == nil ? L("Local AI") : L("Local AI (\(llm!.capitalized) active)"), action: nil, keyEquivalent: "")
        am.submenu = ai; if hasLLM { menu.addItem(am) }

        let links = NSMenu(), own = inst.d.links.filter { !$0.name.isEmpty && ["http", "https"].contains(URL(string: $0.address)?.scheme ?? "") }
        for s in own { add(s.name, #selector(open(_:)), obj: s.address, to: links) }
        let l = NSMenuItem(title: L("Open"), action: nil, keyEquivalent: ""); l.submenu = links; if !own.isEmpty { menu.addItem(l) }

        menu.addItem(.separator())
        add(L("Settings…"), #selector(settings), icon: "gearshape")
        add(L("Quit AI PowerTools"), #selector(quit))
    }

    @objc func pick(_ i: NSMenuItem) { if let r = i.representedObject as? String, let p = inst.d.profile(r) { apply(p) } }
    @objc func off() {
        busy = true; updateIcon()
        work.async {
            let r = run(netbirdPath, ["down"]), s = readState(), ip = readIP()
            DispatchQueue.main.async {
                self.busy = false; self.state = s; self.ip = ip; self.updateIcon()
                if r.code != 0 { self.message(L("Could not turn off"), r.out) }
            }
        }
    }
    @objc func llmDo(_ i: NSMenuItem) {
        if let k = i.representedObject as? String { llmRun(k) }
    }
    func llmRun(_ k: String, done: ((Bool) -> Void)? = nil) {
        guard !llmBusy else { done?(false); return }
        llmBusy = true; sync()
        llmWork.async {
            let r = run(llmPath, [k]), l = readLLM()
            DispatchQueue.main.async {
                self.llmBusy = false; self.llm = l; self.sync()
                logLine("llm \(k): code \(r.code)")
                if let done { done(r.code == 0) } else if r.code != 0 { self.message(L("Local AI: \(k) failed"), r.out) }
            }
        }
    }
    @objc func copyAPI() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("http://127.0.0.1:8800/v1", forType: .string)
    }
    // Reloading mDNSResponder needs administrator rights; macOS asks for them itself.
    @objc func flushDNS() {
        NSApp.activate(ignoringOtherApps: true)
        switch runAdmin(["/usr/bin/dscacheutil -flushcache", "/usr/bin/killall -HUP mDNSResponder"], prompt: L("AI PowerTools wants to flush the DNS cache.")) {
        case .cancelled: return
        case .failed(let m): message(L("Could not flush the DNS cache"), m)
        case .ok: logLine("dns cache flushed"); message(L("DNS cache flushed"), "")
        }
    }
    /// Meters only run while they are visible.
    func updateMeters() { popover.isShown || (chat.open && chat.nav.mode == .system) ? stats.start() : stats.stop() }
    func setUpPanel() {
        chat.switched = { [weak self] in guard let s = self else { return }; s.updateMeters(); s.updateIcon(); if s.chat.open, s.chat.nav.mode == .system { s.sync(); s.refresh() } }
        chat.system = { [weak self] in
            guard let s = self else { return AnyView(EmptyView()) }
            return AnyView(PanelView(s: s.stats, pick: { [weak s] in s?.apply($0) }, llmDo: { [weak s] in s?.llmRun($0) }, more: { [weak s] in s?.showMenu() }, chrome: { [weak s] in s?.restartChrome() }, clean: { [weak s] in s?.cleanUp() }, fw: { [weak s] in s?.firewall() }, chat: nil, wide: nil))
        }
        chat.security.perform = { [weak self] d in
            switch d { case "vpn": SettingsWindow.shared.present(2); case "system": self?.chat.present(.system); case "firewall": self?.firewall(); case "s3backup": self?.backup(); default: self?.cleanUp() }
        }
        BenchmarkModel.shared.switchTo = { [weak self] k, r in self?.llmRun(k, done: r) ?? r(false) }; BenchmarkModel.shared.active = { [weak self] in self?.llm }
        chat.extraTools = [
            ToolTile(icon: "cpu", title: L("AI models"), explanation: L("Pick a mode, see what fits")) { [weak self] in self?.chat.dismiss(); BenchmarkModel.showModels() },
            ToolTile(icon: "brain", title: L("Memory"), explanation: L("What your assistant knows")) { [weak self] in self?.chat.dismiss(); MemoryModel.show() },
            ToolTile(icon: "puzzlepiece.extension", title: L("Your own tools"), explanation: L("Add or build them")) { [weak self] in self?.chat.dismiss(); ExtensionModel.show() },
            ToolTile(icon: "speedometer", title: L("AI benchmark"), explanation: L("Find the best model")) { [weak self] in self?.chat.dismiss(); self?.benchmark() },
            ToolTile(icon: "externaldrive.badge.icloud", title: L("Backup"), explanation: L("Encrypted, to your own storage")) { [weak self] in self?.chat.dismiss(); self?.backup() },
            ToolTile(icon: "shield.lefthalf.filled", title: "Firewall", explanation: L("Rules and connections")) { [weak self] in self?.chat.dismiss(); self?.firewall() },
            ToolTile(icon: "trash", title: L("Clean up"), explanation: L("Free up space")) { [weak self] in self?.chat.dismiss(); self?.cleanUp() },
            ToolTile(icon: "stethoscope", title: L("Connections"), explanation: L("Test your networks")) { [weak self] in self?.test() },
            ToolTile(icon: "arrow.clockwise", title: L("Flush DNS"), explanation: L("Asks for your password")) { [weak self] in self?.flushDNS() }]
        if hasChrome { chat.extraTools.append(ToolTile(icon: "macwindow.on.rectangle", title: L("Restart Chrome"), explanation: L("Keeps your tabs")) { [weak self] in self?.chat.dismiss(); self?.restartChrome() }) }
    }
    func applicationWillTerminate(_ n: Notification) { if chat.memos.isRecording { chat.memos.stop() }; chat.stickies.writeAll(); BackupModel.shared.stop() }
    @objc func newSticky() { chat.stickies.new() }
    @objc func memo() { chat.memos.switchTo() }
    @objc func openPart(_ i: NSMenuItem) { if let o = (i.representedObject as? String).flatMap(Feature.init) { chat.present(o) } }
    func appearance() {
        let w = UserDefaults.standard.string(forKey: "appearance")
        NSApp.appearance = w == "light" ? NSAppearance(named: .aqua) : w == "dark" ? NSAppearance(named: .darkAqua) : nil
    }
    @objc func chooseAppearance(_ i: NSMenuItem) { UserDefaults.standard.set(i.representedObject as? String, forKey: "appearance"); appearance() }
    @objc func openVoice() { popover.close(); chat.voiceChat() }
    @objc func toggleStrip() { chat.strip.on.toggle() }
    @objc func openChat() { popover.close(); chat.choose(.chat) }
    @objc func firewall() { popover.close(); FirewallWindow.shared.show() }
    @objc func cleanUp() { popover.close(); CleanWindow.shared.show() }
    @objc func backup() { popover.close(); ToolWindow.show("backup", L("Backup"), NSSize(width: 600, height: 640), BackupView(m: .shared)) }
    @objc func benchmark() { popover.close(); BenchmarkModel.shared.load(); ToolWindow.show("benchmark", L("AI benchmark"), NSSize(width: 640, height: 660), BenchmarkView(m: .shared)) }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func openLog() { NSWorkspace.shared.open(logURL) }
    @objc func copyIP() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip.components(separatedBy: " ").first ?? ip, forType: .string)
    }
    @objc func open(_ i: NSMenuItem) { if let s = i.representedObject as? String, let u = URL(string: s) { NSWorkspace.shared.open(u) } }
    @objc func test() {
        DispatchQueue.global().async {
            let r = testAll()
            DispatchQueue.main.async { self.message(L("Connections"), r) }
        }
    }

    // Chrome that keeps running through an update loses its access to the local network.
    let hasChrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil
    var chrome: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first }
    var chromeStale: Bool {
        guard let c = chrome, let u = c.bundleURL, let start = c.launchDate,
              let m = try? FileManager.default.attributesOfItem(atPath: u.path + "/Contents/Info.plist")[.modificationDate] as? Date else { return false }
        return m > start
    }
    @objc func restartChrome() {
        DispatchQueue.global().async {
            do {
                let t = try Tabs.read(), f = try Tabs.save(t.windows)
                DispatchQueue.main.async { self.confirmRestart(t.windows, t.incognito, f) }
            } catch { DispatchQueue.main.async { self.message(L("Chrome was not restarted: could not save your tabs"), error.localizedDescription) } }
        }
    }
    func confirmRestart(_ w: TabWindows, _ incognito: Int, _ file: URL) {
        let a = NSAlert(); a.messageText = L("Restart Chrome?")
        a.informativeText = L("\(w.reduce(0) { $0 + $1.count }) tabs in \(w.count) windows have been saved. After the restart you choose which to reopen.\n\nNot saved: text you typed into forms")
            + (incognito > 0 ? L(" and \(incognito) incognito window(s).") : ".")
        a.addButton(withTitle: L("Restart")); a.addButton(withTitle: L("Cancel"))
        a.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn, let c = chrome, let u = c.bundleURL else { return }
        c.terminate()      // quit normally, never by force
        DispatchQueue.global().async {
            for _ in 0..<60 where !c.isTerminated { Thread.sleep(forTimeInterval: 0.5) }
            guard c.isTerminated else {
                DispatchQueue.main.async { self.message(L("Chrome did not quit"), L("A tab is probably still asking for confirmation. Your tabs have been saved.")) }
                return
            }
            Thread.sleep(forTimeInterval: 1)
            NSWorkspace.shared.openApplication(at: u, configuration: .init())
            Thread.sleep(forTimeInterval: 6)      // Chrome may restore windows by itself
            self.offer(file)
        }
    }
    func offer(_ f: URL) {      // on a background thread
        guard let s = try? String(contentsOf: f, encoding: .utf8) else { return }
        let w = Tabs.parse(s)
        let open = chrome == nil ? [] : Set(((try? Tabs.read().windows) ?? []).flatMap { $0 }.map(\.url))
        DispatchQueue.main.async {
            if w.isEmpty { self.message(L("There are no tabs in this file"), ""); return }
            if w.allSatisfy({ $0.allSatisfy { open.contains($0.url) } }) { self.message(L("All your tabs are already open"), ""); return }
            TabPicker.shared.show(w, already: open) { self.message(L("Could not open"), $0) }
        }
    }
    @objc func saveTabs() {
        DispatchQueue.global().async {
            do {
                let t = try Tabs.read(); _ = try Tabs.save(t.windows)
                DispatchQueue.main.async { self.message(L("Tabs saved"), L("\(t.windows.reduce(0) { $0 + $1.count }) tabs in \(t.windows.count) windows.")) }
            } catch { DispatchQueue.main.async { self.message(L("Could not save"), error.localizedDescription) } }
        }
    }
    @objc func restoreTabs(_ i: NSMenuItem) { if let f = i.representedObject as? URL { DispatchQueue.global().async { self.offer(f) } } }
    @objc func openTabDir() { NSWorkspace.shared.open(Tabs.dir) }
}

// MARK: - Self-test
if CommandLine.arguments.contains("--self-test") {
    var bad = 0
    for (t, w) in [("Actief: vrij (org/x) op :8800\nKeuze: llm gewoon", "vrij"), ("Actief: gewoon (y) op :8800", "gewoon"), ("Geen model actief.\nKeuze: llm gewoon | llm vrij", nil as String?)] {
        let g = parseLLM(t); if g != w { bad += 1 }; print(g == w ? "ok  " : "FAIL", "llm-status ->", g ?? "in rust")
    }
    let tw: TabWindows = [[Tab(title: "- Rare == titel \"x\"", url: "https://a.nl/?q=1#x"), Tab(title: "", url: "https://b.nl/")], [Tab(title: "é 漢字", url: "chrome://settings/")]]
    let td = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let saved = try? Tabs.save(tw, in: td), mode = saved.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.posixPermissions] as? Int }
    let pm = PickModel(tw, already: ["https://b.nl/"])
    for (n, ok) in languageTest() + vpnTest() + settingsTest() + cleanerTest() + firewallTest() + chatTest() + stripTest() + appleTest() + securityTest() + windowTest() + botTest() + backupTest() + benchmarkTest() + modelsTest() + screenTest() + extensionTest() + plannerTest() + stickyTest() + utilitiesTest() + voiceTest() + attachmentTest() + [("model switch: Dutch word too", listModels { $0 == "lijst" ? "a|b|c" : "  llm lijst   key|label|model-id (for the app)" }.count == 1 && listModels { $0 == "list" ? "a|b|c" : "" }.count == 1), ("read model list", parseModels("standaard|Gemma · 4-bit|a/b\nx") == [LLMModel(key: "standaard", label: "Gemma · 4-bit", repo: "a/b")]), ("save tabs and read them back", saved != nil), ("file readable only by you", mode == 0o600),
                    ("selection skips open tabs", pm.selected == [[tw[0][0]], tw[1]])] { if !ok { bad += 1 }; print(ok ? "ok  " : "FAIL", n) }
    try? FileManager.default.removeItem(at: td)
    print("live:", readPlace(), readState(), readIP()); print(testAll())
    exit(bad == 0 ? 0 : 1)
}

if let i = CommandLine.arguments.firstIndex(of: "--picture"), CommandLine.arguments.count > i + 1 {
    let s = Stats(), st = readState(); s.network = L("You are home"); s.ip = readIP(); s.profile = st.profile
    if CommandLine.arguments.contains("--bare") { s.hasAI = false }
    if CommandLine.arguments.contains("--ai-example") { s.llm = "unrestricted"; s.tps = 45.3 }
    s.models = listModels()
    s.start(); RunLoop.main.run(until: Date().addingTimeInterval(9)); s.stop()
    exit(MainActor.assumeIsolated { renderPanel(s, to: CommandLine.arguments[i + 1]) } ? 0 : 1)
}

if CommandLine.arguments.contains("--tabs-test") {      // reads counts only; opens and closes its own test window
    do {
        let t = try Tabs.read(), n = t.windows.reduce(0) { $0 + $1.count }
        print("read: \(t.windows.count) windows, \(n) tabs, \(t.incognito) incognito; round trip ok: \(Tabs.parse(Tabs.text(t.windows)) == t.windows)")
        let mine = ["https://example.com/?aipt=1", "https://example.com/?aipt=2"]
        try Tabs.open([mine.map { Tab(title: "", url: $0) }]); Thread.sleep(forTimeInterval: 3)
        print("test window found: \(try Tabs.read().windows.contains { $0.map(\.url) == mine })")
        print("closed: " + (try Tabs.js("const c=Application('Google Chrome');let n=0;for(const w of c.windows()){const u=w.mode()==='incognito'?[]:w.tabs.url();if(u.length===2&&u.every(x=>x.startsWith('https://example.com/?aipt='))){w.close();n++}} n")))
        print("after: \(try Tabs.read().windows.reduce(0) { $0 + $1.count }) tabs")
        exit(0)
    } catch { print("FAIL", error.localizedDescription); exit(1) }
}

if CommandLine.arguments.contains("--keys-test") {      // sends events to its own panel only
    _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory)
    let s = Stats(), d = ChatDrawer(s) { _ in }; s.llm = "test"; AppSettings.shared.d.ai = "llm"
    func wait(_ t: Double) { let until = Date().addingTimeInterval(t); while let e = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) { NSApp.sendEvent(e) } }
    d.present(.chat); wait(1)
    let w = NSApp.windows.first { $0 is DrawerPanel }!, m = d.model
    func key(_ c: String, _ k: UInt16, _ f: NSEvent.ModifierFlags = []) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: k)!
        if !(f.contains(.command) && w.performKeyEquivalent(with: e)) { w.sendEvent(e) }; wait(0.15)
    }
    var problem = 0; func ok(_ n: String, _ b: Bool) { if !b { problem += 1 }; print(b ? "ok  " : "FAIL", n) }
    key("a", 0); key("\r", 36, .shift); key("b", 11); ok("shift-enter adds a line", m.input == "a\nb")
    key("a", 0, .command); key("c", 8); ok("cmd-A selects all", m.input == "c")
    key("/", 44, .command); ok("cmd-/ shows the overview", m.showKeys); key("\u{1b}", 53); ok("esc closes the overview, not the panel", !m.showKeys && w.isVisible)
    key("k", 40, .command); ok("cmd-K shows conversations", m.showList); key("\u{1b}", 53)
    m.input = ""; m.messages = [Message(role: "user", text: "previous")]; wait(0.2); key("\u{F700}", 126); ok("arrow up recalls the question", m.input == "previous")
    key("n", 45, .command); wait(0.4); ok("cmd-N clears the conversation", m.messages.isEmpty)
    key("3", 20, [.command, .option]); ok("option-cmd-3 opens Tasks", d.nav.mode == .tasks)
    key("5", 23, [.command, .option]); ok("option-cmd-5 opens Memos", d.nav.mode == .memos)
    key("\u{1b}", 53); wait(0.5); ok("esc closes the panel", !w.isVisible)
    let pin = PinState.shared.on; PinState.shared.on = false; d.present(.tools); wait(0.5)
    d.outside(.zero, NSPoint(x: 90, y: 0)); wait(0.4); ok("dragging outside the panel does not close it", w.isVisible)
    key("p", 35, .command); d.outside(.zero, .zero); wait(0.4); ok("cmd-P pins: click outside does not close", PinState.shared.on && w.isVisible)
    key("p", 35, .command); d.outside(.zero, .zero); wait(0.5); ok("unpinned: click outside closes", !w.isVisible); PinState.shared.on = pin
    d.strip.build(); wait(0.4)
    if let r = NSApp.windows.first(where: { $0.title == L("Tabs") }), let h = r.contentView as? EdgeStripHost {
        let e = NSEvent.enterExitEvent(with: .mouseEntered, location: NSPoint(x: 5, y: r.frame.height - 60), modifierFlags: [], timestamp: 0, windowNumber: r.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        h.mouseEntered(with: e); wait(0.7); ok("tabs slide out with a name", r.frame.width == TabMetrics.wide && h.m.subtitle == .calendar)
        if let i = CommandLine.arguments.last, i.hasSuffix(".png") { run("/usr/sbin/screencapture", ["-x", "-o", "-l\(r.windowNumber)", i]) }
        h.mouseExited(with: e); wait(0.6); ok("tabs slide back in", r.frame.width == EdgeStrip.rest)
    }
    d.present(.settings); wait(0.5); ok("settings button opens the settings window, not a page", d.nav.mode != .settings && NSApp.windows.contains { $0.isVisible && $0.contentViewController is NSTabViewController })
    exit(problem == 0 ? 0 : 1)
}

if let i = CommandLine.arguments.firstIndex(of: "--backup-test"), CommandLine.arguments.count > i + 2 {      // <address> <empty folder>; keys from AIPT_KEY and AIPT_SECRET. Real storage, own bucket, nothing in the Keychain
    var b = BackupSettings(); b.url = CommandLine.arguments[i + 1]; b.key = ProcessInfo.processInfo.environment["AIPT_KEY"] ?? ""; b.bucket = "aipt-test-\(UUID().uuidString.prefix(8).lowercased())"
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 2]), fm = FileManager.default, from = dir.appendingPathComponent("from"), secret = ProcessInfo.processInfo.environment["AIPT_SECRET"] ?? ""
    var problem = 0; func ok(_ n: String, _ g: Bool, _ x: String = "") { if !g { problem += 1 }; print(g ? "ok  " : "FAIL", n, x) }
    let done = DispatchSemaphore(value: 0); Task.detached { do { try await Restic.install() } catch { print(error.localizedDescription) }; done.signal() }; done.wait()
    ok("restic is there", fm.isExecutableFile(atPath: Restic.path))
    try? fm.createDirectory(at: from.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
    var data = Data(count: 30_000_000); data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    try? data.write(to: from.appendingPathComponent("big é.bin")); try? Data("first".utf8).write(to: from.appendingPathComponent("a.txt")); try? Data("x".utf8).write(to: from.appendingPathComponent("node_modules/x"))
    let r = Restic(settings: b, secret: secret, password: "right"); var seen = 0.0
    ok("wrong secret is refused", Restic(settings: b, secret: "wrong", password: "right").connect().map { print("    ", $0) } != nil)
    ok("creates the backup", r.connect() == nil, r.connect() ?? ""); ok("connects again", r.connect() == nil)
    ok("wrong recovery key is refused", Restic(settings: b, secret: secret, password: "wrong").connect() == L("This storage already has a backup with another recovery key. Enter that key below."))
    let one = r.backup([from.path]) { seen = max(seen, $0) }; ok("first backup", one.problem == nil && one.files == 2 && one.added > 29e6 && seen > 0, "\(one)")
    try? Data("second".utf8).write(to: from.appendingPathComponent("a.txt"))
    let two = r.backup([from.path]) { _ in }; ok("second backup sends only the change", two.problem == nil && two.added < 1e6, "\(two)")
    let l = r.snapshots(); ok("two backups", l.count == 2); ok("check", r.verify() == nil)
    let to = dir.appendingPathComponent("to"); ok("restore the first", r.restore(l.last?.id ?? "", to: to.path) == nil)
    let back = (fm.enumerator(at: to, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []).first { $0.lastPathComponent == "a.txt" }?.deletingLastPathComponent() ?? to
    ok("restored files are the same", (try? Data(contentsOf: back.appendingPathComponent("big é.bin"))) == data && (try? String(contentsOf: back.appendingPathComponent("a.txt"), encoding: .utf8)) == "first" && !fm.fileExists(atPath: back.appendingPathComponent("node_modules").path))
    // restic also keeps the very first one as long as there is less than a full series.
    let three = r.backup([from.path]) { _ in }, all = r.snapshots(); ok("tidying keeps the latest and the first", three.problem == nil && all.count == 3 && r.tidy() == nil && r.snapshots().map(\.id) == [all[0].id, all[2].id])
    b.url = "http://127.0.0.1:9"; ok("unreachable storage", Restic(settings: b, secret: secret, password: "right").connect().map { print("    ", $0) } != nil)
    exit(problem == 0 ? 0 : 1)
}

if CommandLine.arguments.contains("--benchmark-test") {      // really switches between the models of `llm` and puts the old one back
    AppSettings.shared.d.ai = "llm"; let m = BenchmarkModel.shared; m.results = []
    m.active = { readLLM() }; m.switchTo = { k, r in DispatchQueue.global().async { let c = run(llmPath, [k]).code; DispatchQueue.main.async { r(c == 0) } } }
    func wait(_ t: Double, _ done: () -> Bool) { let until = Date().addingTimeInterval(t); while Date() < until, !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } }
    let before = readLLM(), b = Date(); m.load(); wait(5) { !m.models.isEmpty }; print("models:", m.models.map(\.id)); m.start(); wait(400) { m.busy.isEmpty }
    for r in m.results { print(r, "\n   ", Bench.issue(r)?.absoluteString.prefix(110) ?? "FAIL") }
    print(m.notice, String(format: "%.0fs", Date().timeIntervalSince(b)), readLLM() == before ? "ok   same model as before: \(before ?? "none")" : "FAIL model changed"); exit(0)
}

if CommandLine.arguments.contains("--ai-test") {      // real questions to the model (Apple's, or the running `llm`), in Dutch and English; use AIPT_DATA and AIPT_SETTINGS for separate data
    AppSettings.shared.d.ai = CommandLine.arguments.contains("llm") ? "llm" : "apple"
    let m = ChatModel(); m.appTool = { n, a, reply in print("   [\(n)] \(a)"); reply(n == "calendar_read" ? "2026-12-24 10:00-11:00: Dentist" : n == "tasks_read" ? "No open tasks." : "Task added.") }
    func wait(_ t: Double, _ done: () -> Bool = { false }) { let until = Date().addingTimeInterval(t); while Date() < until, !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
    for v in ["Leg in twee zinnen uit wat een firewall doet.", "Vat samen: de vergadering is verplaatst naar dinsdag, Karin regelt de zaal en Tom stuurt voor vrijdag de cijfers.", "Wat staat er morgen in mijn agenda?", "Zet op mijn takenlijst: morgen 14:00 de bank bellen.", "What is the capital of Portugal?"] {
        let b = Date(); m.submit(v); wait(20) { if m.approval != nil { print("   [approval] \(m.approval!.title) \(m.approval!.detail)"); m.answer(true) }; return !m.busy }
        print(v, "\n  ->", m.lastAnswer ?? "-", m.problem.map { "FAIL: \($0)" } ?? "", String(format: "%.1fs", Date().timeIntervalSince(b)))
    }
    if CommandLine.arguments.contains("--bot") {      // a bot in our own test window, and the example tool
        _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory); NSApp.finishLaunching()
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), c = Process(), x = ExtensionModel.shared, s = AppSettings.shared; try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        c.executableURL = Bundle.main.executableURL; c.arguments = ["--screen-test", "--window", d.path]; try? c.run(); wait(3)
        m.appTool = { n, a, reply in
            print("   [\(n)] \(a)"); let g = a.mapValues { v -> Any in v is NSNumber ? (v as! NSNumber).intValue : v }
            DispatchQueue.global().async { let r = ScreenControl.shared.test(n, g, c.processIdentifier); DispatchQueue.main.async { reply(r) } }
        }
        func ask(_ v: String) { let b = Date(); m.submit(v); wait(60) { if let a = m.approval { print("   [approval, more: \(a.more)] \(a.title) \(a.detail)"); m.answer(true) }; return !m.busy }; print(v, "\n  ->", m.lastAnswer ?? "-", m.problem.map { "FAIL: \($0)" } ?? "", String(format: "%.1fs", Date().timeIntervalSince(b))) }
        func state() -> String { wait(0.5); return (try? String(contentsOf: d.appendingPathComponent("state"), encoding: .utf8)) ?? "-" }
        x.send = { m.send($0) }; print(ExtensionModel.install(URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/examples/text-count"), into: ExtensionModel.folder) ?? "example installed"); x.refresh(); wait(2)
        for e in x.items where e.id == "text-count" { s.d.extensions[e.id] = e.hash }; print("own tools:", s.d.extensions.keys.sorted())
        ask("Use the text count tool to count the words in: the quick brown fox jumps over the lazy dog")
        m.new(); m.bot = Bot(name: "Tester", task: "Do what I ask in the app Test. Look first, then act.", allowed: ["screen"], apps: [BotApp(id: "test", name: "Test")]); wait(1)
        ask("In the app Test, click the button Continue."); print("  state:", state())
        ask("In the app Test, type blue shoes in the field Query on the page, then click Search now."); print("  state:", state()); c.terminate()
    }
    exit(0)
}

// --screen-test: works in a window of its own, with a page in it. Touches no other app.
if CommandLine.arguments.contains("--screen-test") { runScreenTest() }

// --capture <folder>: captures the app's own windows for review; use AIPT_SETTINGS for separate settings.
if let i = CommandLine.arguments.firstIndex(of: "--capture"), CommandLine.arguments.count > i + 1 {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory)
    let w = SettingsWindow.shared, m = w.model, map = CommandLine.arguments[i + 1]
    NSApp.appearance = UserDefaults.standard.string(forKey: "appearance") == "dark" ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
    func wait(_ t: Double) { let until = Date().addingTimeInterval(t); while let e = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) { NSApp.sendEvent(e) } }
    func photo(_ n: String) { wait(1); if let v = NSApp.keyWindow ?? NSApp.windows.last(where: \.isVisible) { run("/usr/sbin/screencapture", ["-x", "-o", "-l\(v.windowNumber)", "\(map)/\(n).png"]) } }
    let own = CommandLine.arguments.contains("--read")      // only show the real settings, do not touch them
    if !own {
        w.welcome(); photo("welcome0"); m.step = 1; photo("welcome1"); m.step = 2; photo("welcome2"); NSApp.keyWindow?.close()
        m.i.d.ai = "openai"
    }
    for t in 0..<4 {
        w.present(t); photo("inst\(t)")
        // The content must fit the window exactly, otherwise the sides are cut off.
        if let v = NSApp.windows.first(where: { $0.contentViewController is NSTabViewController }), let c = (v.contentViewController as? NSTabViewController)?.tabViewItems[t].viewController?.view {
            print("window \(t):", c.frame.width == v.contentLayoutRect.width && c.frame.width >= SettingsWindow.smallest.width ? "ok  " : "FAIL", Int(c.frame.width), Int(v.contentLayoutRect.width), Int(v.contentLayoutRect.height))
            // Larger and smaller, and the size stays when you switch tabs.
            for s in [NSSize(width: 860, height: 760), SettingsWindow.smallest] {
                v.setContentSize(s); wait(0.2); let a = v.frame.size; w.present((t + 1) % 4); wait(0.5); w.present(t); wait(0.5)
                print("window \(t) resized:", v.frame.size == a && c.frame.width == v.contentLayoutRect.width ? "ok  " : "FAIL", Int(v.frame.width), Int(v.frame.height)); if t == 0 { photo("inst0-\(Int(s.width))") }
            }
            v.setContentSize(SettingsWindow.size); wait(0.2)
        }
    }
    if !own {
        let b = BenchmarkModel.shared, k = BackupModel.shared
        b.models = [BenchModel(id: "org/model-4bit", name: "Model · 4-bit", key: "standard"), BenchModel(id: "org/model-heretic-4bit", name: "Model Heretic · 4-bit", key: "unrestricted")]; b.chosen = Set(b.models.map(\.id))
        b.results = [BenchResult(model: "org/model-heretic-4bit", uncensored: true, chip: "Apple M2 Pro", memory: 16, macOS: 27, speed: 44, quality: 92, open: 100, temperature: 0.2)]
        ToolWindow.show("benchmark", L("AI benchmark"), NSSize(width: 640, height: 760), BenchmarkView(m: b)); photo("benchmark"); NSApp.keyWindow?.close()
        ToolWindow.show("models", L("AI models"), NSSize(width: 660, height: 860), ModelsView(m: b)); photo("models"); NSApp.keyWindow?.close()
        let me = MemoryModel.shared, ex = ExtensionModel.shared
        me.receive(["items": [["id": 3, "kind": "howto", "text": "Deploys with Forge", "source": "claude-code", "pending": true], ["id": 2, "kind": "preference", "text": "Prefers short answers", "source": "chat", "pinned": true], ["id": 1, "kind": "fact", "text": "Works from home on Fridays", "source": "user", "private": true]]]); me.sharing = true
        ToolWindow.show("memory", L("Memory"), NSSize(width: 620, height: 640), MemoryView(m: me)); photo("memory"); NSApp.keyWindow?.close()
        ex.items = [Extension(["id": "text-count", "hash": "a", "manifest": ["name": "Text count", "version": "1.0", "description": "Counts the words and characters of a text."]]), Extension(["id": "weather", "hash": "b", "manifest": ["name": "Weather", "mcp": ["npx"], "access": ["network": true]]]), Extension(["id": "broken", "error": "tool.json is missing."])]; m.i.d.extensions = ["text-count": "a", "weather": "old"]
        ToolWindow.show("extensions", L("Your own tools"), NSSize(width: 620, height: 700), ExtensionsView(m: ex)); photo("extensions"); NSApp.keyWindow?.close()
        ToolWindow.show("backup", L("Backup"), NSSize(width: 600, height: 700), BackupView(m: k)); photo("backup0")
        m.i.d.backup.url = "http://192.168.1.10:9000"; m.i.d.backup.key = "key"; m.i.d.backup.ready = true; k.snapshots = [Snapshot(id: "a", date: Date(), folders: [])]; k.chosen = "a"; k.notice = L("The backup is intact."); photo("backup1"); NSApp.keyWindow?.close()
    }
    if CommandLine.arguments.contains("--panel") {
        if !own { m.i.d.windows = true }
        let s = Stats(), d = ChatDrawer(s) { _ in }; d.present(.security); wait(5)
        m.i.d.bots = own ? m.i.d.bots : [Bot.examples[0], Bot.examples[1]]
        for (o, n) in [(Feature.security, "security"), (.system, "dashboard"), (.bots, "bots"), (.bots, "maker"), (.tools, "tools"), (.chat, "chat")] { if n == "maker" { var b = Bot.examples.first { $0.id == "ex-web" }!; b.start = "x"; d.bots.edit(b) }; if n == "chat" { d.model.approval = Approval(nr: 1, title: L("Your bot is working in \("Safari")"), detail: "button \"Next\"", more: true) }; d.present(o); wait(1.2); if let v = NSApp.windows.first(where: { $0 is DrawerPanel }) { run("/usr/sbin/screencapture", ["-x", "-o", "-l\(v.windowNumber)", "\(map)/\(n).png"]); if n == "chat", let h = NSScreen.screens.first?.frame.maxY { run("/usr/sbin/screencapture", ["-x", "-R\(Int(v.frame.minX + 60)),\(Int(h - v.frame.maxY + 60)),\(Int(v.frame.width - 76)),\(Int(v.frame.height - 90))", "\(map)/real.png"]) } } }
    }
    exit(0)
}

let app = NSApplication.shared, delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
