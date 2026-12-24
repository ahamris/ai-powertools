import AppKit
import Security
import ServiceManagement
import SwiftUI

// Everything that differs per user. Nothing personal in the code; keys are in the Keychain, never in this file.
struct VPNProfile: Codable, Identifiable, Equatable { var id = UUID().uuidString, name = "", short = "", icon = "network", route = ""; var direct: Bool { route.isEmpty } }
struct QuickLink: Codable, Identifiable, Equatable { var id = UUID().uuidString, name = "", address = "" }
struct SettingsData: Codable, Equatable {
    var done = false, notes = "", publicIP = false, wifiName = false, hidden: [String] = []
    var vpnOn = false, manage = "", always: [String] = [], homeRoutes: [String] = [], homeRouter = "", homeMask = "", profiles: [VPNProfile] = []
    var links: [QuickLink] = [], tests: [QuickLink] = []
    var ai = "", url = "", models: [String: String] = [:], personal = false, windows = false
    var order: [String] = [], bots: [Bot] = []
    var backup = BackupSettings(), temperatures: [String: Double] = [:], community = false
    var mode = "everyday", modeModels: [String: String] = [:], extensions: [String: String] = [:]      // extensions: id and the fingerprint the user approved
    var direct: VPNProfile? { profiles.first(where: \.direct) }
    var exitNode: VPNProfile? { profiles.first { !$0.direct } }
    func profile(_ id: String?) -> VPNProfile? { profiles.first { $0.id == id } }
}
enum Provider: String, CaseIterable, Identifiable {
    case apple, llm, server, openai, anthropic, gemini, xai
    var id: String { rawValue }
    var name: String { [L("Apple Intelligence (built in)"), L("Model switch (llm)"), L("Model on this Mac"), "ChatGPT (OpenAI)", "Claude (Anthropic)", "Gemini (Google)", "Grok (xAI)"][Self.allCases.firstIndex(of: self)!] }
    var short: String { ["Apple", L("Local"), L("Local"), "ChatGPT", "Claude", "Gemini", "Grok"][Self.allCases.firstIndex(of: self)!] }
    var cloud: Bool { self != .llm && self != .server && self != .apple }
    var keyPage: String { [.openai: "https://platform.openai.com/api-keys", .anthropic: "https://platform.claude.com/settings/keys", .gemini: "https://aistudio.google.com/apikey", .xai: "https://console.x.ai"][self] ?? "" }
    static var choosable: [Provider] { allCases.filter { $0 == .llm ? hasLLM : $0 == .apple ? AppleAI.mode != .unavailable : true } }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    static let map = NSHomeDirectory() + "/Library/Application Support/AI PowerTools"
    @Published var d = SettingsData() { didSet { if d != oldValue { save(); modified(oldValue) } } }
    @Published var withKey: Set<String> = []
    var activeRepo = ""      // model that the `llm` switch runs now
    var modified: (SettingsData) -> Void = { _ in }
    private let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AIPT_SETTINGS"] ?? map + "/Settings.json")
    init() {
        d = Self.load(file)
        withKey = Set(Provider.allCases.filter { APIKeyStore.exists($0.rawValue) }.map(\.rawValue))
    }
    /// A file that cannot be read is set aside first; otherwise the next change would overwrite the user's bots and choices.
    static func load(_ f: URL) -> SettingsData {
        guard FileManager.default.fileExists(atPath: f.path) else { return SettingsData() }
        if let d = (try? Data(contentsOf: f)).flatMap(read) { return d }
        let to = f.deletingPathExtension().lastPathComponent + " (unreadable \(Int(Date().timeIntervalSince1970))).json"
        do { try FileManager.default.moveItem(at: f, to: f.deletingLastPathComponent().appendingPathComponent(to)); logLine("settings: unreadable, kept as \(to)") } catch { logLine("settings: \(error.localizedDescription)") }
        return SettingsData()
    }
    /// Missing fields get their default value, so an older file keeps working.
    static func read(_ data: Data) -> SettingsData? {
        guard let empty = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(SettingsData())) as? [String: Any], let own = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let together = try? JSONSerialization.data(withJSONObject: fill(empty, own)) else { return nil }
        return try? JSONDecoder().decode(SettingsData.self, from: together)
    }
    private static func fill(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] { a.merging(b) { x, y in if let x = x as? [String: Any], let y = y as? [String: Any] { return fill(x, y) }; return y } }
    private func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try e.encode(d).write(to: file, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { logLine("settings: \(error.localizedDescription)") }
    }
    // MARK: Assistant
    var provider: Provider? { let a = Provider(rawValue: d.ai); return a == .llm && !hasLLM ? nil : a }
    func done(_ s: Stats) -> Bool {
        switch provider { case .apple?: AppleAI.mode == .done; case .llm?: s.llm != nil && !s.llmBusy; case .server?: !d.url.isEmpty && !(d.models["server"] ?? "").isEmpty; case let a?: withKey.contains(a.rawValue); case nil: false }
    }
    func name(_ s: Stats) -> String {
        switch provider { case .llm?: s.llmBusy ? L("Working…") : s.llm?.capitalized ?? L("Choose model"); case .server?: (d.models["server"] ?? "").split(separator: "/").last.map(String.init) ?? L("Choose model"); case let a?: a.short; case nil: L("Choose model") }
    }
    func subtitle(_ s: Stats) -> String {
        switch provider {
        case .llm?: s.llmBusy ? L("Model is loading or stopping…") : s.models.first { $0.key == s.llm }?.label ?? L("No model active")
        case .apple?: L("Built into macOS, on this Mac")
        case .server?: L("On this Mac")
        case let a?: d.personal ? L("\(a.short), online, may read your data") : L("\(a.short), online")
        case nil: L("No model chosen yet")
        }
    }
    /// Goes to the engine with every question, over the internal connection only.
    var forEngine: [String: Any] {
        guard let a = provider else { return [:] }
        var r: [String: Any] = ["kind": a.rawValue, "model": d.models[a.rawValue] ?? "", "personal": d.personal, "vpn": d.vpnOn && hasNetBird ? d.profiles.map(\.name) : []]
        if a == .llm { r["url"] = "http://127.0.0.1:8800/v1" } else if a == .server { r["url"] = d.url }
        if let t = AIMode(rawValue: d.mode)?.temperature ?? d.temperatures[a == .llm ? activeRepo : d.models[a.rawValue] ?? ""], !a.cloud { r["temperature"] = t }
        r["mode"] = d.mode; if !d.extensions.isEmpty { r["extensions"] = d.extensions }
        if withKey.contains(a.rawValue), let k = APIKeyStore.read(a.rawValue) { r["key"] = k }
        return r
    }
    func setKey(_ a: Provider, _ k: String) -> Bool {
        let k = k.trimmingCharacters(in: .whitespacesAndNewlines), ok = APIKeyStore.assign(a.rawValue, k)
        if ok { if k.isEmpty { withKey.remove(a.rawValue) } else { withKey.insert(a.rawValue) } }
        return ok
    }
}
enum APIKeyStore {
    private static var loaded: [String: String] = [:]
    private static func q(_ a: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "AI PowerTools", kSecAttrAccount: a] }
    /// Only asks whether it exists; macOS shows no dialog for that.
    static func exists(_ a: String) -> Bool { SecItemCopyMatching(q(a).merging([kSecReturnAttributes: true]) { $1 } as CFDictionary, nil) == errSecSuccess }
    static func read(_ a: String) -> String? {
        if let k = loaded[a] { return k }
        var r: CFTypeRef?
        guard SecItemCopyMatching(q(a).merging([kSecReturnData: true]) { $1 } as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        loaded[a] = String(decoding: d, as: UTF8.self); return loaded[a]
    }
    static func assign(_ a: String, _ k: String) -> Bool {
        loaded[a] = nil; let w = SecItemDelete(q(a) as CFDictionary)
        if k.isEmpty { return w == errSecSuccess || w == errSecItemNotFound }
        guard SecItemAdd(q(a).merging([kSecValueData: Data(k.utf8), kSecAttrLabel: "AI PowerTools: \(a)"]) { $1 } as CFDictionary, nil) == errSecSuccess else { return false }
        loaded[a] = k; return true
    }
}
/// Models of a server on this Mac.
func modelsFrom(_ url: String) async -> [String]? {
    guard let u = URL(string: url.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/models") else { return nil }
    guard let (b, r) = try? await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: 3)), (r as? HTTPURLResponse)?.statusCode == 200,
          let j = try? JSONSerialization.jsonObject(with: b) as? [String: Any] else { return nil }
    return (j["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
}

// MARK: - Window
final class SettingsModel: ObservableObject {
    @Published var key = ""
    @Published var notice = ""
    @Published var found: [String] = []
    @Published var searching = false
    @Published var networks: [(id: String, reach: String)] = []
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var appearance = UserDefaults.standard.string(forKey: "appearance") ?? "auto"
    @Published var auto = UserDefaults.standard.bool(forKey: "auto")
    @Published var step = 0
    var app: App?
    let i = AppSettings.shared
    func setLogin(_ on: Bool) {
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch { notice = error.localizedDescription }
        login = SMAppService.mainApp.status == .enabled
    }
    /// Looks at the usual ports of well-known programs; on this Mac only.
    func findLocal() {
        guard !searching else { return }
        searching = true; notice = ""
        Task { @MainActor in
            for p in [11434, 1234, 8800, 8080, 8000] where found.isEmpty || i.d.url.isEmpty {
                let u = "http://127.0.0.1:\(p)/v1"
                if let m = await modelsFrom(u), !m.isEmpty { i.d.url = u; found = m; if !m.contains(i.d.models["server"] ?? "") { i.d.models["server"] = m[0] }; break }
            }
            searching = false
            if found.isEmpty { notice = L("No model found. First start a program such as LM Studio, Ollama or MLX.") }
        }
    }
    func loadModels() { Task { @MainActor in if let m = await modelsFrom(i.d.url) { found = m } } }
    func loadNetworks() { guard hasNetBird else { return }; DispatchQueue.global().async { let n = vpnNetworks(); DispatchQueue.main.async { self.networks = n } } }
    func chooseFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = L("Choose")
        if p.runModal() == .OK, let u = p.url { i.d.notes = u.path; notice = L("The new folder takes effect after you restart the app.") }
    }
}
struct AIChoice: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var i: AppSettings
    var body: some View {
        Section {
            Picker("Model", selection: $i.d.ai) { Text(L("None")).tag(""); ForEach(Provider.choosable) { Text($0.name).tag($0.rawValue) } }
                .onChange(of: i.d.ai) { _, _ in m.key = ""; m.notice = ""; m.found = []; if i.provider == .server { m.findLocal() } }
            switch i.provider {
            case .server?:
                TextField(L("Address"), text: $i.d.url, prompt: Text(verbatim: "http://127.0.0.1:11434/v1")).onSubmit { m.loadModels() }
                if m.found.isEmpty { TextField(L("Model name"), text: model("server")) } else { Picker(L("Model name"), selection: model("server")) { ForEach(m.found, id: \.self) { Text(verbatim: $0).tag($0) } } }
                HStack { if !m.notice.isEmpty { Text(m.notice).foregroundStyle(.secondary) }; Spacer(); Button(m.searching ? L("Searching…") : L("Find on this Mac")) { m.found = []; m.findLocal() }.disabled(m.searching) }
            case let a? where a.cloud:
                if i.withKey.contains(a.rawValue) {
                    LabeledContent(L("API key")) { HStack { Label(L("In your Keychain"), systemImage: "checkmark.circle.fill").foregroundStyle(.green); Button(L("Delete")) { _ = i.setKey(a, "") } } }
                    Picker(L("Quality"), selection: model(a.rawValue)) { Text(L("Fast and inexpensive")).tag("quick"); Text(L("Balanced")).tag(""); Text(L("Smartest")).tag("slim") }
                } else {
                    SecureField(L("API key"), text: $m.key, prompt: Text(L("Paste your API key here"))).onSubmit { save(a) }
                    HStack { Link(L("Get an API key"), destination: URL(string: a.keyPage)!); if !m.notice.isEmpty { Text(m.notice).foregroundStyle(.red) }; Spacer(); Button(L("Save")) { save(a) }.disabled(m.key.trimmingCharacters(in: .whitespaces).isEmpty) }
                }
            case .apple? where AppleAI.mode == .disabled: LabeledContent(L("Apple Intelligence is turned off")) { Button(L("Turn On")) { NSWorkspace.shared.open(URL(string: panelView("Siri-Settings.extension"))!) } }
            case .apple? where AppleAI.mode == .loading: Text(L("macOS is still preparing the model. Try again later.")).foregroundStyle(.secondary)
            default: EmptyView()
            }
        } header: { Text(L("Assistant")) } footer: {
            switch i.provider {
            case .apple?: Text(L("Free and already installed; everything stays on this Mac. Good for short questions, your calendar and your tasks. A larger model is better for long texts.")).foregroundStyle(.secondary)
            case .llm?, .server?: Text(L("Everything stays on this Mac.")).foregroundStyle(.secondary)
            case let a?: Text(L("Your questions and attachments go straight to \(a.short). You pay the provider per use; a regular subscription such as ChatGPT Plus does not cover this.")).foregroundStyle(.secondary)
            case nil: Text(L("Everything else works without a model.")).foregroundStyle(.secondary)
            }
        }
        if i.provider?.cloud == true {
            Section {
                Toggle(L("May use my calendar, tasks, notes and memory"), isOn: $i.d.personal)
            } header: { Text(L("Personal data")) } footer: { Text(L("When this is off, the provider only sees what you type or attach and the status of your Mac. Conversations with a local model are never sent.")).foregroundStyle(.secondary) }
        }
    }
    func model(_ k: String) -> Binding<String> { Binding(get: { i.d.models[k] ?? "" }, set: { i.d.models[k] = $0 }) }
    func save(_ a: Provider) { m.notice = i.setKey(a, m.key) ? "" : L("Could not save to the Keychain."); m.key = "" }
}
final class DragState: ObservableObject { @Published var above: Feature? }
struct GeneralView: View {
    @ObservedObject var pinned = PinState.shared
    @ObservedObject var sleep = DragState()
    var above: Feature? { get { sleep.above } nonmutating set { sleep.above = newValue } }
    func shift(_ w: String, _ n: String) { withAnimation { i.d.order = Feature.shift(Feature.ordered(i.d.order).map(\.rawValue), w, to: n) } }
    func step(_ o: Feature, _ d: Int) { let l = Feature.ordered(i.d.order), n = l.firstIndex(of: o)! + d; if l.indices.contains(n) { shift(o.rawValue, l[n].rawValue) } }
    @ObservedObject var m: SettingsModel
    @ObservedObject var i: AppSettings
    var body: some View {
        Form {
            Section {
                Toggle(L("Open at login"), isOn: Binding(get: { m.login }, set: { m.setLogin($0) }))
                Picker(L("Appearance"), selection: $m.appearance) { Text(L("Automatic")).tag("auto"); Text(L("Light")).tag("light"); Text(L("Dark")).tag("dark") }
                    .onChange(of: m.appearance) { _, w in UserDefaults.standard.set(w, forKey: "appearance"); m.app?.appearance() }
                Picker(L("Tabs at the edge of the screen"), selection: Binding(get: { EdgeStrip.mode }, set: { m.objectWillChange.send(); m.app?.chat.strip.assign($0) })) { Text(L("When the pointer touches the edge")).tag("edge"); Text(L("Always visible")).tag("always"); Text(L("Off")).tag("off") }
                Toggle(L("Keep the panel open when I click elsewhere"), isOn: $pinned.on)
            }
            Section {
                ForEach(Feature.ordered(i.d.order)) { o in
                    HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                    Toggle(isOn: Binding(get: { !i.d.hidden.contains(o.rawValue) }, set: { on in if on { i.d.hidden.removeAll { $0 == o.rawValue } } else { i.d.hidden.append(o.rawValue) } })) { Label { Text(o.title) } icon: { Image(systemName: o.icon).foregroundStyle(o.color) } }.disabled(o == .system)
                    }
                    .padding(.vertical, 1).contentShape(Rectangle())
                    .overlay(alignment: .top) { if above == o { Capsule().fill(Color.accentColor).frame(height: 2).offset(y: -6) } }
                    .draggable(o.rawValue) { Label(o.title, systemImage: o.icon).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)) }
                    .dropDestination(for: String.self) { l, _ in above = nil; guard let w = l.first, Feature(rawValue: w) != nil else { return false }; shift(w, o.rawValue); return true } isTargeted: { t in if t { above = o } else if above == o { above = nil } }
                    .contextMenu { Button(L("Move Up")) { step(o, -1) }; Button(L("Move Down")) { step(o, 1) } }
                    .accessibilityAction(named: L("Move Up")) { step(o, -1) }.accessibilityAction(named: L("Move Down")) { step(o, 1) }
                }
            } header: { Text(L("Features")) } footer: { HStack { Text(L("Drag to change the order of the tabs.")).foregroundStyle(.secondary); Spacer(); if !i.d.order.isEmpty { Button(L("Default Order")) { i.d.order = [] }.controlSize(.small) } } }
            Section {
                Toggle(L("Arrange windows with keyboard shortcuts"), isOn: Binding(get: { i.d.windows }, set: { i.d.windows = $0; if $0, !WindowArranger.allowed { WindowArranger.askAccess() } }))
                if i.d.windows, !WindowArranger.allowed { LabeledContent(L("Permission needed")) { Button(L("Allow access")) { NSWorkspace.shared.open(URL(string: panelView("settings.PrivacySecurity.extension?Privacy_Accessibility"))!) } } }
            } footer: { Text(i.d.windows ? WindowArranger.other.map { L("\($0) is also running. Quit it, or the shortcuts will clash.") } ?? L("⌃⌥ with an arrow places the window on a half; ⌃⌥↩ fills the screen. All shortcuts are listed in Tools.") : L("Place windows on a half or quarter of your screen.")).foregroundStyle(.secondary) }
            Section { LabeledContent(L("Notes")) { HStack { Text(verbatim: (notesFolder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).layoutPriority(1).foregroundStyle(.secondary); Button(L("Change…")) { m.chooseFolder() } } } } footer: { Text(m.notice.isEmpty ? L("Sticky notes and voice memos are regular files in this folder.") : m.notice).foregroundStyle(.secondary) }
        }.formStyle(.grouped)
    }
}
struct AIView: View {
    @ObservedObject var m: SettingsModel
    var body: some View { Form { AIChoice(m: m, i: m.i) }.formStyle(.grouped).onAppear { m.key = ""; m.notice = ""; if m.i.provider == .server { m.loadModels() } } }
}
struct NetworkView: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var i: AppSettings
    static let icons = ["network", "house.fill", "house.and.flag.fill", "building.2.fill", "server.rack", "globe.europe.africa.fill", "airplane", "lock.fill"]
    var body: some View {
        Form {
            Section {
                Toggle(L("Show my public IP address"), isOn: $i.d.publicIP)
                Toggle(L("Show the name of my Wi-Fi network"), isOn: Binding(get: { i.d.wifiName }, set: { i.d.wifiName = $0; if $0 { m.app?.askLocation() } }))
            } footer: { Text(L("The IP address is requested from Cloudflare. macOS asks for your location to show the Wi-Fi name; it is never stored or sent.")).foregroundStyle(.secondary) }
            Section {
                if hasNetBird { Toggle(L("Switch VPN profiles with NetBird"), isOn: $i.d.vpnOn) }
                else { LabeledContent(L("NetBird is not installed")) { Link("Download", destination: URL(string: "https://docs.netbird.io/get-started/install/macos")!) } }
                if i.d.vpnOn {
                    TextField(L("Your own management server"), text: $i.d.manage, prompt: Text(L("Empty for NetBird Cloud")))
                    LabeledContent(L("Home network")) { HStack { Text(verbatim: i.d.homeRouter.isEmpty ? "–" : i.d.homeRouter).foregroundStyle(.secondary); Button(L("I am home now")) { let r = routerNu(); i.d.homeRouter = r.router; i.d.homeMask = r.mask }; if !i.d.homeRouter.isEmpty { Button(L("Clear")) { i.d.homeRouter = ""; i.d.homeMask = "" } } } }
                    Toggle(L("Switch automatically when my network changes"), isOn: $m.auto).onChange(of: m.auto) { _, a in UserDefaults.standard.set(a, forKey: "auto") }.disabled(i.d.homeRouter.isEmpty)
                }
            } header: { Text("VPN") }
            if i.d.vpnOn {
                Section {
                    ForEach($i.d.profiles) { $p in
                        HStack {
                            Picker("", selection: $p.icon) { ForEach(Self.icons, id: \.self) { Image(systemName: $0).tag($0) } }.labelsHidden().frame(width: 62).accessibilityLabel(L("Icon"))
                            TextField("", text: $p.name, prompt: Text(L("Name"))).labelsHidden().accessibilityLabel(L("Name"))
                            Picker("", selection: $p.route) { Text(L("Direct")).tag(""); ForEach(exitNodes(p.route), id: \.self) { Text(verbatim: $0).tag($0) } }.labelsHidden().accessibilityLabel(L("Exit"))
                            Button { i.d.profiles.removeAll { $0.id == p.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).accessibilityLabel(L("Delete"))
                        }
                    }
                    Button(L("Add profile")) { i.d.profiles.append(VPNProfile(name: i.d.profiles.isEmpty ? L("Home") : "", icon: i.d.profiles.isEmpty ? "house.fill" : "network", route: i.d.direct == nil ? "" : exitNodes("").first ?? "")) }
                } header: { Text(L("Profiles")) }
                if m.networks.contains(where: { !$0.reach.hasPrefix("0.0.0.0/0") }) {
                    Section {
                        ForEach(m.networks.filter { !$0.reach.hasPrefix("0.0.0.0/0") }, id: \.id) { n in
                            Picker(selection: usage(n.id)) { Text(L("Never")).tag(0); Text(L("Always")).tag(1); Text(L("Only away from home")).tag(2) } label: { VStack(alignment: .leading) { Text(verbatim: n.id); Text(verbatim: n.reach).font(.caption).foregroundStyle(.secondary) } }
                        }
                    } header: { Text(L("Networks through the VPN")) }
                }
            }
            list(L("Shortcuts in the menu"), "https://", $i.d.links)
            list(L("Test connections"), "192.168.1.1", $i.d.tests)
        }.formStyle(.grouped).onAppear { m.loadNetworks() }
    }
    func exitNodes(_ now: String) -> [String] { let l = m.networks.filter { $0.reach.hasPrefix("0.0.0.0/0") }.map(\.id); return now.isEmpty || l.contains(now) ? l : l + [now] }
    func usage(_ n: String) -> Binding<Int> {
        Binding(get: { i.d.always.contains(n) ? 1 : i.d.homeRoutes.contains(n) ? 2 : 0 }, set: { v in
            var d = i.d; d.always.removeAll { $0 == n }; d.homeRoutes.removeAll { $0 == n }
            if v == 1 { d.always.append(n) } else if v == 2 { d.homeRoutes.append(n) }; i.d = d })
    }
    func list(_ t: String, _ vb: String, _ l: Binding<[QuickLink]>) -> some View {
        Section {
            ForEach(l) { $s in HStack {
                TextField("", text: $s.name, prompt: Text(L("Name"))).labelsHidden().accessibilityLabel(L("Name")); TextField("", text: $s.address, prompt: Text(verbatim: vb)).labelsHidden().accessibilityLabel(L("Address"))
                Button { l.wrappedValue.removeAll { $0.id == s.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).accessibilityLabel(L("Delete"))
            } }
            Button(L("Add")) { l.wrappedValue.append(QuickLink()) }
        } header: { Text(t) }
    }
}
struct PrivacyView: View {
    var body: some View {
        Form {
            Section(L("How AI PowerTools handles your data")) {
                punt("macbook", L("Everything is on this Mac"), L("No account, no server of ours, no analytics and no ads."))
                punt("key.fill", L("Keys in the Keychain"), L("They are never written to a file or to the log."))
                punt("hand.raised.fill", L("Asks first"), L("The assistant always asks before it adds, opens or switches anything."))
                punt("waveform", L("Speech stays here"), L("Dictation, memo transcription and text recognition happen on your Mac."))
            }
            Section(L("Internet traffic")) { Text(L("Only what you turn on: your chosen AI provider, your public IP address (Cloudflare), your own VPN, your encrypted backup, GitHub for the backup program and shared benchmark results, and tools you add yourself.")).foregroundStyle(.secondary) }
            Section { HStack { Button(L("Show my data in Finder")) { NSWorkspace.shared.open(URL(fileURLWithPath: AppSettings.map)) }; Button(L("Open log")) { NSWorkspace.shared.open(logURL) } } }
        }.formStyle(.grouped)
    }
    func punt(_ ic: String, _ t: String, _ u: String) -> some View { Label { VStack(alignment: .leading, spacing: 2) { Text(t); Text(u).font(.callout).foregroundStyle(.secondary) } } icon: { Image(systemName: ic) } }
}
struct WelcomeView: View {
    @ObservedObject var m: SettingsModel
    let done: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            Group { switch m.step { case 0: begin; case 1: Form { AIChoice(m: m, i: m.i) }.formStyle(.grouped); default: slot } }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if m.step > 0 { Button(L("Back")) { m.step -= 1 } }
                Spacer()
                Button(m.step == 0 ? L("Continue") : m.step == 1 ? (m.i.provider == nil ? L("Not now") : L("Continue")) : L("Get started")) { if m.step < 2 { m.step += 1 } else { done() } }.keyboardShortcut(.defaultAction).controlSize(.large)
            }.padding(20)
        }.frame(width: 560, height: 600)
    }
    var begin: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            Text(L("Welcome to AI PowerTools")).font(.largeTitle.bold()).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 16) {
                punt(.chat, L("An assistant that is yours"), L("With Apple Intelligence or another model on your Mac, or your own API key for ChatGPT, Claude, Gemini or Grok."))
                punt(.tasks, L("Calendar, tasks, sticky notes and voice memos"), L("Always one click away, at the edge of your screen."))
                punt(.system, L("Your Mac at a glance"), L("Usage, network, firewall and clean-up."))
                punt(.tools, L("No account needed"), L("Your data stays on your Mac unless you choose otherwise."))
            }.padding(.horizontal, 50)
        }.padding(.top, 34)
    }
    var slot: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 60)).foregroundStyle(.green).accessibilityHidden(true)
            Text(L("Ready to go")).font(.largeTitle.bold())
            Text(L("Click the icon in the menu bar, or hold the pointer against the right edge of your screen.")).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 60)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) { ForEach([("⌃⌥C", "Chat"), ("⌃⌥T", L("Tasks")), ("⌃⌥N", L("New sticky note")), ("⌃⌥M", L("Record memo"))], id: \.0) { k, u in GridRow { Text(verbatim: k).font(.body.monospaced().weight(.semibold)); Text(u) } } }
            Toggle(L("Open at login"), isOn: Binding(get: { m.login }, set: { m.setLogin($0) })).toggleStyle(.switch).padding(.top, 10)
        }.padding(.top, 50)
    }
    func punt(_ o: Feature, _ t: String, _ u: String) -> some View {
        HStack(alignment: .top, spacing: 14) { Image(systemName: o.icon).font(.system(size: 22)).foregroundStyle(o.color).frame(width: 34).accessibilityHidden(true); VStack(alignment: .leading, spacing: 2) { Text(t).font(.headline); Text(u).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) } }
    }
}
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow(), size = NSSize(width: 620, height: 580), smallest = NSSize(width: 480, height: 360)
    let model = SettingsModel()
    private var window: NSWindow?, welcomeWindow: NSWindow?
    func present(_ tab: Int = 0) {
        let m = model; m.login = SMAppService.mainApp.status == .enabled
        if window == nil {
            let t = NSTabViewController(); t.tabStyle = .toolbar
            for (n, ic, v) in [(L("General"), "gearshape", AnyView(GeneralView(m: m, i: m.i))), ("AI", "sparkles", AnyView(AIView(m: m))), (L("Network"), "network", AnyView(NetworkView(m: m, i: m.i))), ("Privacy", "hand.raised", AnyView(PrivacyView()))] {
                let c = NSHostingController(rootView: v.frame(maxWidth: .infinity, maxHeight: .infinity)); c.title = n; c.sizingOptions = []; c.preferredContentSize = Self.size
                let i = NSTabViewItem(viewController: c); i.label = n; i.image = NSImage(systemSymbolName: ic, accessibilityDescription: n); t.addTabViewItem(i)
            }
            let w = NSWindow(contentViewController: t); w.styleMask = [.titled, .closable, .miniaturizable, .resizable]; w.toolbarStyle = .preference; w.isReleasedWhenClosed = false; w.contentMinSize = Self.smallest; w.setContentSize(Self.size); w.center(); w.delegate = self; w.setFrameAutosaveName("settings"); window = w; keepSize()
        }
        (window?.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = tab
        NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
    }
    /// Each tab asks for its own size when you switch; give them all the size the user chose.
    private func keepSize() { if let w = window, let t = w.contentViewController as? NSTabViewController { for i in t.tabViewItems { i.viewController?.preferredContentSize = w.contentLayoutRect.size } } }
    func windowDidResize(_ n: Notification) { if (n.object as? NSWindow) === window { keepSize() } }
    func welcome() {
        model.step = 0
        if model.i.d.ai.isEmpty, AppleAI.mode == .done { model.i.d.ai = "apple" }      // works right away, free and on this Mac
        if welcomeWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: WelcomeView(m: model) { [weak self] in self?.welcomeWindow?.close() }))
            w.styleMask = [.titled, .closable, .fullSizeContentView]; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.title = L("Welcome"); w.isReleasedWhenClosed = false; w.delegate = self; w.center(); welcomeWindow = w
        }
        NSApp.activate(ignoringOtherApps: true); welcomeWindow?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) { if (n.object as? NSWindow) === welcomeWindow { model.i.d.done = true } }
}
func settingsTest() -> [(String, Bool)] {
    let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString), f = dir.appendingPathComponent("Settings.json"); try? fm.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? fm.removeItem(at: dir) }
    try? Data(#"{"ai":"openai","bots":["#.utf8).write(to: f); let broken = AppSettings.load(f), kept = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    let safe = broken == SettingsData() && kept.count == 1 && kept[0].lastPathComponent.contains("unreadable") && (try? String(contentsOf: kept[0], encoding: .utf8))?.contains("openai") == true
    let i = AppSettings.read(Data(#"{"ai":"openai","profiles":[{"id":"a","name":"A","short":"","icon":"x","route":""}],"unknown":1}"#.utf8))
    return [("settings: unreadable file is kept, not overwritten", safe), ("settings: older file stays readable", i?.ai == "openai" && i?.direct?.id == "a" && i?.publicIP == false), ("settings: bots of an older version are kept", AppSettings.read(Data(#"{"bots":[{"id":"b","name":"B","icon":"x","task":"t","start":"","allowed":["notes"]}]}"#.utf8))?.bots.first?.allowed == ["notes"]), ("settings: broken file does not crash", AppSettings.read(Data("{".utf8)) == nil),
            ("settings: missing parts inside a part", AppSettings.read(Data(#"{"backup":{"url":"http://x"}}"#.utf8))?.backup.folders.count == 2), ("settings: no secret in the file", !String(decoding: (try? JSONEncoder().encode(SettingsData())) ?? Data(), as: UTF8.self).lowercased().contains("secret"))]
}
