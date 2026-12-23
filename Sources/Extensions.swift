import AppKit
import SwiftUI

// Tools made by the user or the community: a folder with a tool.json and a program, or an MCP server. See docs/TOOLS.md.
struct Extension: Identifiable {
    let id: String, hash: String, name: String, about: String, author: String, version: String, error: String, functions: [String], access: [String: Any], server: Bool
    init(_ j: [String: Any]) {
        let m = j["manifest"] as? [String: Any] ?? [:]; id = j["id"] as? String ?? ""; hash = j["hash"] as? String ?? ""; error = j["error"] as? String ?? ""; name = m["name"] as? String ?? id
        about = m["description"] as? String ?? ""; author = m["author"] as? String ?? ""; version = m["version"] as? String ?? ""; functions = j["tools"] as? [String] ?? []; access = m["access"] as? [String: Any] ?? [:]; server = m["mcp"] != nil
    }
    private func list(_ k: String) -> [String] { access[k] as? [String] ?? [] }
    private func on(_ k: String) -> Bool { access[k] as? Bool == true }
    /// In plain words; the engine enforces exactly this.
    var may: [String] {
        if on("full") { return [L("Everything you can do yourself on this Mac, including reading and deleting files")] }
        return (on("network") ? [L("Use the internet, and send what it is given")] : []) + (list("read").isEmpty ? [] : [L("Read: \(list("read").joined(separator: ", "))")]) + (list("write").isEmpty ? [] : [L("Read, change and delete: \(list("write").joined(separator: ", "))")])
    }
    var risky: Bool { on("full") }
}
final class ExtensionModel: ObservableObject {
    static let shared = ExtensionModel()
    @Published var items: [Extension] = []
    @Published var notice = ""
    @Published var serverName = ""
    @Published var serverCommand = ""
    @Published var serverFull = false
    let i = AppSettings.shared
    var send: ([String: Any]) -> Void = { _ in }
    static var folder: URL { ProcessInfo.processInfo.environment["AIPT_DATA"].map { URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("Tools") } ?? URL(fileURLWithPath: AppSettings.map + "/Tools") }
    static func show() { shared.notice = ""; shared.refresh(); ToolWindow.show("extensions", L("Your own tools"), NSSize(width: 620, height: 640), ExtensionsView(m: .shared)) }
    func refresh() { send(["t": "ext"]) }
    func receive(_ j: [String: Any]) {
        items = (j["items"] as? [[String: Any]] ?? []).map(Extension.init)
        for (k, _) in i.d.extensions where !items.contains(where: { $0.id == k }) { i.d.extensions[k] = nil }
    }
    func on(_ x: Extension) -> Bool { !x.hash.isEmpty && i.d.extensions[x.id] == x.hash }
    func assign(_ x: Extension, _ on: Bool) {
        guard on else { i.d.extensions[x.id] = nil; return }
        let a = NSAlert(); a.messageText = L("Turn on \(x.name)?"); a.alertStyle = x.risky ? .critical : .informational
        a.informativeText = (x.author.isEmpty ? "" : L("Made by \(x.author), according to the tool itself.") + "\n\n") + L("This tool may:") + "\n" + (x.may.isEmpty ? L("• Only work with what the assistant gives it. No files, no internet.") : x.may.map { "• " + $0 }.joined(separator: "\n")) + "\n\n" + L("Only turn on tools from someone you trust. If a file of this tool changes, it turns off by itself.")
        a.addButton(withTitle: L("Turn On")); a.addButton(withTitle: L("Cancel")); a.window.level = .modalPanel; NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { i.d.extensions[x.id] = x.hash }; objectWillChange.send()
    }
    /// Copies a tool folder. Returns a message when that does not work.
    static func install(_ from: URL, into folder: URL) -> String? {
        guard let d = try? Data(contentsOf: from.appendingPathComponent("tool.json")), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let id = j["id"] as? String, id.range(of: #"^[a-z0-9_\-]{1,32}$"#, options: .regularExpression) != nil else { return L("There is no valid tool.json in this folder.") }
        let to = folder.appendingPathComponent(id), fm = FileManager.default
        if fm.fileExists(atPath: to.path) { return L("\(id) is already there. Remove it first.") }
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true); try fm.copyItem(at: from, to: to); try? fm.removeItem(at: to.appendingPathComponent(".git")); return nil } catch { return error.localizedDescription }
    }
    func choose() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.message = L("Choose the folder of a tool (with a tool.json in it)"); p.prompt = L("Install")
        if p.runModal() == .OK, let u = p.url { notice = Self.install(u, into: Self.folder) ?? L("Installed. Turn it on to use it."); refresh() }
    }
    func example() {
        let u = Bundle.main.resourceURL.map { $0.appendingPathComponent("examples/text-count") }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/examples/text-count")
        notice = Self.install(u, into: Self.folder) ?? L("Installed. Open the folder to see how it works."); refresh()
    }
    /// Words the way a terminal splits them, with quotes; nothing is executed by a shell.
    static func words(_ s: String) -> [String] {
        var out: [String] = [], w = "", quote: Character?, any = false
        for c in s { if let q = quote { if c == q { quote = nil } else { w.append(c) } } else if c == "\"" || c == "'" { quote = c; any = true } else if c.isWhitespace { if any || !w.isEmpty { out.append(w) }; w = ""; any = false } else { w.append(c) } }
        if any || !w.isEmpty { out.append(w) }; return out
    }
    static func manifest(_ name: String, _ command: String, full: Bool) -> [String: Any]? {
        let id = String(name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }.prefix(32)).trimmingCharacters(in: CharacterSet(charactersIn: "-")), w = words(command)
        return id.isEmpty || w.isEmpty ? nil : ["id": id, "name": name, "mcp": w, "access": full ? ["full": true] : ["network": true]]
    }
    func addServer() {
        guard let m = Self.manifest(serverName, serverCommand, full: serverFull), let id = m["id"] as? String else { notice = L("Fill in a name and a command."); return }
        let d = Self.folder.appendingPathComponent(id)
        guard !FileManager.default.fileExists(atPath: d.path) else { notice = L("\(id) is already there. Remove it first."); return }
        do { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); try JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: d.appendingPathComponent("tool.json")); serverName = ""; serverCommand = ""; serverFull = false; notice = L("Added. Turn it on to use it."); refresh() } catch { notice = error.localizedDescription }
    }
    func remove(_ x: Extension) { i.d.extensions[x.id] = nil; do { try FileManager.default.trashItem(at: Self.folder.appendingPathComponent(x.id), resultingItemURL: nil); notice = L("\(x.name) is in the Trash.") } catch { notice = error.localizedDescription }; refresh() }
}
struct ExtensionsView: View {
    @ObservedObject var m: ExtensionModel
    @ObservedObject var i = AppSettings.shared
    var body: some View {
        Form {
            Section {
                if m.items.isEmpty { Text(L("No tools of your own yet. Add the example to see how it works.")).foregroundStyle(.secondary) }
                ForEach(m.items) { row($0) }
                HStack { Button(L("Install from Folder…")) { m.choose() }; Button(L("Add Example")) { m.example() }; Button(L("Open Folder")) { try? FileManager.default.createDirectory(at: ExtensionModel.folder, withIntermediateDirectories: true); NSWorkspace.shared.open(ExtensionModel.folder) }; Spacer(); Button { m.refresh() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel(L("Refresh")) }
            } header: { Text(L("Tools for your assistant")) } footer: { Text(m.notice.isEmpty ? L("A tool runs fenced in: it only gets the access listed here. Tools that use the internet or change files ask permission first.") : m.notice).foregroundStyle(.secondary) }
            Section {
                TextField(L("Name"), text: $m.serverName, prompt: Text(verbatim: "Weather"))
                TextField(L("Command"), text: $m.serverCommand, prompt: Text(verbatim: "npx -y @example/weather-mcp"))
                Toggle(L("Needs access to all my files"), isOn: $m.serverFull)
                HStack { Spacer(); Button(L("Add")) { m.addServer() }.disabled(m.serverName.isEmpty || m.serverCommand.isEmpty) }
            } header: { Text(L("Add an MCP server")) } footer: { Text(L("Works with existing MCP servers that run on this Mac. It starts when your assistant first needs it.")).foregroundStyle(.secondary) }
            Section { LabeledContent(L("Make your own tool")) { HStack { Link(L("How it works"), destination: URL(string: "https://github.com/\(Bench.repo)/blob/main/docs/TOOLS.md")!); Link(L("Find tools"), destination: URL(string: "https://github.com/topics/aipt-tool")!) } } } footer: { Text(L("Tools you find online are made by others and are not checked by us.")).foregroundStyle(.secondary) }
        }.formStyle(.grouped).frame(minWidth: 480, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
    }
    func row(_ x: Extension) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: x.server ? "point.3.connected.trianglepath.dotted" : "puzzlepiece.extension.fill").foregroundStyle(Feature.tools.color).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) { Text(verbatim: x.name).fontWeight(.medium); if !x.version.isEmpty { Text(verbatim: x.version).foregroundStyle(.secondary) } }
                if !x.about.isEmpty { Text(verbatim: x.about).foregroundStyle(.secondary) }
                if !x.error.isEmpty { Label { Text(verbatim: x.error) } icon: { Image(systemName: "exclamationmark.triangle.fill") }.foregroundStyle(.orange) }
                else {
                    if i.d.extensions[x.id] != nil, !m.on(x) { Label(L("Changed since you turned it on. Turn it on again if you trust the change."), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Text(x.may.isEmpty ? L("No files, no internet") : x.may.joined(separator: " · ")).font(.caption).foregroundStyle(x.risky ? Color.orange : .secondary)
                }
            }
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(get: { m.on(x) }, set: { m.assign(x, $0) })).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!x.error.isEmpty).accessibilityLabel(x.name)
            Menu { Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([ExtensionModel.folder.appendingPathComponent(x.id).appendingPathComponent("tool.json")]) }; Button(L("Move to Trash")) { m.remove(x) } } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("More"))
        }.padding(.vertical, 2)
    }
}
func extensionTest() -> [(String, Bool)] {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), from = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/examples/text-count"), m = ExtensionModel.manifest("My Wéather!", "npx -y \"a b\" ''", full: false)
    defer { try? FileManager.default.removeItem(at: d) }
    let net = Extension(["id": "x", "manifest": ["access": ["network": true, "write": ["~/a"]]]]), full = Extension(["id": "x", "manifest": ["access": ["full": true]]])
    return [("tools: example installs once", ExtensionModel.install(from, into: d) == nil && ExtensionModel.install(from, into: d) != nil), ("tools: a folder without tool.json is refused", ExtensionModel.install(d, into: d) != nil),
            ("tools: server command keeps its words", m?["id"] as? String == "my-w-ather" && m?["mcp"] as? [String] == ["npx", "-y", "a b", ""]), ("tools: access in plain words", net.may.count == 2 && full.risky && Extension(["id": "x"]).may.isEmpty)]
}
