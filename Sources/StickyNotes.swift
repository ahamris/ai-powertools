import AppKit
import SwiftUI

let notesFolder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AIPT_NOTES"] ?? (AppSettings.shared.d.notes.isEmpty ? NSHomeDirectory() + "/Documents/AI PowerTools" : AppSettings.shared.d.notes))
struct StickyPlacement: Codable, Equatable { var color = 0, open = false, x = 0.0, y = 0.0, b = 260.0, h = 240.0 }

/// Every sticky note is a Markdown file in the notes folder, so the assistant can find it too. Colour and position are in the preferences.
final class StickyNote: ObservableObject, Identifiable {
    let id: String
    @Published var text: String { didSet { if text != oldValue { modified() } } }
    @Published var mode: StickyPlacement { didSet { if mode != oldValue { savePlacement() } } }
    var modified: () -> Void = {}, savePlacement: () -> Void = {}
    var onDisk: String, date: Date
    init(_ i: String, _ t: String, _ s: StickyPlacement, _ d: Date, new: Bool = false) { id = i; text = t; mode = s; date = d; onDisk = new ? "" : t }
    var title: String { text.split(separator: "\n").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) } ?? L("Empty sticky note") }
}
final class StickyNotes: ObservableObject {
    @Published var list: [StickyNote] = []
    @Published var problem: String?
    let map: URL, preferred: UserDefaults
    private var wait: [String: DispatchWorkItem] = [:], windows: [String: StickyWindow] = [:]
    static let colors: [(String, Color)] = [(L("Yellow"), Color(red: 1, green: 0.90, blue: 0.52)), (L("Pink"), Color(red: 1, green: 0.76, blue: 0.82)), (L("Blue"), Color(red: 0.72, green: 0.87, blue: 1)), (L("Green"), Color(red: 0.78, green: 0.93, blue: 0.70)), (L("Purple"), Color(red: 0.86, green: 0.80, blue: 1))]
    init(map: URL = notesFolder.appendingPathComponent(L("Sticky notes")), preferred: UserDefaults = .standard) { self.map = map; self.preferred = preferred }

    private func placements() -> [String: StickyPlacement] { preferred.data(forKey: "stickies").flatMap { try? JSONDecoder().decode([String: StickyPlacement].self, from: $0) } ?? [:] }
    private func setMode(_ id: String, _ s: StickyPlacement?) { var a = placements(); a[id] = s; preferred.set(try? JSONEncoder().encode(a), forKey: "stickies") }
    /// At launch, only read when sticky notes were open; otherwise macOS would ask for access to Documents for nothing.
    func restore() { if placements().values.contains(where: \.open) { reload(); list.filter { $0.mode.open }.forEach { present($0, focus: false) } } }
    func reload() {
        writeAll()
        let s = placements(), f = (try? FileManager.default.contentsOfDirectory(at: map, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var new: [StickyNote] = []
        for u in f where u.pathExtension == "md" {
            guard let t = try? String(contentsOf: u, encoding: .utf8) else { continue }
            let id = u.lastPathComponent, d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if let p = list.first(where: { $0.id == id }) { p.onDisk = t; p.text = t; p.date = d; new.append(p) }
            else { new.append(link(StickyNote(id, t, s[id] ?? StickyPlacement(), d))) }
        }
        let ids = Set(new.map(\.id)); new += list.filter { !ids.contains($0.id) && windows[$0.id] != nil && $0.onDisk.isEmpty }     // still empty, but on screen
        list = new.sorted { $0.date > $1.date }
    }
    private func link(_ p: StickyNote) -> StickyNote {
        p.modified = { [weak self, weak p] in
            guard let self, let p, p.text != p.onDisk else { return }
            self.wait[p.id]?.cancel(); let w = DispatchWorkItem { self.write(p) }
            self.wait[p.id] = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
        }
        p.savePlacement = { [weak self, weak p] in if let p { self?.setMode(p.id, p.mode) } }
        return p
    }
    func write(_ p: StickyNote) {
        wait[p.id] = nil
        guard p.text != p.onDisk else { return }
        let u = map.appendingPathComponent(p.id)
        do {
            try FileManager.default.createDirectory(at: map, withIntermediateDirectories: true)
            // Changed elsewhere since we read it? Then that version is kept as a copy.
            if let now = try? String(contentsOf: u, encoding: .utf8), now != p.onDisk { try now.write(to: map.appendingPathComponent(L("\(u.deletingPathExtension().lastPathComponent) (copy \(Int(Date().timeIntervalSince1970))).md")), atomically: true, encoding: .utf8) }
            try p.text.write(to: u, atomically: true, encoding: .utf8); p.onDisk = p.text; p.date = Date(); problem = nil
        } catch { problem = L("Could not save the sticky note: \(error.localizedDescription)"); logLine(problem!) }
    }
    func writeAll() { list.filter { $0.text != $0.onDisk }.forEach(write) }
    @discardableResult func new(_ text: String = "", showing: Bool = true) -> StickyNote {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss-SSS"
        let p = link(StickyNote(f.string(from: Date()) + ".md", text, StickyPlacement(color: preferred.integer(forKey: "stickyColor")), Date(), new: true))
        list.insert(p, at: 0); if !text.isEmpty { write(p) }; if showing { present(p) }
        return p
    }
    func present(_ p: StickyNote, focus: Bool = true) {
        if let v = windows[p.id] { focus ? v.makeKeyAndOrderFront(nil) : v.orderFrontRegardless(); return }
        let v = StickyWindow(p, self); windows[p.id] = v; p.mode.open = true
        focus ? v.makeKeyAndOrderFront(nil) : v.orderFrontRegardless()
    }
    func closed(_ p: StickyNote) {
        windows[p.id] = nil; p.mode.open = false; write(p)
        if p.text.isEmpty, p.onDisk.isEmpty { list.removeAll { $0.id == p.id }; setMode(p.id, nil) }
    }
    func erase(_ p: StickyNote) {
        wait[p.id]?.cancel(); wait[p.id] = nil
        let u = map.appendingPathComponent(p.id)
        if FileManager.default.fileExists(atPath: u.path) {
            write(p)
            do { try FileManager.default.trashItem(at: u, resultingItemURL: nil) } catch { problem = L("Could not delete: \(error.localizedDescription)"); return }
        }
        p.modified = {}; p.savePlacement = {}
        windows.removeValue(forKey: p.id)?.gone(); list.removeAll { $0.id == p.id }; setMode(p.id, nil)
    }
}
final class StickyWindow: KeyPanel, NSWindowDelegate {
    private let p: StickyNote, book: StickyNotes
    init(_ p: StickyNote, _ b: StickyNotes) {
        self.p = p; book = b
        super.init(contentRect: NSRect(x: 0, y: 0, width: p.mode.b, height: p.mode.h), styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        titlebarAppearsTransparent = true; titleVisibility = .hidden; title = L("Sticky note"); isMovableByWindowBackground = true; isReleasedWhenClosed = false; hidesOnDeactivate = false
        level = .floating; collectionBehavior = [.canJoinAllSpaces]; minSize = NSSize(width: 180, height: 140); delegate = self; backgroundColor = NSColor(StickyNotes.colors[0].1)
        for k in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { standardWindowButton(k)?.isHidden = true }
        contentView = NSHostingView(rootView: StickyView(p: p, book: b))
        setContentSize(NSSize(width: p.mode.b, height: p.mode.h))
        let spot = NSPoint(x: p.mode.x, y: p.mode.y)
        if (p.mode.x, p.mode.y) != (0, 0), NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -20, dy: -20).contains(NSPoint(x: spot.x + 60, y: spot.y + 60)) }) { setFrameOrigin(spot) }
        else if let v = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame {
            let n = CGFloat(book.list.filter { $0.mode.open }.count % 8) * 26
            setFrameOrigin(NSPoint(x: v.midX - 130 + n, y: v.midY - n))
        }
        initialFirstResponder = contentView
    }
    func gone() { delegate = nil; close() }
    func windowWillClose(_ n: Notification) { book.closed(p) }
    func windowDidMove(_ n: Notification) { remember() }
    func windowDidEndLiveResize(_ n: Notification) { remember() }
    private func remember() { guard isVisible else { return }; var s = p.mode; s.x = frame.minX; s.y = frame.minY; s.b = frame.width; s.h = frame.height; p.mode = s }
    override func cancelOperation(_ s: Any?) { close() }
}
struct StickyView: View {
    @ObservedObject var p: StickyNote
    let book: StickyNotes
    @FocusState var focus: Bool
    var body: some View {
        let k = StickyNotes.colors[min(max(p.mode.color, 0), StickyNotes.colors.count - 1)].1
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Spacer()
                ForEach(StickyNotes.colors.indices, id: \.self) { i in
                    Button { p.mode.color = i; book.preferred.set(i, forKey: "stickyColor") } label: { Circle().fill(StickyNotes.colors[i].1).overlay(Circle().stroke(.black.opacity(i == p.mode.color ? 0.6 : 0.2))).frame(width: 12, height: 12) }.buttonStyle(.plain).accessibilityLabel(StickyNotes.colors[i].0).help(StickyNotes.colors[i].0)
                }
                Button { book.erase(p) } label: { Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(.black.opacity(0.55)) }.buttonStyle(.plain).help(L("Move to Trash")).accessibilityLabel(L("Move to Trash"))
            }.padding(.horizontal, 10).frame(height: 28)
            TextEditor(text: $p.text).font(.system(size: 14)).lineSpacing(2).scrollContentBackground(.hidden).foregroundStyle(.black.opacity(0.85)).focused($focus).padding(.horizontal, 8).padding(.bottom, 8)
        }.background(LinearGradient(colors: [k, k.opacity(0.92)], startPoint: .top, endPoint: .bottom).background(.white)).ignoresSafeArea().environment(\.colorScheme, .light)
        .onAppear { DispatchQueue.main.async { focus = true } }
    }
}
struct StickyNotesView: View {
    @ObservedObject var b: StickyNotes
    let dismiss: () -> Void
    var body: some View {
        Page(o: .stickies, subtitle: L("Float above your other windows"), dismiss: dismiss) { HeaderButton("folder", L("Open folder")) { try? FileManager.default.createDirectory(at: b.map, withIntermediateDirectories: true); NSWorkspace.shared.open(b.map) }; HeaderButton("plus", L("New sticky note (⌃⌥N)")) { b.new() } } content: {
            VStack(spacing: 8) {
                if let f = b.problem { Text(f).font(.system(size: 12)).foregroundStyle(C.amber) }
                if b.list.isEmpty { EmptyState(icon: "note.text", title: L("No sticky notes yet"), explanation: L("A sticky note floats above your other windows and is saved automatically. The assistant can search them too."), iconButton: L("New sticky note")) { b.new() } }
                else { ScrollView { LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) { ForEach(b.list) { InfoCard(p: $0, b: b) } }.padding(.horizontal, 16).padding(.bottom, 16) } }
            }
        }
    }
    struct InfoCard: View {
        @ObservedObject var p: StickyNote
        let b: StickyNotes
        var body: some View {
            Button { b.present(p) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(p.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(p.text.split(separator: "\n").dropFirst().joined(separator: "\n")).font(.system(size: 11)).lineLimit(4)
                    Spacer(minLength: 0)
                    Text(p.date.formatted(.dateTime.day().month().hour().minute().locale(userLocale))).font(.system(size: 10)).opacity(0.65)
                }.foregroundStyle(.black.opacity(0.85)).padding(11).frame(maxWidth: .infinity, minHeight: 112, maxHeight: 112, alignment: .topLeading)
                .background(StickyNotes.colors[min(max(p.mode.color, 0), 4)].1.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(L("Sticky note: \(p.title)")).contextMenu { Button(L("Open")) { b.present(p) }; Button(L("Move to Trash")) { b.erase(p) } }
        }
    }
}
func stickyTest() -> [(String, Bool)] {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), name = "test-\(UUID().uuidString)", v = UserDefaults(suiteName: name)!
    defer { try? FileManager.default.removeItem(at: d); v.removePersistentDomain(forName: name) }
    let b = StickyNotes(map: d, preferred: v), p = b.new("# Groceries\nmilk", showing: false); p.mode.color = 2
    let c = StickyNotes(map: d, preferred: v); c.reload()
    let back = c.list.first.map { $0.title == "Groceries" && $0.mode.color == 2 } ?? false
    try? "elsewhere".write(to: d.appendingPathComponent(p.id), atomically: true, encoding: .utf8); p.text = "mine"; b.writeAll()
    let t = Set(((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []).compactMap { try? String(contentsOf: $0, encoding: .utf8) })
    return [("sticky note: save and read back", back), ("sticky note: outside change is kept", t == ["elsewhere", "mine"])]
}
