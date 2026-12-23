import AVFoundation
import NaturalLanguage
import Speech
import SwiftUI

// Voice, entirely on this Mac: recognition only with requiresOnDeviceRecognition, reading aloud with the macOS voices.
final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Target { case dictation, conversation }
    @Published var listening: Target?
    @Published var speaking = false
    @Published var conversation = false          // voice conversation: listen, answer, read aloud, listen again
    @Published var level = 0.0
    @Published var heard = ""
    var problem: (String) -> Void = { _ in }, text: (String) -> Void = { _ in }, done: (String) -> Void = { _ in }
    private let synth = AVSpeechSynthesizer()
    private var engine: AVAudioEngine?, request: SFSpeechAudioBufferRecognitionRequest?, todo: SFSpeechRecognitionTask?
    private var turn = 0, pinned = "", latest = Date(), timer: Timer?
    private var buffer = "", queue = 0, complete = false, inCode = false

    override init() { super.init(); synth.delegate = self }

    // MARK: Listening
    func listen(_ d: Target) {
        stopListening(); stopSpeaking()
        turn += 1; let b = turn
        listening = d
        SFSpeechRecognizer.requestAuthorization { s in
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                DispatchQueue.main.async {
                    guard b == self.turn, self.listening != nil else { return }      // stopped in the meantime
                    guard mic, s == .authorized else { return self.failed(L("Allow AI PowerTools to use the Microphone and Speech Recognition in System Settings > Privacy & Security.")) }
                    self.begin(b)
                }
            }
        }
    }
    private func failed(_ t: String) { stopAll(); problem(t) }
    private func begin(_ b: Int) {
        guard let h = SFSpeechRecognizer(locale: Self.ownLanguage), h.isAvailable, h.supportsOnDeviceRecognition else {
            return failed(L("On-device speech recognition is not available for your language. Turn on Dictation in System Settings > Keyboard."))
        }
        let e = AVAudioEngine(), r = SFSpeechAudioBufferRecognitionRequest(), f = e.inputNode.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0 else { return failed(L("No microphone found.")) }
        r.requiresOnDeviceRecognition = true; r.shouldReportPartialResults = true; r.addsPunctuation = true
        e.inputNode.installTap(onBus: 0, bufferSize: 2048, format: f) { [weak self] buf, _ in
            r.append(buf)
            guard let p = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
            var sum: Float = 0; for i in 0..<Int(buf.frameLength) { sum += p[i] * p[i] }
            let n = min(Double((sum / Float(buf.frameLength)).squareRoot()) * 12, 1)
            DispatchQueue.main.async { if self?.turn == b { self?.level = n } }
        }
        do { e.prepare(); try e.start() } catch { e.inputNode.removeTap(onBus: 0); return failed(L("Could not start the microphone: \(error.localizedDescription)")) }
        engine = e; request = r; pinned = ""; heard = ""; latest = Date()
        todo = h.recognitionTask(with: r) { [weak self] res, err in
            DispatchQueue.main.async {
                guard let self, self.turn == b else { return }
                if let t = res?.bestTranscription.formattedString, !t.isEmpty { self.new(t) }
                if err != nil || res?.isFinal == true { self.rounded(b, err) }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.turn == b else { return }
            let silent = Date().timeIntervalSince(self.latest)
            if self.listening == .conversation, !self.heard.isEmpty, silent > 1.5 { self.finish() }
            else if silent > (self.listening == .conversation ? 30 : 60) { self.stopAll() }          // never leave the microphone open unnoticed
        }
    }
    /// After a pause, recognition sometimes starts over; what was already there must not disappear.
    static func merge(pinned: String, old: String, new: String) -> String {
        new.count * 2 < old.count && !old.lowercased().hasPrefix(new.lowercased()) ? (pinned.isEmpty ? old : pinned + " " + old) : pinned
    }
    private var raw = ""
    private func new(_ t: String) {
        if t != raw { pinned = Self.merge(pinned: pinned, old: raw, new: t); raw = t; latest = Date() }
        heard = pinned.isEmpty ? t : pinned + " " + t
        text(heard)
    }
    private func rounded(_ b: Int, _ err: Error?) {
        guard turn == b, listening != nil else { return }
        if heard.isEmpty, let err { failed(L("Speech recognition stopped: \(err.localizedDescription)")) } else { finish() }
    }
    func finish() { let t = heard; stopListening(); if !t.isEmpty { done(t) } else { conversation = false } }
    func stopListening() {
        turn += 1; timer?.invalidate(); timer = nil
        if let e = engine { e.stop(); e.inputNode.removeTap(onBus: 0) }
        request?.endAudio(); todo?.cancel(); engine = nil; request = nil; todo = nil
        listening = nil; level = 0; raw = ""
    }

    // MARK: Reading aloud
    func readAloud(_ t: String) { stopListening(); stopSpeaking(); feed(t); finishTurn() }
    /// While writing: speak every complete sentence right away.
    func feed(_ t: String) {
        buffer += t
        let (sentences, rest) = Self.sentences(buffer)
        buffer = rest; sentences.forEach(say)
    }
    func finishTurn() {
        let r = buffer; buffer = ""; if !r.isEmpty { say(r) }
        complete = true; inCode = false; verify()
    }
    static func sentences(_ t: String) -> ([String], String) {
        var out: [String] = [], begin = t.startIndex, i = t.startIndex
        while i < t.endIndex {
            let v = t.index(after: i)
            if t[i] == "\n" || (".!?".contains(t[i]) && v < t.endIndex && t[v].isWhitespace && t.distance(from: begin, to: i) > 3) { out.append(String(t[begin..<v])); begin = v }
            i = v
        }
        return (out, String(t[begin...]))
    }
    static func speakable(_ t: String) -> String {
        t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "link", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*([-*•]|#+)\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[*`_|]"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func say(_ z: String) {
        if z.contains("```") { inCode.toggle(); return }
        let t = Self.speakable(z)
        guard !inCode, t.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        let u = AVSpeechUtterance(string: t); u.voice = Self.voice(Self.language(t))
        queue += 1; speaking = true; synth.speak(u)
    }
    static let ownLanguage = Locale(identifier: Locale.preferredLanguages.first ?? "en-US")
    /// Chooses between the user's languages and English; the first language when in doubt.
    static func language(_ t: String, _ languages: [String] = Locale.preferredLanguages) -> String {
        let k = languages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }, firstOne = k.first ?? "en"
        guard t.count >= 20 else { return firstOne }
        let r = NLLanguageRecognizer(); r.languageConstraints = Set(k + ["en"]).map { NLLanguage($0) }; r.processString(t)
        guard let d = r.dominantLanguage, (r.languageHypotheses(withMaximum: 1)[d] ?? 0) > 0.8 else { return firstOne }
        return d.rawValue
    }
    static func voice(_ language: String) -> AVSpeechSynthesisVoice? {
        let preferred = Locale.preferredLanguages.first { $0.hasPrefix(language) } ?? (language == "en" ? "en-US" : language)
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .max { ($0.quality.rawValue, $0.language == preferred ? 1 : 0) < ($1.quality.rawValue, $1.language == preferred ? 1 : 0) } ?? AVSpeechSynthesisVoice(language: preferred)
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { DispatchQueue.main.async { if self.queue > 0 { self.queue -= 1; self.verify() } } }
    private func verify() {
        guard complete, queue == 0 else { return }
        complete = false; speaking = false
        if conversation { listen(.conversation) }
    }
    func stopSpeaking() { buffer = ""; queue = 0; complete = false; inCode = false; speaking = false; synth.stopSpeaking(at: .immediate) }
    func stopAll() { conversation = false; stopListening(); stopSpeaking() }
}

func voiceTest() -> [(String, Bool)] {
    let z = Voice.sentences("Hallo daar. Versie 1.4 is er! En nog")
    return [("voice: split sentences", z.0 == ["Hallo daar.", " Versie 1.4 is er!"] && z.1 == " En nog"),
            ("voice: do not read markup aloud", Voice.speakable("- **Kijk** op [de site](https://a.nl) `ls`") == "Kijk op de site ls"),
            ("voice: choose language", Voice.language("Dit is een gewone Nederlandse zin over het weer.", ["nl-NL"]) == "nl" && Voice.language("This is a normal English sentence about the weather.", ["nl-NL"]) == "en" && Voice.language("Ja", ["de-DE"]) == "de"),
            ("voice: Dutch voice", Voice.voice("nl")?.language.hasPrefix("nl") == true),
            ("voice: keep text after a pause", Voice.merge(pinned: "", old: "dit is de eerste zin", new: "en") == "dit is de eerste zin" && Voice.merge(pinned: "", old: "dit is", new: "dit is de") == "")]
}
