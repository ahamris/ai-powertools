import Foundation
#if arch(arm64)
import FoundationModels
#endif

/// The model that is part of macOS itself (Apple Intelligence). Runs on this Mac only; Apple's online variant is deliberately not used.
/// The engine keeps the conversation and runs the tools; this file only calls the model.
final class AppleAI {
    enum Mode { case done, disabled, loading, unavailable }
    static var mode: Mode {
        #if arch(arm64)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .done
            case .unavailable(.appleIntelligenceNotEnabled): return .disabled
            case .unavailable(.modelNotReady): return .loading
            default: return .unavailable
            }
        }
        #endif
        return .unavailable
    }
    private var todo: Task<Void, Never>?, wait: [Int: CheckedContinuation<String, Never>] = [:], follow = 0
    func stop() { todo?.cancel(); todo = nil; let w = wait; wait = [:]; w.values.forEach { $0.resume(returning: "") } }
    func outcome(_ id: Int, _ t: String) { wait.removeValue(forKey: id)?.resume(returning: t) }

    /// Request from the engine: system text, conversation and tools. Answers in chunks through `send`.
    func begin(_ j: [String: Any], _ send: @escaping ([String: Any]) -> Void) {
        stop()
        let nr = j["nr"] as? Int ?? 0
        func notify(_ s: String, _ d: [String: Any] = [:]) { send(d.merging(["t": "apple", "nr": nr, "kind": s]) { $1 }) }
        #if arch(arm64)
        if #available(macOS 26.0, *) {
            todo = Task { @MainActor [weak self] in
                do {
                    let tools = try (j["tools"] as? [[String: Any]] ?? []).compactMap { $0["function"] as? [String: Any] }.map { f in
                        try AppleTool(f) { n, a in
                            await withCheckedContinuation { c in
                                DispatchQueue.main.async {
                                    guard let s = self, s.todo != nil else { return c.resume(returning: "") }
                                    s.follow += 1; s.wait[s.follow] = c; notify("tool", ["id": s.follow, "name": n, "args": a])
                                }
                            }
                        }
                    }
                    let (earlier, ask) = Self.splits(j["messages"] as? [[String: Any]] ?? [])
                    func part(_ t: String) -> [Transcript.Segment] { [.text(Transcript.TextSegment(content: t))] }
                    var e: [Transcript.Entry] = [.instructions(Transcript.Instructions(segments: part(j["system"] as? String ?? ""), toolDefinitions: tools.map { Transcript.ToolDefinition(tool: $0) }))]
                    for (role, t) in earlier { e.append(role == "user" ? .prompt(Transcript.Prompt(segments: part(t))) : .response(Transcript.Response(assetIDs: [], segments: part(t)))) }
                    let s = LanguageModelSession(model: .default, tools: tools, transcript: Transcript(entries: e))
                    var already = ""
                    for try await d in s.streamResponse(to: ask, options: GenerationOptions(temperature: 0.4)) {
                        if Task.isCancelled { return }
                        let n = Self.new(already, d.content); if !n.isEmpty { already = d.content; notify("chunk", ["text": n]) }
                    }
                    if !Task.isCancelled { notify("done") }
                } catch { if !Task.isCancelled { notify("error", ["text": Self.problem("\(error)", error.localizedDescription)]) } }
            }
            return
        }
        #endif
        notify("error", ["text": L("Apple Intelligence is not available on this Mac.")])
    }
    /// Earlier questions and answers, plus the current question. What tools already found after that question goes along as text.
    static func splits(_ b: [[String: Any]]) -> ([(String, String)], String) {
        guard let i = b.lastIndex(where: { $0["role"] as? String == "user" }) else { return ([], "") }
        func t(_ m: [String: Any]) -> String { m["content"] as? String ?? "" }
        let earlier = b[..<i].compactMap { m -> (String, String)? in let r = m["role"] as? String ?? ""; return ["user", "assistant"].contains(r) && !t(m).isEmpty ? (r, t(m)) : nil }
        let found = b[(i + 1)...].filter { $0["role"] as? String == "tool" }.map(t).filter { !$0.isEmpty }
        return (earlier, t(b[i]) + (found.isEmpty ? "" : "\n\n[Information found]\n" + found.joined(separator: "\n")))
    }
    static func new(_ already: String, _ now: String) -> String { now.hasPrefix(already) ? String(now.dropFirst(already.count)) : "" }
    static func problem(_ e: String, _ readable: String) -> String {
        let k = e.lowercased()
        if k.contains("contextwindow") || k.contains("contextsize") { return L("This is too long for Apple's model. Start a new conversation or choose another model.") }
        if k.contains("guardrail") || k.contains("refusal") { return L("Apple's model will not answer this question. Rephrase it or choose another model.") }
        if k.contains("assetsunavailable") { return L("macOS is still preparing the model. Try again later.") }
        return readable
    }
}
#if arch(arm64)
@available(macOS 26.0, *) struct AppleTool: Tool {
    typealias Arguments = GeneratedContent
    let name: String, description: String, parameters: GenerationSchema, perform: (String, String) async -> String
    init(_ f: [String: Any], _ d: @escaping (String, String) async -> String) throws {
        name = f["name"] as? String ?? ""; description = f["description"] as? String ?? ""; perform = d
        let p = (f["parameters"] as? [String: Any])?["properties"] as? [String: [String: Any]] ?? [:]
        parameters = try GenerationSchema(root: DynamicGenerationSchema(name: name, properties: p.keys.sorted().map { .init(name: $0, description: p[$0]?["description"] as? String, schema: DynamicGenerationSchema(type: String.self)) }), dependencies: [])
    }
    func call(arguments a: GeneratedContent) async throws -> String { await perform(name, a.jsonString) }
}
#endif
func appleTest() -> [(String, Bool)] {
    let (e, v) = AppleAI.splits([["role": "user", "content": "a"], ["role": "assistant", "content": ""], ["role": "tool", "content": "x"], ["role": "assistant", "content": "b"], ["role": "user", "content": "c"], ["role": "tool", "content": "found"]])
    return [("apple: split conversation", e.map(\.1) == ["a", "b"] && v == "c\n\n[Information found]\nfound"), ("apple: only new text", AppleAI.new("Hal", "Hallo") == "lo" && AppleAI.new("x", "Hallo").isEmpty)]
}
