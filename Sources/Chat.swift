import AppKit
import Carbon.HIToolbox
import SwiftUI

// Panel on the right. The thinking (conversations, memory, tools) happens in the Rust engine `powertools-assistant`.
let chatPath = Bundle.main.path(forResource: "powertools-assistant", ofType: nil) ?? FileManager.default.currentDirectoryPath + "/build/powertools-assistant"

struct Message: Identifiable, Equatable { let id = UUID(); var role: String, text: String, outcome = "", attachments: [String] = [] }
struct Conversation: Identifiable, Equatable { let id: Int, title: String, timeText: Date }
struct Approval: Equatable { let nr: Int, title: String, detail: String; var more = false }

final class ChatModel: ObservableObject {
    @Published var messages: [Message] = []
    @Published var conversations: [Conversation] = []
    @Published var input = ""
    @Published var search = ""
    @Published var busy = false
    @Published var showList = false
    @Published var approval: Approval?
    @Published var problem: String?
    @Published var conversation: Int?
    @Published var attachments: [Attachment] = []
    @Published var showKeys = false
    @Published var bot: Bot?
    let voice = Voice()
    var modelReady: () -> Bool = { true }
    var appTool: (String, [String: Any], @escaping (String) -> Void) -> Void = { _, _, reply in reply(L("Not available.")) }
    var speed: (Double) -> Void = { _ in }, needsYou: () -> Void = {}
    private let apple = AppleAI()
    private var proc: Process?, stdin: FileHandle?, rest = Data()

    func start() {
        guard proc == nil else { return }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: chatPath)
        var env = ProcessInfo.processInfo.environment; env["AIPT_NOTES"] = notesFolder.path; env["AIPT_LANG"] = appLanguage; p.environment = env
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async { d.isEmpty ? self?.stopped(p) : self?.receive(d) }
        }
        do { try p.run() } catch { problem = L("Chat could not start: \(error.localizedDescription)"); return }
        proc = p; stdin = i.fileHandleForWriting; rest = Data()
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        send(["t": "list"])
        if let g = conversation { send(["t": "open", "id": g]) }
    }
    private func stopped(_ p: Process) {
        guard proc === p else { return }
        proc = nil; stdin = nil; approval = nil; apple.stop(); ScreenControl.shared.finish()
        if busy { busy = false; problem = L("Chat stopped unexpectedly. Send your question again.") }
        logLine("chat engine stopped")
    }
    func send(_ d: [String: Any]) {
        start()
        guard let s = stdin, var j = try? JSONSerialization.data(withJSONObject: d) else { return }
        j.append(10); try? s.write(contentsOf: j)
    }
    func receive(_ d: Data) {
        rest.append(d)
        while let n = rest.firstIndex(of: 10) {
            let l = rest[rest.startIndex..<n]; rest = Data(rest[(n + 1)...])
            if let j = try? JSONSerialization.jsonObject(with: l) as? [String: Any] { process(j) }
        }
    }
    func process(_ j: [String: Any]) {
        let text = j["text"] as? String ?? ""
        switch j["t"] as? String {
        case "chunk":
            if let l = messages.indices.last, messages[l].role == "assistant" { messages[l].text += text } else { messages.append(Message(role: "assistant", text: text)) }
            if voice.conversation { voice.feed(text) }
        case "tool": messages.append(Message(role: "tool", text: text))
        case "tool_done":
            approval = nil
            if let l = messages.lastIndex(where: { $0.role == "tool" }) { messages[l].outcome = j["outcome"] as? String ?? "" }
        case "approval":
            approval = Approval(nr: j["nr"] as? Int ?? 0, title: j["title"] as? String ?? "", detail: j["detail"] as? String ?? "", more: j["more"] as? Bool ?? false); needsYou()
            if voice.conversation { voice.feed(L("\(approval!.title) Choose on screen.\n")) }
        case "app":
            let nr = j["nr"] as? Int ?? 0
            appTool(j["name"] as? String ?? "", j["args"] as? [String: Any] ?? [:]) { [weak self] t in self?.send(["t": "app", "nr": nr, "text": t]) }
        case "apple": apple.begin(j) { [weak self] r in self?.send(r) }
        case "apple_out": apple.outcome(j["id"] as? Int ?? 0, text)
        case "apple_stop": apple.stop()
        case "done": busy = false; approval = nil; ScreenControl.shared.finish(); if let t = j["tps"] as? Double { speed(t) }; if voice.conversation { voice.finishTurn() }
        case "error": busy = false; approval = nil; ScreenControl.shared.finish(); problem = text; voice.stopAll()
        case "notice": problem = text; MemoryModel.shared.notice = text
        case "mem", "mem_export": MemoryModel.shared.receive(j)
        case "ext": ExtensionModel.shared.receive(j)
        case "list":
            conversations = (j["items"] as? [[String: Any]] ?? []).map { Conversation(id: $0["id"] as? Int ?? 0, title: $0["title"] as? String ?? "", timeText: Date(timeIntervalSince1970: $0["timeText"] as? Double ?? 0)) }
        case "id": conversation = j["id"] as? Int
        case "conversation":
            guard let id = j["id"] as? Int else { if !busy { conversation = nil; messages = [] }; break }      // if a new question was already asked, it stays
            let r = j["messages"] as? [[String: Any]] ?? []
            conversation = id; messages = ChatModel.read(r)
            let b = r.last { $0["role"] as? String == "user" }?["bot"] as? String; bot = AppSettings.shared.d.bots.first { $0.id == b }
        case "memory": if let p = j["path"] as? String { NSWorkspace.shared.open([URL(fileURLWithPath: p)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration()) }
        default: break
        }
    }
    static func read(_ r: [[String: Any]]) -> [Message] {
        r.compactMap { m in
            let role = m["role"] as? String ?? "", t = m["content"] as? String ?? ""
            if role == "tool" { return Message(role: "tool", text: (m["name"] as? String ?? "tool").replacingOccurrences(of: "_", with: " ").capitalized, outcome: t) }
            return t.isEmpty ? nil : Message(role: role, text: m["shown"] as? String ?? t, attachments: m["attachments"] as? [String] ?? [])
        }
    }
    func submit(_ said: String? = nil) {
        let t = (said ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !attachments.isEmpty, !busy else { return }
        guard modelReady() else { problem = L("Choose a model first, bottom right."); voice.stopAll(); return }
        if voice.listening == .dictation { voice.stopListening() }
        if !voice.conversation { voice.stopSpeaking() }
        problem = nil; if said == nil { input = "" }; busy = true; showList = false; showKeys = false
        messages.append(Message(role: "user", text: t.isEmpty ? L("Summarise the attachment briefly.") : t, attachments: attachments.map(\.name)))
        var v: [String: Any] = ["t": "ask", "ai": AppSettings.shared.forEngine, "text": t, "attachments": attachments.map { ["name": $0.name, "text": $0.text] }]
        if let b = bot { v["bot"] = b.forEngine }
        send(v); attachments = []
        if proc == nil { busy = false; voice.stopAll() }
    }
    // MARK: Voice
    private var before = ""
    init() {
        voice.problem = { [weak self] in self?.problem = $0 }
        voice.text = { [weak self] t in guard let m = self, m.voice.listening == .dictation else { return }; m.input = m.before.isEmpty ? t : m.before + " " + t }
        voice.done = { [weak self] t in if self?.voice.conversation == true { self?.submit(t) } }
    }
    func dictate() {
        if voice.listening != nil { voice.stopAll(); return }
        problem = nil; voice.conversation = false; before = input.trimmingCharacters(in: .whitespaces); voice.listen(.dictation)
    }
    func voiceConversation() {
        if voice.conversation { voice.stopAll(); return }
        guard modelReady() else { problem = L("Choose a model first, bottom right."); return }
        guard !busy else { return }
        problem = nil; showList = false; showKeys = false; voice.conversation = true; voice.listen(.conversation)
    }
    func stop() { send(["t": "stop"]); voice.stopAll() }
    func readAloud(_ t: String) { voice.speaking ? voice.stopAll() : voice.readAloud(t) }
    // MARK: Attachments
    func addNew(_ urls: [URL]) {
        problem = nil
        DispatchQueue.global(qos: .userInitiated).async {
            for u in urls.prefix(5) {
                let r = readAttachment(u)
                DispatchQueue.main.async { switch r { case .success(let b): self.attachments.append(b); case .failure(let e): self.problem = e.text } }
            }
        }
    }
    func chooseFile() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseDirectories = false; p.message = L("Choose text, PDF, Word or an image containing text")
        p.level = .modalPanel; NSApp.activate(ignoringOtherApps: true)
        p.begin { [weak self] r in if r == .OK { self?.addNew(p.urls) } }
    }
    func clipboard() {
        let b = NSPasteboard.general
        if let u = b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { addNew(u) }
        else if let t = b.string(forType: .string), !t.isEmpty { attachments.append(Attachment(name: L("Clipboard"), text: t)) } else { problem = L("There is no text on the clipboard.") }
    }
    var lastAnswer: String? { messages.last { $0.role == "assistant" }?.text }
    func answer(_ yes: Bool, all: Bool = false) { if let a = approval { approval = nil; send(["t": "approval", "nr": a.nr, "yes": all ? "all" as Any : yes]) } }
    func new() { guard !busy else { return }; voice.stopAll(); attachments = []; showKeys = false; problem = nil; showList = false; bot = nil; conversation = nil; messages = []; send(["t": "new"]) }
    func open(_ g: Conversation) { guard !busy else { return }; voice.stopAll(); problem = nil; showList = false; send(["t": "open", "id": g.id]) }
}

// Text and ```code blocks``` from an answer, even while the last block is still arriving.
func blocks(_ t: String) -> [(code: Bool, text: String)] {
    t.components(separatedBy: "```").enumerated().compactMap { i, s in
        var s = s
        if i % 2 == 1, let n = s.firstIndex(of: "\n") { s = String(s[s.index(after: n)...]) }
        s = s.trimmingCharacters(in: .newlines)
        return s.isEmpty ? nil : (i % 2 == 1, s)
    }
}
func markup(_ t: String) -> AttributedString {
    let r = t.components(separatedBy: "\n").map { l -> String in
        let k = l.drop { $0 == "#" }
        if k.count < l.count, k.hasPrefix(" ") { return "**\(k.dropFirst().replacingOccurrences(of: "**", with: ""))**" }
        let i = l.prefix { $0 == " " }, b = l.dropFirst(i.count)
        return b.hasPrefix("* ") || b.hasPrefix("- ") ? "\(i)•  \(b.dropFirst(2))" : l
    }.joined(separator: "\n")
    return (try? AttributedString(markdown: r, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(t)
}

struct ChatView: View {
    @ObservedObject var m: ChatModel
    @ObservedObject var voice: Voice
    @ObservedObject var s: Stats
    @ObservedObject var i = AppSettings.shared
    @ObservedObject var bench = BenchmarkModel.shared
    var dismiss: () -> Void = {}, llmDo: (String) -> Void = { _ in }
    @FocusState var focus: Bool
    var body: some View {
        Page(o: .chat, subtitle: (m.bot.map { "\($0.name) · " } ?? "") + i.subtitle(s), dismiss: dismiss) {
            HeaderButton("clock.arrow.circlepath", L("Previous conversations (⌘K)"), on: m.showList) { m.showKeys = false; m.showList.toggle(); if m.showList { m.search = ""; m.send(["t": "list"]) } }
            HeaderButton("brain", L("View and edit memory")) { MemoryModel.show() }
            HeaderButton("square.and.pencil", L("New conversation (⌘N)")) { m.new(); focus = true }.disabled(m.busy)
        } content: {
            VStack(spacing: 0) {
                if m.showKeys { keys } else if m.showList { list } else { conversation }
                if let a = m.approval { ask(a) }
                if let f = m.problem { Text(f).font(.system(size: 12)).foregroundStyle(C.amber).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 8) }
                subtitle
            }
        }
        .dropDestination(for: URL.self) { u, _ in let f = u.filter(\.isFileURL); m.addNew(f); return !f.isEmpty }
        .onAppear { DispatchQueue.main.async { focus = true } }
        .onReceive(NotificationCenter.default.publisher(for: ChatDrawer.opened)) { _ in focus = true }
    }
    func iconButton(_ i: String, _ t: String, on: Bool = false, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Image(systemName: i).font(.system(size: 14)).foregroundStyle(on ? C.accent : C.dim).frame(width: 26, height: 26).contentShape(Rectangle()) }.buttonStyle(.plain).help(t).accessibilityLabel(t)
    }
    var list: some View {
        VStack(spacing: 8) {
            TextField(L("Search conversations"), text: $m.search).textFieldStyle(.plain).padding(8).background(C.chip, in: RoundedRectangle(cornerRadius: 7))
                .onChange(of: m.search) { _, q in m.send(["t": "list", "q": q]) }
            ScrollView {
                LazyVStack(spacing: 4) {
                    if m.conversations.isEmpty { Text(L("No conversations found")).font(.system(size: 12)).foregroundStyle(C.dim).padding(.top, 20) }
                    ForEach(m.conversations) { g in
                        HStack {
                            Button { m.open(g) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(g.title).font(.system(size: 13)).lineLimit(1)
                                    Text(g.timeText.formatted(.dateTime.day().month().hour().minute().locale(userLocale))).font(.system(size: 11)).foregroundStyle(C.dim)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            iconButton("trash", L("Delete conversation: \(g.title)")) { erase(g) }
                        }.padding(8).background(g.id == m.conversation ? C.chip : C.card, in: RoundedRectangle(cornerRadius: 8)).disabled(m.busy)
                    }
                }
            }
        }.padding(14).frame(maxHeight: .infinity, alignment: .top)
    }
    func erase(_ g: Conversation) {
        let a = NSAlert(); a.messageText = L("Delete conversation?"); a.informativeText = L("\(g.title)\n\nThis cannot be undone.")
        a.addButton(withTitle: L("Delete")); a.addButton(withTitle: L("Cancel")); a.buttons[0].hasDestructiveAction = true
        a.window.level = .modalPanel
        if a.runModal() == .alertFirstButtonReturn { m.send(["t": "erase", "id": g.id]) }
    }
    var conversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if m.messages.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(m.bot?.name ?? L("How can I help?")).font(.system(size: 17, weight: .semibold))
                        Text(m.bot?.task ?? explanation).font(.system(size: 13)).foregroundStyle(C.dim).fixedSize(horizontal: false, vertical: true)
                        if i.provider == nil { Button(L("Choose a model")) { SettingsWindow.shared.present(1) }.buttonStyle(.borderedProminent).padding(.top, 4) }
                    }
                }
                ForEach(m.messages) { b in message(b) }
                if m.busy, m.approval == nil, m.messages.last?.role != "assistant" { ProgressView().controlSize(.small).accessibilityLabel(L("Thinking")) }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }.defaultScrollAnchor(.bottom).frame(maxHeight: .infinity)
    }
    var explanation: String {
        guard let a = i.provider else { return L("First choose which model to use: one on your own Mac, or ChatGPT, Claude, Gemini or Grok with your own API key.") }
        if a.cloud, !i.d.personal { return L("You are talking to \(a.short). I only see what you type or attach here, not your calendar, notes or memory. You can turn that on in Settings.") }
        return (a.cloud ? L("You are talking to \(a.short).") : L("I run on your own Mac.")) + " " + L("I can search your notes, sticky notes and voice memos, read your calendar and tasks, and remember things for you. I always ask before I add, switch or open anything.")
    }
    @ViewBuilder func message(_ b: Message) -> some View {
        switch b.role {
        case "user":
            VStack(alignment: .trailing, spacing: 4) {
                ForEach(b.attachments, id: \.self) { Label($0, systemImage: "paperclip").font(.system(size: 11)).foregroundStyle(C.dim).lineLimit(1) }
                Text(b.text).font(.system(size: 13)).textSelection(.enabled)
            }.padding(.horizontal, 11).padding(.vertical, 8)
                .background(C.accent.opacity(0.2), in: RoundedRectangle(cornerRadius: 10)).frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
        case "tool":
            Label(b.text, systemImage: ["Mislukt", "Failed"].contains(where: b.outcome.hasPrefix) ? "exclamationmark.triangle" : b.outcome.isEmpty ? "hourglass" : "wrench.and.screwdriver")
                .font(.system(size: 11)).foregroundStyle(C.dim).lineLimit(2).help(b.outcome)
        default:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(blocks(b.text).enumerated()), id: \.offset) { _, d in
                    if d.code {
                        ZStack(alignment: .topTrailing) {
                            ScrollView(.horizontal, showsIndicators: false) { Text(d.text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(10).padding(.trailing, 26) }
                            iconButton("doc.on.doc", L("Copy code")) { copyText(d.text) }
                        }.background(C.card, in: RoundedRectangle(cornerRadius: 8))
                    } else { Text(markup(d.text)).font(.system(size: 13)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                }
                if !(m.busy && b.id == m.messages.last?.id) {
                    HStack(spacing: 2) {
                        iconButton("doc.on.doc", L("Copy answer")) { copyText(b.text) }
                        iconButton(voice.speaking ? "stop.circle" : "speaker.wave.2", voice.speaking ? L("Stop reading aloud") : L("Read aloud (⌘L)")) { m.readAloud(b.text) }
                    }.padding(.leading, -6)
                }
            }
        }
    }
    func ask(_ a: Approval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(a.title).font(.system(size: 13, weight: .semibold))
            ScrollView { Text(a.detail).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 150).fixedSize(horizontal: false, vertical: true)
            HStack { Pill(text: L("Decline"), icon: "xmark") { m.answer(false) }; Pill(text: a.more ? L("Allow once") : L("Allow"), icon: "checkmark", on: true) { m.answer(true) } }
            if a.more { Button(L("Allow this until the answer is finished")) { m.answer(true, all: true) }.buttonStyle(.link).font(.system(size: 12)) }
        }.padding(12).background(C.chip, in: RoundedRectangle(cornerRadius: 10)).padding(.horizontal, 14).padding(.top, 8)
    }
    var subtitle: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !m.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) {
                    ForEach(m.attachments) { b in
                        HStack(spacing: 4) {
                            Image(systemName: "paperclip"); Text(b.name).lineLimit(1).frame(maxWidth: 160)
                            Button { m.attachments.removeAll { $0.id == b.id } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(C.dim) }.buttonStyle(.plain).help(L("Remove attachment"))
                        }.font(.system(size: 11)).padding(.horizontal, 8).padding(.vertical, 5).background(C.chip, in: Capsule())
                    }
                } }
            }
            if voice.conversation { voiceChat } else {
                TextField(!i.done(s) ? L("Choose a model first") : L("Ask a question"), text: $m.input, axis: .vertical).textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...8).focused($focus)
                    .onSubmit { m.submit(); focus = true }.padding(.horizontal, 4)
            }
            HStack(spacing: 6) {
                Menu {
                    Button(L("Add file… (⌘O)")) { m.chooseFile() }
                    Button(L("Add clipboard (⌘⇧V)")) { m.clipboard() }
                    Divider()
                    Button(L("Keyboard shortcuts (⌘/)")) { m.showList = false; m.showKeys = true }
                } label: { Image(systemName: "plus").font(.system(size: 15)) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().frame(width: 26, height: 26).help(L("Add"))
                Spacer(minLength: 0)
                Menu {
                    ForEach(Provider.choosable.filter { $0 != .llm && ($0 == .apple ? AppleAI.mode == .done : $0.cloud ? i.withKey.contains($0.rawValue) : !(i.d.models["server"] ?? "").isEmpty) }) { a in
                        Button { i.d.ai = a.rawValue; if a == .apple, s.llm != nil { llmDo("stop") } } label: { if i.provider == a { Image(systemName: "checkmark") }; Text(a.name) }
                    }
                    if s.hasAI { Divider() }
                    ForEach(s.models, id: \.key) { k in Button { i.d.ai = "llm"; if s.llm != k.key { llmDo(k.key) } } label: { if s.llm == k.key, i.provider == .llm { Image(systemName: "checkmark") }; Text("\(k.key.capitalized): \(k.label)") } }
                    if s.llm != nil { Divider(); Button("Stop model") { m.voice.stopAll(); llmDo("stop") } }
                    Divider()
                    Menu(L("Mode")) { ForEach(AIMode.allCases) { x in Button { bench.choose(x) } label: { if bench.mode == x { Image(systemName: "checkmark") }; Text(x.title) } } }
                    Button(L("All AI models…")) { BenchmarkModel.showModels() }
                    Button(L("AI settings…")) { SettingsWindow.shared.present(1) }
                } label: {
                    HStack(spacing: 4) { Text(i.name(s)).lineLimit(1); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(!i.done(s) && !s.llmBusy ? C.accent : .primary)
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(s.llmBusy || m.busy).help(L("Choose model"))
                iconButton(voice.listening == .dictation ? "mic.fill" : "mic", voice.listening == .dictation ? L("Stop dictation (⌘D)") : L("Dictate (⌘D)"), on: voice.listening == .dictation) { m.dictate() }.disabled(voice.conversation)
                round
            }
        }
        .padding(10).background(C.chip, in: RoundedRectangle(cornerRadius: 18, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.1))).padding(12)
    }
    var round: some View {
        let empty = m.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && m.attachments.isEmpty
        let (i, h): (String, String) = m.busy ? ("stop.fill", "Stop (⌘.)") : voice.conversation ? ("xmark", L("End voice conversation (Esc)")) : empty ? ("waveform", L("Voice conversation (⌘⇧D)")) : ("arrow.up", L("Send (Return)"))
        return Button { m.busy ? m.stop() : voice.conversation || empty ? m.voiceConversation() : m.submit() } label: {
            Image(systemName: i).font(.system(size: 13, weight: .bold)).foregroundStyle(C.bg).frame(width: 30, height: 30).background(Color.primary, in: Circle()).contentShape(Circle())
        }.buttonStyle(.plain).help(h).accessibilityLabel(h)
    }
    var voiceChat: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { i in Capsule().fill(C.accent).frame(width: 3, height: 5 + 19 * (voice.listening == nil ? 0 : voice.level) * [0.5, 0.8, 1, 0.8, 0.5][i]) }
            }.frame(height: 24).animation(.linear(duration: 0.08), value: voice.level)
            Text(voice.listening != nil ? (voice.heard.isEmpty ? L("Listening…") : voice.heard) : voice.speaking ? L("Speaking…") : m.approval != nil ? L("Waiting for your choice") : L("Thinking…")).font(.system(size: 13)).lineLimit(3)
            Spacer(minLength: 0)
            if voice.speaking, !m.busy { Button(L("Interrupt")) { voice.listen(.conversation) }.font(.system(size: 12)) }
        }.padding(.horizontal, 4)
    }
    static let shortcuts = [("⌃⌥C", L("Open or close chat, anywhere")), ("⌃⌥V", L("Voice conversation, anywhere")), ("⌃⌥N", L("New sticky note, anywhere")), ("⌃⌥T", L("Tasks, anywhere")), ("⌃⌥M", L("Start or stop a voice memo, anywhere")), (L("⌥⌘1 to 9"), L("Go to a tab")), ("⌘P", L("Pin or unpin the panel")), (L("Return"), L("Send")), (L("⇧Return"), L("New line")), ("↑", L("Recall previous question (empty field)")), ("⌘N", L("New conversation")), ("⌘K", L("Previous conversations")), ("⌘O", L("Add file")), ("⌘⇧V", L("Attach clipboard")), ("⌘D", L("Dictation on or off")), ("⌘⇧D", L("Voice conversation on or off")), ("⌘L", L("Read last answer aloud, or stop")), ("⌘⇧C", L("Copy last answer")), ("⌘.", L("Stop answer")), ("⌘,", L("Settings")), ("⌘/", L("This overview")), ("Esc", L("Stop speech, then close"))]
    var keys: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text(L("Keyboard shortcuts")).font(.system(size: 15, weight: .semibold)).padding(.bottom, 4)
                ForEach(Self.shortcuts, id: \.0) { k, u in HStack { Text(k).font(.system(size: 12, weight: .medium)).frame(width: 80, alignment: .leading); Text(u).foregroundStyle(C.dim); Spacer() }.font(.system(size: 12)) }
            }.padding(14)
        }.frame(maxHeight: .infinity)
    }
}
func copyText(_ t: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string) }

/// Panel that can receive keys while another app stays active.
class KeyPanel: NSPanel {
    var key: (String, Bool) -> Bool = { _, _ in false }, toTab: (Int) -> Void = { _ in }
    override var canBecomeKey: Bool { true }
    // This app has no menu bar, so copy, paste and the like are handled here too.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let f = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if e.type == .keyDown, f == [.command, .option], let n = e.charactersIgnoringModifiers.flatMap(Int.init), n > 0 { toTab(n - 1); return true }
        guard e.type == .keyDown, f == .command || f == [.command, .shift], let c = e.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: e) }
        let s = f.contains(.shift)
        if key(c, s) { return true }
        let a: Selector? = switch (c, s) {
        case ("x", false): #selector(NSText.cut(_:))
        case ("c", false): #selector(NSText.copy(_:))
        case ("v", false): #selector(NSText.paste(_:))
        case ("a", false): #selector(NSText.selectAll(_:))
        case ("z", false): Selector(("undo:"))
        case ("z", true): Selector(("redo:"))
        default: nil
        }
        if let a, firstResponder?.tryToPerform(a, with: self) == true { return true }      // directly: the app itself is usually not active
        return super.performKeyEquivalent(with: e)
    }
}
final class DrawerPanel: KeyPanel {
    var dismiss: () -> Void = {}, previous: () -> Bool = { false }
    override func cancelOperation(_ s: Any?) { dismiss() }
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown {
            let f = e.modifierFlags.intersection([.command, .shift, .option, .control])
            if e.keyCode == 53, f.isEmpty { dismiss(); return }
            if e.keyCode == 36, f == .shift, firstResponder is NSTextView { firstResponder?.tryToPerform(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), with: nil); return }
            if e.keyCode == 126, f.isEmpty, previous() { return }
        }
        super.sendEvent(e)
    }
}
/// The panel: a sheet of glass with the tabs on its left side.
struct DrawerView: View {
    let d: ChatDrawer
    @ObservedObject var nav: Navigation
    @ObservedObject var stats: Stats
    let llmDo: (String) -> Void
    var body: some View {
        let sheet = RoundedRectangle(cornerRadius: 24, style: .continuous), dismiss = { d.dismiss() }
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .trailing, spacing: TabMetrics.gap) {
                ForEach(Feature.buttons) { o in TabButton(o: o, wide: nav.mode == o ? 44 : 34, label: false, active: nav.mode == o, recording: nav.recording, glass: false) { if o == .settings { d.present(o) } else { nav.mode = o } } }
            }.padding(.top, max(nav.tabTop, 0)).frame(width: 48, alignment: .trailing).animation(.spring(response: 0.25, dampingFraction: 0.8), value: nav.mode)
            Group {
                switch nav.mode {
                case .chat: ChatView(m: d.model, voice: d.model.voice, s: stats, dismiss: dismiss, llmDo: llmDo)
                case .calendar: CalendarView(p: d.planner, dismiss: dismiss)
                case .tasks: TasksView(p: d.planner, i: d.input, dismiss: dismiss)
                case .stickies: StickyNotesView(b: d.stickies, dismiss: dismiss)
                case .memos: MemosView(m: d.memos, summarise: { d.summarise($0) }, dismiss: dismiss)
                case .tools: ToolsView(g: d.tools, extra: d.extraTools, dismiss: dismiss)
                case .security: SecurityView(m: d.security, dismiss: dismiss)
                case .settings: EmptyView()
                case .bots: BotsView(m: d.bots, start: { d.startBot($0) }, dismiss: dismiss)
                case .system: Page(o: .system, subtitle: L("Your day and your Mac at a glance"), dismiss: dismiss) { HeaderButton("gearshape", L("Settings")) { d.present(.settings) } } content: { ScrollView { DashboardView(d: d, p: d.planner, sch: d.security); d.system() } }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(C.bg.opacity(0.66)).clipShape(sheet).glass(sheet)
            .overlay(alignment: .leading) { UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: 24, style: .continuous).fill(LinearGradient(colors: [nav.mode.color.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing)).frame(width: 26).allowsHitTesting(false) }
            .padding(.vertical, 8).padding(.trailing, 8)
        }.foregroundStyle(.primary).tint(C.accent)
    }
}
final class ChatDrawer {
    static let opened = Notification.Name("chat.opened")
    let model = ChatModel(), nav = Navigation(), planner = Planner(), stickies = StickyNotes(), memos = Memos(), tools = Utilities(), security = SecurityModel(), bots = BotModel(), input = TaskInput()
    var onOpen: () -> Void = {}, switched: () -> Void = {}, extraTools: [ToolTile] = [], vpnTool: (String, [String: Any], @escaping (String) -> Void) -> Void = { _, _, reply in reply(L("Not available.")) }, system: () -> AnyView = { AnyView(EmptyView()) }
    lazy var strip = EdgeStrip(nav) { [weak self] in self?.present($0) }
    private(set) var open = false
    private var panel: DrawerPanel?, hotkeys = [EventHotKeyRef?](repeating: nil, count: 5)
    private let stats: Stats, llmDo: (String) -> Void
    init(_ s: Stats, llmDo: @escaping (String) -> Void) {
        stats = s; self.llmDo = llmDo
        nav.switched = { [weak self] old in if old == .chat { self?.model.voice.stopAll() }; self?.reload() }
        model.needsYou = { [weak self] in if self?.open == false { self?.present(.chat) } }      // a question nobody sees would block the bot
        MemoryModel.shared.send = { [weak self] in self?.model.send($0) }; ExtensionModel.shared.send = MemoryModel.shared.send
        ScreenControl.shared.stop = { [weak self] in self?.model.stop() }
        model.appTool = { [weak self] n, a, reply in n.hasPrefix("screen_") ? ScreenControl.shared.answer(n, a, self?.model.bot?.allowed.contains("screen") == true ? self?.model.bot?.apps ?? [] : [], reply) : n.hasPrefix("vpn_") ? self?.vpnTool(n, a, reply) : self?.planner.answer(n, a, reply) }
        model.modelReady = { [weak self] in self.map { AppSettings.shared.done($0.stats) } ?? false }
        memos.recording = { [weak self] b in self?.nav.recording = b; self?.switched() }
        memos.beforeRecording = { [weak self] in self?.model.voice.stopAll() }
    }
    /// Feature switched on or off, or moved, in Settings.
    func rearrange() {
        if !Feature.visible.contains(nav.mode) { nav.mode = Feature.visible[0] }
        nav.objectWillChange.send(); strip.build()
    }
    /// Only the visible page loads data.
    private func reload() {
        if open, [.calendar, .tasks, .system].contains(nav.mode) { planner.start() } else { planner.stop() }
        if open, nav.mode == .stickies { stickies.reload() }
        if open, nav.mode == .memos { memos.reload() }
        if open, nav.mode == .security || (nav.mode == .system && security.items.isEmpty) { security.check() }
        switched()
    }
    func choose(_ o: Feature) { open && nav.mode == o ? dismiss() : present(o) }
    func startBot(_ b: Bot) {
        nav.mode = .chat
        guard !model.busy else { model.problem = L("Wait for the answer to finish."); return }
        model.new(); model.bot = b
        if !b.start.isEmpty { model.submit(b.start) }
    }
    func summarise(_ m: MemoItem) {
        guard !model.busy else { model.problem = L("Wait for the answer to finish."); nav.mode = .chat; return }
        model.new(); model.attachments = [Attachment(name: m.url.deletingPathExtension().lastPathComponent, text: m.text ?? "")]
        nav.mode = .chat; model.submit(L("Summarise this memo briefly and list the action items."))
    }

    /// Esc: first voice or the overview, then the panel.
    func back() {
        let m = model
        if nav.mode == .bots, bots.editing != nil { bots.editing = nil; return }
        guard nav.mode == .chat else { return dismiss() }
        if m.voice.conversation || m.voice.listening != nil || m.voice.speaking { m.busy ? m.stop() : m.voice.stopAll() }
        else if m.showKeys || m.showList { m.showKeys = false; m.showList = false } else { dismiss() }
    }
    func key(_ c: String, _ shift: Bool) -> Bool {
        let m = model
        if c == "w", !shift { dismiss(); return true }
        if c == ",", !shift { SettingsWindow.shared.present(); return true }
        if c == "p", !shift { PinState.shared.on.toggle(); return true }
        if nav.mode == .stickies, c == "n", !shift { stickies.new(); return true }
        if nav.mode == .bots, c == "n", !shift { bots.create(); return true }
        guard nav.mode == .chat else { return false }
        switch (c, shift) {
        case ("n", false): m.new()
        case ("k", false): m.showKeys = false; m.showList.toggle(); if m.showList { m.search = ""; m.send(["t": "list"]) }
        case ("o", false): m.chooseFile()
        case ("v", true): m.clipboard()
        case ("d", false): m.dictate()
        case ("d", true): m.voiceConversation()
        case ("l", false): if let t = m.lastAnswer, !m.busy { m.readAloud(t) }
        case ("c", true): if let t = m.lastAnswer { copyText(t) }
        case (".", false): m.stop()
        case ("/", _), ("7", true): m.showList = false; m.showKeys.toggle()
        case ("1", false), ("2", false):
            let i = c == "1" ? 0 : 1
            if !m.busy, !stats.llmBusy, AppSettings.shared.provider == .llm, stats.models.indices.contains(i), stats.llm != stats.models[i].key { llmDo(stats.models[i].key) }
        default: return false
        }
        return true
    }
    /// ⌃⌥V: open the panel and start talking; once more stops.
    func voiceChat() {
        if model.voice.conversation { model.voice.stopAll(); return }
        present(.chat)
        afterModel { [weak self] in self?.model.voiceConversation() }
    }
    /// The model status may not be known yet right after opening; wait at most 2 seconds for it.
    private func afterModel(_ times: Int = 0, _ f: @escaping () -> Void) {
        if stats.llm != nil || AppSettings.shared.provider != .llm || times >= 10 { f() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.afterModel(times + 1, f) } }
    }
    func slot(_ i: Int) -> String? { WindowSlot.allCases.indices.contains(i) ? WindowArranger.shared.perform(WindowSlot.allCases[i]) : nil }
    // MARK: Closing by itself
    private var watchers: [Any] = [], down = NSPoint.zero
    /// Not during a voice conversation, an open approval request or while picking a colour.
    var mayClose: Bool { !PinState.shared.on && model.approval == nil && ScreenControl.shared.working == nil && !model.voice.conversation && model.voice.listening == nil && !tools.choosing }
    /// Closes after a click in another app. Dragging does not count, so you can drop a file from Finder into the chat.
    func outside(_ a: NSPoint, _ b: NSPoint) { if open, mayClose, hypot(a.x - b.x, a.y - b.y) < 6 { dismiss() } }
    private func watch(_ on: Bool) {
        watchers.forEach(NSEvent.removeMonitor); watchers = []
        guard on else { return }
        watchers = [NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.down = NSEvent.mouseLocation },
                   NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in if let s = self { s.outside(s.down, NSEvent.mouseLocation) } }].compactMap { $0 }
    }
    func present(_ o: Feature) {
        if o == .settings { SettingsWindow.shared.present(); return }
        guard Feature.visible.contains(o) else { return }
        if nav.mode != o { nav.mode = o }
        if open { panel?.makeKeyAndOrderFront(nil); return }
        if panel == nil {
            let p = DrawerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .floating; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.hidesOnDeactivate = false
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.title = "AI PowerTools"
            p.dismiss = { [weak self] in self?.back() }
            p.key = { [weak self] in self?.key($0, $1) ?? false }
            p.toTab = { [weak self] i in if Feature.visible.indices.contains(i) { self?.present(Feature.visible[i]) } }
            p.previous = { [weak self] in
                guard self?.nav.mode == .chat, let m = self?.model, m.input.isEmpty, !m.showList, let v = m.messages.last(where: { $0.role == "user" }) else { return false }
                m.input = v.text; return true
            }
            let h = NSHostingView(rootView: DrawerView(d: self, nav: nav, stats: stats, llmDo: llmDo))
            h.sizingOptions = []; p.contentView = h; panel = p
        }
        guard let p = panel, let v = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
        open = true; down = NSPoint(x: -1e6, y: 0); watch(true); model.start(); onOpen(); reload(); strip.hide(on: v)
        nav.tabTop = min(max(v.maxY - stripFrame(v, spot: EdgeStrip.spot, wide: 1).maxY, 34), max(v.height - TabMetrics.total - 34, 34))
        let w = min(496, v.width), target = NSRect(x: v.maxX - w, y: v.minY, width: w, height: v.height)
        p.setFrame(target.offsetBy(dx: 40, dy: 0), display: true); p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        moveTo(p, to: target, alpha: 1) {}
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.opened, object: nil) }
    }
    func dismiss() {
        guard open, let p = panel else { return }
        open = false; watch(false); model.voice.stopAll(); reload()      // conversation and voice never stay on while the panel is closed
        moveTo(p, to: p.frame.offsetBy(dx: 40, dy: 0), alpha: 0) { [weak self] in if self?.open == false { p.orderOut(nil); self?.strip.hide(on: nil) } }
    }
    private func moveTo(_ p: NSPanel, to f: NSRect, alpha: CGFloat, _ reply: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18; c.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrame(f, display: true); p.animator().alphaValue = alpha
        }, completionHandler: reply)
    }
    /// ⌃⌥C, V, N, M and T, everywhere. This needs no extra permission.
    func shortcut() {
        var e = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, ev, c in
            var k = EventHotKeyID()
            GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &k)
            let d = Unmanaged<ChatDrawer>.fromOpaque(c!).takeUnretainedValue(), id = k.id
            DispatchQueue.main.async {
                switch id { case 1: d.choose(.chat); case 2: d.voiceChat(); case 3: if Feature.visible.contains(.stickies) { d.stickies.new() }; case 100...: if let m = d.slot(Int(id) - 100) { logLine("window: \(m)") }; case 4: if Feature.visible.contains(.memos) { d.memos.switchTo() }; default: d.choose(.tasks) }
            }
            return noErr
        }, 1, &e, Unmanaged.passUnretained(self).toOpaque(), nil)
        for (i, k) in [kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_N, kVK_ANSI_M, kVK_ANSI_T].enumerated() {
            let r = RegisterEventHotKey(UInt32(k), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x56505743, id: UInt32(i + 1)), GetApplicationEventTarget(), 0, &hotkeys[i])
            if r != noErr { logLine("shortcut \(i + 1) not available: \(r)") }
        }
    }
}

func chatTest() -> [(String, Bool)] {
    let m = ChatModel(), r = Array("{\"t\":\"chunk\",\"text\":\"één \"}\n{\"t\":\"chunk\",\"text\":\"☕\"}\n{\"t\":\"approval\",\"nr\":2,\"title\":\"a\",\"detail\":\"b\"}\n".utf8)
    for b in r { m.receive(Data([b])) }
    let l = ChatModel.read([["role": "user", "content": "a"], ["role": "assistant", "content": "", "tool_calls": []], ["role": "tool", "name": "mac_status", "content": "x"], ["role": "assistant", "content": "b"]])
    let b = blocks("a\n```sh\nls\n```\nb\n```\nx")
    return [("chat: text in single bytes", m.messages.map(\.text) == ["één ☕"] && m.approval?.nr == 2), ("chat: read conversation back", l.map(\.role) == ["user", "tool", "assistant"]),
            ("chat: code blocks", b.map(\.code) == [false, true, false, true] && b[1].text == "ls"), ("chat: markup", String(markup("## Kop\n* **a** b").characters) == "Kop\n•  a b")]
}
