import SwiftUI

/// What the user wants to do; picks the model, the temperature and the way of working.
enum AIMode: String, CaseIterable, Identifiable {
    case everyday, coding, agent, open
    var id: String { rawValue }
    private var nr: Int { Self.allCases.firstIndex(of: self)! }
    var title: String { [L("Everyday"), L("Coding"), L("Getting things done"), L("Uncensored")][nr] }
    var explanation: String { [L("Questions, writing, translating"), L("Programming and scripts"), L("Many steps with tools and apps"), L("Fewer refusals")][nr] }
    var icon: String { ["bubble.left.fill", "chevron.left.forwardslash.chevron.right", "wand.and.stars", "lock.open.fill"][nr] }
    var temperature: Double? { self == .coding || self == .agent ? 0.2 : nil }
}
/// A short list on purpose. All of them can use tools; size, licence and tool support were checked on Hugging Face on 23 December 2026.
struct OpenModel: Identifiable, Equatable {
    let name: String, repo: String, words: [String], size: Double, memory: Int, license: String, modes: [AIMode]; var id: String { repo }
    static let ornith9 = "ornith-ai/Ornith-1.5-9B-MLX-4bit"
    /// Best first, for every purpose.
    static let all: [OpenModel] = [
        .init(name: "Ornith 1.5 35B A3B", repo: "ornith-ai/Ornith-1.5-35B-A3B-MLX-4bit", words: ["ornith", "15", "35b"], size: 19.5, memory: 36, license: "MIT", modes: [.coding, .agent]),
        .init(name: "Qwen3.8 27B", repo: "mlx-community/Qwen3.8-27B-4bit", words: ["qwen38", "27b"], size: 16.1, memory: 32, license: "Apache 2.0", modes: [.coding, .agent]),
        .init(name: "Gemma 4 26B A4B", repo: "mlx-community/gemma-4-26b-a4b-it-4bit", words: ["gemma4", "26b"], size: 15.3, memory: 32, license: "Apache 2.0", modes: [.everyday]),
        .init(name: "Gemma 4 12B", repo: "mlx-community/gemma-4-12B-it-4bit", words: ["gemma4", "12b"], size: 6.7, memory: 24, license: "Apache 2.0", modes: [.everyday]),
        .init(name: "Ornith 1.5 9B", repo: ornith9, words: ["ornith", "15", "9b"], size: 5.0, memory: 16, license: "MIT", modes: [.coding, .agent]),
        .init(name: "Gemma 4 E4B", repo: "mlx-community/gemma-4-e4b-it-4bit", words: ["gemma4", "e4b"], size: 5.1, memory: 16, license: "Apache 2.0", modes: [.everyday]),
        .init(name: "Qwen3.5 4B", repo: "mlx-community/Qwen3.5-4B-MLX-4bit", words: ["qwen35", "4b"], size: 3.0, memory: 8, license: "Apache 2.0", modes: [.everyday, .coding, .agent]),
        .init(name: "Qwen3.6 35B A3B Heretic", repo: "froggeric/Qwen3.6-35B-A3B-Uncensored-Heretic-MLX-4bit", words: ["qwen36", "35b"], size: 20.4, memory: 36, license: "Apache 2.0", modes: [.open]),
        .init(name: "Gemma 4 E4B Heretic", repo: "Kounsokiri/gemma-4-E4B-it-heretic-mlx-4Bit", words: ["gemma4", "e4b"], size: 4.2, memory: 16, license: "Apache 2.0", modes: [.open]),
    ]
    /// The same model has another name in every program: "gemma-4-E4B-it", "gemma4:e4b".
    func matches(_ id: String) -> Bool {
        let n = Bench.publicName(id).lowercased(), flat = n.filter { $0.isLetter || $0.isNumber }, parts = n.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Bench.uncensored(id) == modes.contains(.open) && words.allSatisfy { w in w.hasSuffix("b") ? parts.contains(w) : flat.contains(w) }
    }
    static func advised(_ m: AIMode, memory: Int) -> OpenModel? { all.first { $0.modes.contains(m) && $0.memory <= memory } }
    /// Your own choice for this mode, otherwise the best one you have. Nothing suitable: the current model stays.
    static func pick(_ m: AIMode, _ have: [BenchModel], own: String?) -> BenchModel? {
        if let o = have.first(where: { $0.id == own }) { return o }
        for x in all where x.modes.contains(m) { if let h = have.first(where: { x.matches($0.id) }) { return h } }
        return m == .open ? have.first(where: \.uncensored) : nil
    }
}
extension BenchmarkModel {
    var mode: AIMode { AIMode(rawValue: i.d.mode) ?? .everyday }
    static func showModels() { shared.notice = ""; shared.load(); ToolWindow.show("models", L("AI models"), NSSize(width: 660, height: 700), ModelsView(m: .shared)) }
    /// Only changes a model on this Mac; an online provider stays what it is.
    func choose(_ x: AIMode) {
        guard busy.isEmpty else { return }
        i.d.mode = x.rawValue; notice = ""
        guard i.provider == .llm || i.provider == .server else { return }
        Task { @MainActor in
            if models.isEmpty { await fill() }
            guard let p = OpenModel.pick(x, models, own: i.d.modeModels[x.rawValue]) else { notice = L("No model for this yet; your current model stays on."); return }
            if p.key.isEmpty ? i.d.models["server"] != p.id : active() != p.key { use(p) }
        }
    }
}
struct ModelsView: View {
    @ObservedObject var m: BenchmarkModel
    @ObservedObject var i = AppSettings.shared
    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) { ForEach(AIMode.allCases) { card($0) } }
                if !m.models.isEmpty {
                    Picker(L("Model for this mode"), selection: Binding(get: { i.d.modeModels[m.mode.rawValue] ?? "" }, set: { i.d.modeModels[m.mode.rawValue] = $0.isEmpty ? nil : $0; m.choose(m.mode) })) {
                        Text(OpenModel.pick(m.mode, m.models, own: nil).map { L("Automatic: \($0.name)") } ?? L("Automatic: your current model")).tag(""); ForEach(m.models) { Text(verbatim: $0.name).tag($0.id) }
                    }
                }
            } header: { Text(L("What are you going to do?")) } footer: { Text(!m.busy.isEmpty ? m.busy : !m.notice.isEmpty ? m.notice : i.provider?.cloud == true ? L("You use an online provider; the mode only changes the way of working.") : L("Only one model runs at a time.")).foregroundStyle(.secondary) }.disabled(!m.busy.isEmpty)
            Section {
                ForEach(AIMode.allCases) { x in if let o = OpenModel.advised(x, memory: Bench.memory) { LabeledContent { status(o) } label: { VStack(alignment: .leading, spacing: 1) { Text(x.title); Text(verbatim: o.name).font(.caption).foregroundStyle(.secondary) } } } }
            } header: { Text(L("Recommended for this Mac (\(Bench.memory) GB)")) } footer: { Text(L("Download a model with the program that runs your models, and choose that program in Settings > AI.")).foregroundStyle(.secondary) }
            Section {
                ForEach(OpenModel.all) { o in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) { Text(verbatim: o.name).fontWeight(.medium); ForEach(o.modes) { Image(systemName: $0.icon).font(.caption).foregroundStyle(.secondary).help($0.title).accessibilityLabel($0.title) } }
                            Text(verbatim: "\(String(format: "%.1f", o.size)) GB · \(L("Mac with \(o.memory) GB or more")) · \(o.license)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(); status(o)
                    }.opacity(o.memory <= Bench.memory ? 1 : 0.55)
                }
            } header: { Text(L("Open models that can use tools")) } footer: { Text(L("Checked on 23 December 2026. Memory is our estimate. Which one works best for you is what the AI benchmark measures.")).foregroundStyle(.secondary) }
        }.formStyle(.grouped).frame(minWidth: 520, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
    }
    func card(_ x: AIMode) -> some View {
        let on = m.mode == x
        return Button { m.choose(x) } label: {
            HStack(spacing: 10) { Image(systemName: x.icon).font(.system(size: 16, weight: .semibold)).frame(width: 24); VStack(alignment: .leading, spacing: 1) { Text(x.title).fontWeight(.semibold); Text(x.explanation).font(.caption).opacity(0.75) }; Spacer(minLength: 0) }
                .foregroundStyle(on ? Color.white : .primary).padding(10).frame(maxWidth: .infinity, minHeight: 50).background(on ? Color.accentColor : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    @ViewBuilder func status(_ o: OpenModel) -> some View {
        if m.models.contains(where: { o.matches($0.id) }) { Label(L("You have this"), systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
        else if o.memory > Bench.memory { Text(L("Too large")).foregroundStyle(.secondary) } else if let u = URL(string: "https://huggingface.co/\(o.repo)") { Link(L("View"), destination: u) }
    }
}
func modelsTest() -> [(String, Bool)] {
    func b(_ s: String) -> BenchModel { BenchModel(id: s, name: s, key: "") }
    let e4b = b("mlx-community/gemma-4-e4b-it-4bit"), her = b("Kounsokiri/gemma-4-E4B-it-heretic-mlx-4Bit"), orn = b("ornith-1.5:9b"), q = OpenModel.all.first { $0.name == "Qwen3.5 4B" }!
    return [("models: every mode has one from 16 GB", AIMode.allCases.allSatisfy { OpenModel.advised($0, memory: 16) != nil } && OpenModel.advised(.coding, memory: 16)?.repo == OpenModel.ornith9 && OpenModel.advised(.coding, memory: 8)?.name == "Qwen3.5 4B"),
            ("models: recognised under any name", OpenModel.all.allSatisfy { $0.matches($0.repo) } && OpenModel.pick(.coding, [e4b, orn], own: nil) == orn && !q.matches("mlx-community/Qwen3.5-14B-4bit") && !q.matches("Qwen3.5-9B-MLX-4bit")),
            ("models: uncensored only in its own mode", OpenModel.pick(.everyday, [her, e4b], own: nil) == e4b && OpenModel.pick(.open, [e4b, her], own: nil) == her && OpenModel.pick(.everyday, [her], own: nil) == nil),
            ("models: your own choice wins, also when it is gone", OpenModel.pick(.coding, [e4b, orn], own: e4b.id) == e4b && OpenModel.pick(.coding, [orn], own: "gone") == orn && OpenModel.pick(.coding, [e4b], own: nil) == nil),
            ("models: a repo appears once", Set(OpenModel.all.map(\.repo)).count == OpenModel.all.count)]
}
