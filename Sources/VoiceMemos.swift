import AVFoundation
import AppKit
import Speech
import SwiftUI

struct MemoItem: Identifiable, Equatable { var id: String { url.path }; let url: URL, date: Date, duration: Double; var text: String? }

/// Voice memos as m4a with the transcript next to it as Markdown, in the notes folder.
final class Memos: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var list: [MemoItem] = []
    @Published var isRecording = false { didSet { recording(isRecording) } }
    @Published var seconds = 0
    @Published var levels: [Double] = []
    @Published var playing: String?
    @Published var writing: Set<String> = []
    @Published var problem: String?
    var recording: (Bool) -> Void = { _ in }, beforeRecording: () -> Void = {}
    let map = ["Memos"].map(notesFolder.appendingPathComponent).first { FileManager.default.fileExists(atPath: $0.path) } ?? notesFolder.appendingPathComponent("Memos")
    private var recorder: AVAudioRecorder?, player: AVAudioPlayer?, timer: Timer?, tasks: [String: SFSpeechRecognitionTask] = [:]

    func reload() {
        let f = (try? FileManager.default.contentsOfDirectory(at: map, includingPropertiesForKeys: [.creationDateKey])) ?? []
        list = f.filter { $0.pathExtension == "m4a" && $0 != recorder?.url }.map { u in
            let a = try? AVAudioFile(forReading: u)
            return MemoItem(url: u, date: (try? u.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date(), duration: a.map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0, text: Self.text(u))
        }.sorted { $0.date > $1.date }
    }
    static func text(_ u: URL) -> String? { (try? String(contentsOf: u.deletingPathExtension().appendingPathExtension("md"), encoding: .utf8)).map { $0.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) } }
    func switchTo() { isRecording ? stop() : start() }
    func start() {
        problem = nil; beforeRecording(); player?.stop(); playing = nil
        AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async {
            guard ok else { self.problem = L("Allow access to the microphone in System Settings > Privacy & Security."); return }
            guard !self.isRecording else { return }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            do {
                try FileManager.default.createDirectory(at: self.map, withIntermediateDirectories: true)
                let r = try AVAudioRecorder(url: self.map.appendingPathComponent("Memo \(f.string(from: Date())).m4a"), settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
                r.isMeteringEnabled = true
                guard r.record() else { self.problem = L("Could not record. Is there a microphone?"); return }
                self.recorder = r; self.isRecording = true; self.seconds = 0; self.levels = []
            } catch { self.problem = L("Could not record: \(error.localizedDescription)"); return }
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self, let r = self.recorder else { return }
                r.updateMeters(); self.levels.append(Double(pow(10, r.averagePower(forChannel: 0) / 30))); if self.levels.count > 60 { self.levels.removeFirst() }
                if Int(r.currentTime) != self.seconds { self.seconds = Int(r.currentTime) }
            }
            RunLoop.main.add(t, forMode: .common); self.timer = t
        } }
    }
    func stop() {
        timer?.invalidate(); timer = nil; let u = recorder?.url; recorder?.stop(); recorder = nil; isRecording = false; reload()
        if let m = list.first(where: { $0.url == u }) { writeOut(m) }
    }
    func play(_ m: MemoItem) {
        if playing == m.id { player?.stop(); playing = nil; return }
        do { player = try AVAudioPlayer(contentsOf: m.url); player?.delegate = self; player?.play(); playing = m.id } catch { problem = L("Could not play: \(error.localizedDescription)") }
    }
    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully f: Bool) { DispatchQueue.main.async { if p === self.player { self.playing = nil } } }
    func writeOut(_ m: MemoItem) {
        guard !writing.contains(m.id) else { return }
        writing.insert(m.id); problem = nil
        SFSpeechRecognizer.requestAuthorization { s in DispatchQueue.main.async {
            guard s == .authorized else { return self.done(m, nil, L("Allow Speech Recognition in System Settings > Privacy & Security.")) }
            guard let h = SFSpeechRecognizer(locale: Voice.ownLanguage), h.supportsOnDeviceRecognition else { return self.done(m, nil, L("On-device speech recognition is not available.")) }
            let r = SFSpeechURLRecognitionRequest(url: m.url); r.requiresOnDeviceRecognition = true; r.shouldReportPartialResults = true; r.addsPunctuation = true
            var pinned = "", old = ""
            self.tasks[m.id] = h.recognitionTask(with: r) { res, err in DispatchQueue.main.async {
                guard self.writing.contains(m.id) else { return }
                if let t = res?.bestTranscription.formattedString, !t.isEmpty { pinned = Voice.merge(pinned: pinned, old: old, new: t); old = t }
                let everything = pinned.isEmpty ? old : pinned + " " + old
                if res?.isFinal == true || err != nil { self.done(m, everything.isEmpty ? nil : everything, everything.isEmpty ? L("No speech recognised in this memo.") : nil) }
            } }
        } }
    }
    private func done(_ m: MemoItem, _ t: String?, _ f: String?) {
        writing.remove(m.id); tasks[m.id] = nil; problem = f
        guard let t else { return }
        do { try "# \(m.url.deletingPathExtension().lastPathComponent)\n\n\(t)\n".write(to: m.url.deletingPathExtension().appendingPathExtension("md"), atomically: true, encoding: .utf8) } catch { problem = L("Could not save the text: \(error.localizedDescription)") }
        reload()
    }
    func erase(_ m: MemoItem) {
        if playing == m.id { player?.stop(); playing = nil }
        tasks[m.id]?.cancel(); writing.remove(m.id)
        do { try FileManager.default.trashItem(at: m.url, resultingItemURL: nil) } catch { problem = L("Could not delete: \(error.localizedDescription)"); return }
        let t = m.url.deletingPathExtension().appendingPathExtension("md"); if FileManager.default.fileExists(atPath: t.path) { try? FileManager.default.trashItem(at: t, resultingItemURL: nil) }
        reload()
    }
}
func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
struct MemosView: View {
    @ObservedObject var m: Memos
    let summarise: (MemoItem) -> Void, dismiss: () -> Void
    var body: some View {
        Page(o: .memos, subtitle: L("Record and transcribe, only on this Mac"), dismiss: dismiss) { HeaderButton("folder", L("Open folder")) { try? FileManager.default.createDirectory(at: m.map, withIntermediateDirectories: true); NSWorkspace.shared.open(m.map) } } content: {
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    Button { m.switchTo() } label: { Image(systemName: m.isRecording ? "stop.fill" : "mic.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).frame(width: 54, height: 54).background(Feature.memos.color.gradient, in: Circle()).glass(Circle(), responds: true).contentShape(Circle()) }.buttonStyle(.plain).help(L("Record or stop (⌃⌥M)")).accessibilityLabel(m.isRecording ? L("Stop recording") : L("Start recording"))
                    if m.isRecording {
                        HStack(spacing: 2) { ForEach(Array(m.levels.enumerated()), id: \.offset) { _, n in Capsule().fill(Feature.memos.color).frame(width: 2.5, height: 3 + 34 * min(n, 1)) } }.frame(maxWidth: .infinity, alignment: .trailing).frame(height: 40).clipped()
                        Text(clock(Double(m.seconds))).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                    } else { VStack(alignment: .leading, spacing: 2) { Text(L("New memo")).font(.system(size: 14, weight: .semibold)); Text(L("Keeps running when you close this panel")).font(.system(size: 11)).foregroundStyle(C.dim) }; Spacer() }
                }.padding(12).background(C.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                if let f = m.problem { Text(f).font(.system(size: 12)).foregroundStyle(C.amber).fixedSize(horizontal: false, vertical: true) }
                if m.list.isEmpty, !m.isRecording { EmptyState(icon: "waveform", title: L("No memos yet"), explanation: L("Your memo is transcribed automatically after recording. The assistant can then summarise and find it.")) }
                else { ScrollView { LazyVStack(spacing: 8) { ForEach(m.list) { rowView($0) } } } }
            }.padding(.horizontal, 16).padding(.bottom, 12)
        }
    }
    func rowView(_ i: MemoItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                HeaderButton(m.playing == i.id ? "stop.circle.fill" : "play.circle.fill", m.playing == i.id ? "Stop" : L("Play"), on: true) { m.play(i) }
                Text(i.date.formatted(.dateTime.weekday().day().month().hour().minute().locale(userLocale))).font(.system(size: 13, weight: .medium)); Text(clock(i.duration)).font(.system(size: 11)).foregroundStyle(C.dim).monospacedDigit()
                Spacer()
                if i.text != nil { HeaderButton("sparkles", L("Have the assistant summarise")) { summarise(i) }; HeaderButton("doc.on.doc", L("Copy text")) { copyText(i.text ?? "") } }
                HeaderButton("trash", L("Move to Trash")) { m.erase(i) }
            }
            if m.writing.contains(i.id) { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(L("Transcribing…")) }.font(.system(size: 12)).foregroundStyle(C.dim) }
            else if let t = i.text { Text(t).font(.system(size: 12)).textSelection(.enabled).lineLimit(6).padding(.horizontal, 4) }
            else { Button(L("Transcribe")) { m.writeOut(i) }.controlSize(.small) }
        }.padding(10).background(C.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
