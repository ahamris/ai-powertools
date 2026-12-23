import AppKit
import SwiftUI
import UniformTypeIdentifiers

// What the assistant knows. The engine keeps it in a database on this Mac; this window shows and changes it.
struct MemoryItem: Identifiable, Equatable {
    let id: Int; var kind = "fact", text = "", source = "", isPrivate = false, pinned = false, pending = false
    init?(_ j: [String: Any]) { guard let i = j["id"] as? Int else { return nil }; id = i; kind = j["kind"] as? String ?? "fact"; text = j["text"] as? String ?? ""; source = j["source"] as? String ?? ""; isPrivate = j["private"] as? Bool ?? false; pinned = j["pinned"] as? Bool ?? false; pending = j["pending"] as? Bool ?? false }
    static var kinds: [(id: String, name: String)] { [("fact", L("Fact")), ("preference", L("Preference")), ("howto", L("How to")), ("decision", L("Decision"))] }
    var from: String { switch source { case "user": L("added by you"); case "chat": L("from a conversation"); case "import": L("from a knowledge file"); default: L("from \(source)") } }
}
final class MemoryModel: ObservableObject {
    static let shared = MemoryModel()
    @Published var items: [MemoryItem] = []
    @Published var search = "" { didSet { if search != oldValue { refresh() } } }
    @Published var text = ""
    @Published var kind = "fact"
    @Published var editing: Int?
    @Published var draft = ""
    @Published var notice = ""
    @Published var sharing = false
    var send: ([String: Any]) -> Void = { _ in }
    private static var flag: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["AIPT_DATA"] ?? AppSettings.map + "/Assistant").appendingPathComponent("share-memory") }
    init() { sharing = FileManager.default.fileExists(atPath: Self.flag.path) }
    static func show() { shared.notice = ""; shared.refresh(); ToolWindow.show("memory", L("Memory"), NSSize(width: 620, height: 640), MemoryView(m: .shared)) }
    func operate(_ op: String, _ v: [String: Any] = [:]) { notice = ""; send(v.merging(["t": "mem", "op": op, "q": search]) { $1 }) }
    func refresh() { send(["t": "mem", "op": "list", "q": search]) }
    func update(_ i: MemoryItem) { operate("update", ["id": i.id, "text": i.text, "kind": i.kind, "private": i.isPrivate, "pinned": i.pinned]) }
    func add() { let t = text.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }; operate("add", ["text": t, "kind": kind]); text = "" }
    func receive(_ j: [String: Any]) {
        if let l = j["items"] as? [[String: Any]] { items = l.compactMap(MemoryItem.init) }
        if j["t"] as? String == "mem_export", let t = j["text"] as? String { save(t, j["count"] as? Int ?? 0) }
    }
    var waiting: [MemoryItem] { items.filter(\.pending) }
    func setSharing(_ on: Bool) {
        if on {
            let a = NSAlert(); a.messageText = L("Share your memory with other AI tools?")
            a.informativeText = L("AI tools that you connect on this Mac can then search your memory. What they find goes to the provider of that tool, for example Anthropic for Claude Code. Items marked Private are never shared, and what a tool wants to add waits for your approval.")
            a.addButton(withTitle: L("Share")); a.addButton(withTitle: L("Cancel")); NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { objectWillChange.send(); return }
            try? FileManager.default.createDirectory(at: Self.flag.deletingLastPathComponent(), withIntermediateDirectories: true); try? Data().write(to: Self.flag)
        } else { try? FileManager.default.removeItem(at: Self.flag) }
        sharing = FileManager.default.fileExists(atPath: Self.flag.path)
    }
    static var command: String { "claude mcp add --scope user ai-powertools-memory -- \"\(chatPath)\" --mcp" }
    static var json: String { let d = try? JSONSerialization.data(withJSONObject: ["mcpServers": ["ai-powertools-memory": ["command": chatPath, "args": ["--mcp"]]]], options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]); return String(decoding: d ?? Data(), as: UTF8.self) }
    private func save(_ t: String, _ n: Int) {
        let p = NSSavePanel(); p.nameFieldStringValue = "knowledge.json"; p.allowedContentTypes = [.json]; p.message = L("\(n) items. Private items are left out. Check the file before you give it to someone.")
        if p.runModal() == .OK, let u = p.url { do { try Data(t.utf8).write(to: u); notice = L("Saved.") } catch { notice = error.localizedDescription } }
    }
    func load() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.json]; p.message = L("Choose a knowledge file. Everything in it waits for your approval.")
        if p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u), d.count < 5_000_000 { operate("import", ["text": String(decoding: d, as: UTF8.self)]) }
    }
}
struct MemoryView: View {
    @ObservedObject var m: MemoryModel
    var body: some View {
        Form {
            if !m.waiting.isEmpty {
                Section {
                    ForEach(m.waiting) { i in
                        HStack { VStack(alignment: .leading, spacing: 2) { Text(verbatim: i.text).textSelection(.enabled); Text(i.from).font(.caption).foregroundStyle(.secondary) }; Spacer(); Button(L("Reject")) { m.operate("erase", ["id": i.id]) }; Button(L("Approve")) { m.operate("approve", ["id": i.id]) }.buttonStyle(.borderedProminent) }
                    }
                } header: { Text(L("Waiting for your approval")) } footer: { Text(L("Not used until you approve it.")).foregroundStyle(.secondary) }
            }
            Section {
                HStack { TextField("", text: $m.text, prompt: Text(L("Something your assistant should remember"))).labelsHidden().onSubmit { m.add() }.accessibilityLabel(L("Something your assistant should remember")); Picker("", selection: $m.kind) { ForEach(MemoryItem.kinds, id: \.id) { Text($0.name).tag($0.id) } }.labelsHidden().fixedSize().accessibilityLabel(L("Kind")); Button(L("Add")) { m.add() }.disabled(m.text.trimmingCharacters(in: .whitespaces).isEmpty) }
                TextField("", text: $m.search, prompt: Text(L("Search memory"))).labelsHidden().accessibilityLabel(L("Search memory"))
                if m.items.allSatisfy(\.pending) { Text(m.search.isEmpty ? L("Nothing remembered yet. Tell your assistant something, or add it here.") : L("Nothing found")).foregroundStyle(.secondary) }
                ForEach(m.items.filter { !$0.pending }) { row($0) }
            } footer: { Text(m.notice.isEmpty ? L("Pinned items go along with every question; other items only when they fit the question.") : m.notice).foregroundStyle(.secondary) }
            Section {
                Toggle(L("Other AI tools on this Mac may use this memory"), isOn: Binding(get: { m.sharing }, set: { m.setSharing($0) }))
                if m.sharing { LabeledContent("Claude Code") { Button(L("Copy command")) { copyText(MemoryModel.command); m.notice = L("Copied. Paste it in Terminal.") } }; LabeledContent(L("Other tools (MCP)")) { Button(L("Copy settings")) { copyText(MemoryModel.json); m.notice = L("Copied. Paste it in the MCP settings of your tool.") } } }
                LabeledContent(L("Knowledge file")) { HStack { Button(L("Import…")) { m.load() }; Button(L("Export…")) { m.operate("export") } } }
            } header: { Text(L("Share knowledge")) } footer: { Text(L("Private items are never shared or exported. Do not store passwords here.")).foregroundStyle(.secondary) }
        }.formStyle(.grouped).frame(minWidth: 480, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
    }
    @ViewBuilder func row(_ i: MemoryItem) -> some View {
        if m.editing == i.id {
            HStack { TextField("", text: $m.draft, axis: .vertical).labelsHidden().onSubmit { store(i) }.accessibilityLabel(L("Edit")); Button(L("Cancel")) { m.editing = nil }; Button(L("Save")) { store(i) }.buttonStyle(.borderedProminent) }
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: i.text).textSelection(.enabled)
                    HStack(spacing: 6) { Text(MemoryItem.kinds.first { $0.id == i.kind }?.name ?? ""); Text(verbatim: "·"); Text(i.from); if i.isPrivate { Label(L("Private"), systemImage: "lock.fill") } }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { var n = i; n.pinned.toggle(); m.update(n) } label: { Image(systemName: i.pinned ? "pin.fill" : "pin") }.buttonStyle(.borderless).help(L("Always send along")).accessibilityLabel(L("Always send along"))
                Menu {
                    Button(L("Edit")) { m.draft = i.text; m.editing = i.id }
                    Picker(L("Kind"), selection: Binding(get: { i.kind }, set: { var n = i; n.kind = $0; m.update(n) })) { ForEach(MemoryItem.kinds, id: \.id) { Text($0.name).tag($0.id) } }
                    Toggle(L("Private"), isOn: Binding(get: { i.isPrivate }, set: { var n = i; n.isPrivate = $0; m.update(n) }))
                    Divider(); Button(L("Delete"), role: .destructive) { m.operate("erase", ["id": i.id]) }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("More"))
            }
        }
    }
    func store(_ i: MemoryItem) { var n = i; n.text = m.draft; m.update(n); m.editing = nil }
}
