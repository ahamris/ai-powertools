import AppKit
import SwiftUI

// Cleaner with a fixed list. Only things that are created again by themselves; never projects, documents or AI models.
struct CleanItem: Identifiable {
    enum Kind { case contents, oldLogs, oldInstallers }
    let id: String, title: String, note: String, roots: [String], kind: Kind, on: Bool
    var needsClosed: String? = nil
}
let cleanItems: [CleanItem] = [
    .init(id: "chrome", title: L("Chrome cache"), note: L("Websites load a little slower the first time. You stay signed in."), roots: ["Library/Caches/Google/Chrome"], kind: .contents, on: true, needsClosed: "com.google.Chrome"),
    .init(id: "npm", title: L("npm cache"), note: L("Packages are downloaded again when needed."), roots: [".npm/_cacache"], kind: .contents, on: true),
    .init(id: "dev", title: "Composer, Homebrew, pip, Yarn, Go", note: L("Download caches of developer tools."), roots: ["Library/Caches/composer", ".composer/cache", "Library/Caches/Homebrew", "Library/Caches/pip", "Library/Caches/Yarn", "Library/Caches/go-build", "Library/Caches/node-gyp"], kind: .contents, on: true),
    .init(id: "logs", title: L("Log files older than 30 days"), note: L("Old app logs only."), roots: ["Library/Logs"], kind: .oldLogs, on: true),
    .init(id: "npx", title: L("npx programs"), note: L("Downloaded again on next use. Anything running now is kept."), roots: [".npm/_npx"], kind: .contents, on: false),
    .init(id: "uv", title: L("uv cache (Python)"), note: L("Downloaded again when needed. Anything running now is kept."), roots: [".cache/uv"], kind: .contents, on: false),
    .init(id: "gradle", title: L("Gradle cache (Android/Java)"), note: L("The next build takes longer."), roots: [".gradle/caches"], kind: .contents, on: false),
    .init(id: "xcode", title: L("Xcode build files"), note: L("Xcode rebuilds your projects."), roots: ["Library/Developer/Xcode/DerivedData"], kind: .contents, on: false),
    .init(id: "dmg", title: L("Old installers in Downloads"), note: L(".dmg and .pkg older than 30 days. Moved to the Trash."), roots: ["Downloads"], kind: .oldInstallers, on: false),
]

struct Cleaner {
    var home = FileManager.default.homeDirectoryForCurrentUser
    var processes: () -> String = { run("/bin/ps", ["-axo", "command="]).out }
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    // A main folder only counts when it really is inside the home folder (not through a symlink).
    func root(_ r: String) -> URL? {
        let u = home.appendingPathComponent(r), real = u.resolvingSymlinksInPath().path
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), dir.boolValue,
              real == home.resolvingSymlinksInPath().appendingPathComponent(r).path else { return nil }
        return u
    }
    func targets(_ i: CleanItem) -> [URL] {
        let fm = FileManager.default, old = Date().addingTimeInterval(-30 * 86400), keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        func isOld(_ u: URL) -> Bool {
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return false }
            return v.isRegularFile == true && (v.contentModificationDate ?? Date()) < old
        }
        switch i.kind {
        case .contents:
            let ps = processes()
            // Compare the fixed part of the path: the same file can show up through /var or /private/var.
            return i.roots.flatMap { r in
                (root(r).flatMap { try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []).filter { !ps.contains("/\(r)/\($0.lastPathComponent)") }
            }
        case .oldLogs:
            return i.roots.compactMap(root).flatMap { r in (fm.enumerator(at: r, includingPropertiesForKeys: keys)?.compactMap { $0 as? URL } ?? []).filter(isOld) }
        case .oldInstallers:
            return i.roots.compactMap(root).flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: keys)) ?? [] }.filter { ["dmg", "pkg"].contains($0.pathExtension.lowercased()) && isOld($0) }
        }
    }
    func size(_ urls: [URL]) -> Double {
        var kb = 0.0
        for s in stride(from: 0, to: urls.count, by: 200) {
            let o = run("/usr/bin/du", ["-sk"] + urls[s..<min(s + 200, urls.count)].map(\.path)).out
            kb += o.split(separator: "\n").reduce(0) { $0 + (Double($1.split(separator: "\t").first ?? "") ?? 0) }
        }
        return kb * 1024
    }
    func blocked(_ i: CleanItem) -> Bool { i.needsClosed.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } ?? false }
    // Builds the list again right before deleting; returns the bytes freed and the number of failed items.
    func clean(_ i: CleanItem) -> (freed: Double, failed: Int) {
        guard !blocked(i) else { return (0, 0) }
        let t = targets(i), before = size(t); var failed = 0
        for u in t { do { i.kind == .oldInstallers ? try trash(u) : try FileManager.default.removeItem(at: u) } catch { failed += 1 } }
        return (before - size(t.filter { FileManager.default.fileExists(atPath: $0.path) }), failed)
    }
}

func bytes(_ b: Double) -> String { b >= 1e9 ? String(format: "%.1f GB", b / 1e9) : String(format: "%.0f MB", b / 1e6) }

final class CleanModel: ObservableObject {
    @Published var sizes: [String: Double] = [:]
    @Published var on = Set(cleanItems.filter(\.on).map(\.id))
    @Published var blocked: Set<String> = []
    @Published var busy = false
    @Published var result = ""
    let c = Cleaner()
    var chosen: [CleanItem] { cleanItems.filter { on.contains($0.id) && !blocked.contains($0.id) && (sizes[$0.id] ?? 0) > 0 } }
    var total: Double { chosen.reduce(0) { $0 + (sizes[$1.id] ?? 0) } }
    func scan() {
        sizes = [:]; blocked = Set(cleanItems.filter(c.blocked).map(\.id))
        for i in cleanItems { DispatchQueue.global(qos: .utility).async { let s = self.c.size(self.c.targets(i)); DispatchQueue.main.async { self.sizes[i.id] = s } } }
    }
    func clean() {
        let items = chosen; guard !busy, !items.isEmpty else { return }
        let a = NSAlert(); a.messageText = L("Clean up \(bytes(total))?")
        a.informativeText = items.map { "• \($0.title)" }.joined(separator: "\n") + L("\n\nCaches and logs are deleted permanently. Installers are moved to the Trash.")
        a.addButton(withTitle: L("Clean up")); a.addButton(withTitle: L("Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        busy = true; result = ""
        DispatchQueue.global(qos: .utility).async {
            var freed = 0.0, failed = 0
            for i in items { let r = self.c.clean(i); freed += r.freed; failed += r.failed; logLine("cleanup \(i.id): \(bytes(r.freed)), failed \(r.failed)") }
            DispatchQueue.main.async {
                self.busy = false; self.scan()
                self.result = L("\(bytes(freed)) cleaned up") + (failed > 0 ? L(", \(failed) items were in use or not accessible") : "")
            }
        }
    }
}
struct CleanView: View {
    @ObservedObject var m: CleanModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("What do you want to clean up?")).font(.title3.weight(.semibold))
            List(cleanItems) { i in
                let s = m.sizes[i.id], off = m.blocked.contains(i.id) || s == 0
                HStack(alignment: .top) {
                    Toggle(isOn: Binding(get: { m.on.contains(i.id) && !off }, set: { if $0 { m.on.insert(i.id) } else { m.on.remove(i.id) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(i.title)
                            Text(m.blocked.contains(i.id) ? L("Quit Chrome first to clean this cache.") : i.note).font(.caption).foregroundStyle(.secondary)
                        }
                    }.toggleStyle(.checkbox).disabled(off || m.busy)
                    Spacer(); Text(s.map { $0 == 0 ? L("empty") : bytes($0) } ?? L("measuring…")).monospacedDigit().foregroundStyle(.secondary)
                }.padding(.vertical, 2)
            }
            HStack {
                Text(m.busy ? L("Cleaning up…") : m.result).foregroundStyle(.secondary); Spacer()
                Button(L("Measure again")) { m.scan() }.disabled(m.busy)
                Button(L("Clean up \(bytes(m.total))")) { m.clean() }.keyboardShortcut(.defaultAction).disabled(m.busy || m.total == 0)
            }
        }.padding(16).frame(minWidth: 540, minHeight: 500)
    }
}
final class CleanWindow {
    static let shared = CleanWindow()
    private var window: NSWindow?, model = CleanModel()
    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: CleanView(m: model)))
            w.title = L("Clean up"); w.styleMask = [.titled, .closable, .resizable]; w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 580, height: 560)); w.center(); window = w
        }
        if !model.busy { model.result = ""; model.scan() }
        NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
    }
}

// Test in a throwaway folder: what should go goes, and nothing else.
func cleanerTest() -> [(String, Bool)] {
    let fm = FileManager.default, h = fm.temporaryDirectory.appendingPathComponent("aipt-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: h) }
    func put(_ p: String, old: Bool = false) {
        let u = h.appendingPathComponent(p); try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: u.path, contents: Data(count: 9000))
        if old { try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-40 * 86400)], ofItemAtPath: u.path) }
    }
    func has(_ p: String) -> Bool { fm.fileExists(atPath: h.appendingPathComponent(p).path) }
    put(".npm/_cacache/a/b"); put(".npm/other"); put(".npm/_npx/running/x"); put(".npm/_npx/gone/x"); put(".cache/huggingface/model"); put("Documents/letter.txt", old: true)
    put("Library/Logs/x/old.log", old: true); put("Library/Logs/x/new.log"); put("Downloads/old.dmg", old: true); put("Downloads/old.pdf", old: true); put("Downloads/new.dmg"); put("real/keep")
    try? fm.createDirectory(at: h.appendingPathComponent(".gradle"), withIntermediateDirectories: true)
    try? fm.createSymbolicLink(at: h.appendingPathComponent(".gradle/caches"), withDestinationURL: h.appendingPathComponent("real"))
    var trashed: [String] = []
    let c = Cleaner(home: h, processes: { "node " + h.appendingPathComponent(".npm/_npx/running").path + "/x" }, trash: { trashed.append($0.lastPathComponent) })
    let r = cleanItems.filter { $0.needsClosed == nil }.map(c.clean)
    return [("clean-up: caches and old logs gone", !has(".npm/_cacache/a") && !has(".npm/_npx/gone") && !has("Library/Logs/x/old.log") && r.contains { $0.freed > 0 }),
            ("clean-up: everything else stays", ["Documents/letter.txt", ".cache/huggingface/model", ".npm/other", "Library/Logs/x/new.log", "Downloads/old.pdf", "Downloads/new.dmg"].allSatisfy(has)),
            ("clean-up: running program stays", has(".npm/_npx/running/x")), ("clean-up: follows no symlinks", has("real/keep")),
            ("clean-up: installer to trash", trashed == ["old.dmg"])]
}
