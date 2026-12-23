import AppKit
import CryptoKit
import SwiftUI

// Encrypted backup to any S3-compatible storage, done by restic (BSD licence). The storage only ever sees encrypted data.
struct BackupSettings: Codable, Equatable {
    var url = "", bucket = "ai-powertools-backup", region = "", key = "", server = "", ready = false, daily = false
    var folders = ["~/Documents", "~/Desktop"]
    var repository: String { "s3:" + url.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/" + bucket }
    var problem: String? {
        guard let u = URL(string: url.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(u.scheme ?? ""), u.host?.isEmpty == false, u.user == nil else { return L("Enter the full address, for example http://192.168.1.10:9000.") }
        if bucket.range(of: "^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", options: .regularExpression) == nil { return L("A bucket name has 3 to 63 lowercase letters, digits, dots or hyphens.") }
        return key.isEmpty ? L("Enter the access key.") : nil
    }
}
struct Snapshot: Identifiable, Equatable { let id: String, date: Date, folders: [String] }

struct Restic {
    static let version = "0.20.0"
    static let sums = ["arm64": "0962c515acd9fb6937a658e9d8505200f72a6a0c6a2d334c0290b8002377dfb7", "amd64": "21f0070ef2bc6f3da2e33c070628e3e026e5237ba5fcddb1f9e0e8cabdd809d5"]
    static let path = AppSettings.map + "/bin/restic-\(version)", tag = "ai-powertools"
    static let host = "ai-powertools-" + (UserDefaults.standard.string(forKey: "backupHost") ?? { let h = String(UUID().uuidString.prefix(8)).lowercased(); UserDefaults.standard.set(h, forKey: "backupHost"); return h }())
    #if arch(arm64)
    static let arch = "arm64"
    #else
    static let arch = "amd64"
    #endif
    /// Downloads the fixed version once and only accepts the exact file this app was made with.
    static func install() async throws {
        guard !FileManager.default.isExecutableFile(atPath: path) else { return }
        let (data, r) = try await URLSession.shared.data(from: URL(string: "https://github.com/restic/restic/releases/download/v\(version)/restic_\(version)_darwin_\(arch).bz2")!)
        guard (r as? HTTPURLResponse)?.statusCode == 200, verified(data) else { throw Problem(L("The backup program could not be downloaded safely. Try again later.")) }
        let u = URL(fileURLWithPath: path), z = u.appendingPathExtension("bz2")
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: z)
        guard run("/usr/bin/bunzip2", ["-f", z.path]).code == 0 else { throw Problem(L("The backup program could not be unpacked.")) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }
    static func verified(_ d: Data, _ sum: String = sums[arch]!) -> Bool { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() == sum }
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    let settings: BackupSettings, secret: String, password: String
    var started: (Process) -> Void = { _ in }
    /// The secrets go through the environment, so they are not visible in the process list.
    var environment: [String: String] {
        var e = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("AWS_") && !$0.key.hasPrefix("RESTIC_") }
        e["RESTIC_REPOSITORY"] = settings.repository; e["RESTIC_PASSWORD"] = password; e["RESTIC_CACHE_DIR"] = NSHomeDirectory() + "/Library/Caches/AI PowerTools/restic"
        e["AWS_ACCESS_KEY_ID"] = settings.key; e["AWS_SECRET_ACCESS_KEY"] = secret
        if !settings.region.isEmpty { e["AWS_DEFAULT_REGION"] = settings.region }
        return e
    }
    @discardableResult func exec(_ args: [String], impatient: Bool = false, line: ([String: Any]) -> Void = { _ in }) -> (code: Int32, out: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: Self.path); p.arguments = args; p.environment = environment; p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (127, error.localizedDescription) }
        started(p)
        var rest = Data(), out = "", retries = 0
        while case let d = pipe.fileHandleForReading.availableData, !d.isEmpty {
            rest.append(d)
            while let n = rest.firstIndex(of: 10) {
                let l = rest[rest.startIndex..<n]; rest = Data(rest[rest.index(after: n)...])
                let j = l.first == 123 ? (try? JSONSerialization.jsonObject(with: l)) as? [String: Any] : nil
                if let j { line(j) }
                // restic keeps trying for 15 minutes, even with a wrong key. While someone waits, twice is enough.
                if impatient, j == nil, String(decoding: l, as: UTF8.self).contains("returned error, retrying") { retries += 1; if retries == 2 { p.terminate() } }
                if j?["message_type"] as? String != "status", out.utf8.count < 2_000_000 { out += String(decoding: l, as: UTF8.self) + "\n" }
            }
        }
        out += String(decoding: rest, as: UTF8.self); p.waitUntilExit()
        return (retries >= 2 ? -1 : p.terminationStatus, out)
    }
    static func explain(_ r: (code: Int32, out: String)) -> String {
        let o = r.out.lowercased()
        if r.code == 12 || o.contains("wrong password") { return L("This storage already has a backup with another recovery key. Enter that key below.") }
        if r.code == 11 { return L("Another backup is still running on this storage. Try again later.") }
        if ["signaturedoesnotmatch", "invalidaccesskey", "access denied", "accessdenied", "signature we calculated", "access key id you provided"].contains(where: o.contains) { return L("The storage refuses these keys. Check the access key and the secret key.") }
        if ["connection refused", "no such host", "i/o timeout", "no route to host", "network is unreachable", "deadline exceeded"].contains(where: o.contains) { return L("The storage cannot be reached. Check the address and your network.") }
        if o.contains("bucket does not exist") || r.code == 10 { return L("The backup is no longer on this storage. Connect again to start a new one.") }
        return r.out.split(separator: "\n").last.map { String($0.prefix(200)) } ?? L("Something went wrong.")
    }
    /// Opens the backup on the storage, or creates it. Never overwrites an existing one.
    func connect(create: Bool = true) -> String? {
        let r = exec(["cat", "config", "--quiet"], impatient: true)
        if r.code == 0 { return nil }
        let o = r.out.lowercased(), noBucket = o.contains("bucket does not exist") || o.contains("nosuchbucket")
        guard create, r.code == 10 || noBucket else { return Self.explain(r) }
        let n = exec(["init", "--quiet"], impatient: true); return n.code == 0 ? nil : Self.explain(n)
    }
    static let excludes = ["node_modules", ".DS_Store", ".Trash", ".venv"]
    func backup(_ folders: [String], progress: @escaping (Double) -> Void) -> (files: Int, added: Double, skipped: Bool, problem: String?) {
        let there = folders.map { ($0 as NSString).expandingTildeInPath }.filter { FileManager.default.fileExists(atPath: $0) }
        guard !there.isEmpty else { return (0, 0, false, L("None of the chosen folders exists.")) }
        if let e = connect(create: false) { return (0, 0, false, e) }
        var files = 0, added = 0.0
        let r = exec(["backup", "--json", "--tag", Self.tag, "--host", Self.host, "--exclude-caches", "--exclude-cloud-files", "--retry-lock", "2m"] + Self.excludes.flatMap { ["--exclude", $0] } + ["--"] + there) { j in
            switch j["message_type"] as? String {
            case "status"?: progress(j["percent_done"] as? Double ?? 0)
            case "summary"?: files = j["total_files_processed"] as? Int ?? 0; added = (j["data_added_packed"] as? NSNumber ?? j["data_added"] as? NSNumber)?.doubleValue ?? 0
            default: break
            }
        }
        // Code 3: the backup exists, but some files could not be read.
        return (files, added, r.code == 3, r.code == 0 || r.code == 3 ? nil : Self.explain(r))
    }
    /// Keeps 7 days, 5 weeks and 12 months. Only touches backups this app made on this Mac.
    func tidy() -> String? { let r = exec(["forget", "--quiet", "--tag", Self.tag, "--host", Self.host, "--group-by", "host", "--keep-daily", "7", "--keep-weekly", "5", "--keep-monthly", "12", "--prune"]); return r.code == 0 ? nil : Self.explain(r) }
    func snapshots() -> [Snapshot] { let r = exec(["snapshots", "--json", "--no-lock"]); return r.code == 0 ? Self.parse(r.out) : [] }
    static func parse(_ s: String) -> [Snapshot] {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
        return ((try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [[String: Any]] ?? []).compactMap { j in
            guard let id = j["id"] as? String, let t = (j["time"] as? String)?.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression), let d = f.date(from: t) else { return nil }
            return Snapshot(id: id, date: d, folders: j["paths"] as? [String] ?? [])
        }.sorted { $0.date > $1.date }
    }
    func restore(_ id: String, to folder: String) -> String? { let r = exec(["restore", id, "--target", folder, "--quiet"]); return r.code == 0 ? nil : Self.explain(r) }
    func verify() -> String? { let r = exec(["check", "--read-data-subset=5%", "--quiet"]); return r.code == 0 ? nil : Self.explain(r) }
}

/// Sets up RustFS (S3-compatible storage, Apache-2.0) with Docker on a server of the user.
enum RustFS {
    static let image = "rustfs/rustfs:1.1.0"
    static func valid(_ s: String) -> Bool { s.range(of: #"^([A-Za-z0-9_][A-Za-z0-9._-]*@)?[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$"#, options: .regularExpression) != nil }
    static func address(_ server: String) -> String { "http://\(server.split(separator: "@").last ?? ""):9000" }
    static func random(_ n: Int) -> String { let a = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"); var g = SystemRandomNumberGenerator(); return String((0..<n).map { _ in a.randomElement(using: &g)! }) }
    /// Creates its own container and volume, and stops when they already exist.
    static func script(key: String, secret: String) -> String { """
    set -eu
    command -v docker >/dev/null 2>&1 || { echo "Docker is not installed."; exit 20; }
    docker info >/dev/null 2>&1 || { echo "This user may not use Docker, or Docker is not running."; exit 21; }
    if docker container inspect aipt-rustfs >/dev/null 2>&1; then echo "aipt-rustfs already exists."; exit 22; fi
    umask 077; mkdir -p "$HOME/.aipt-rustfs"
    cat > "$HOME/.aipt-rustfs/env" <<'AIPT'
    RUSTFS_VOLUMES=/data
    RUSTFS_ADDRESS=0.0.0.0:9000
    RUSTFS_CONSOLE_ENABLE=false
    RUSTFS_ACCESS_KEY=\(key)
    RUSTFS_SECRET_KEY=\(secret)
    AIPT
    docker volume create aipt-rustfs-data >/dev/null
    docker run --rm --network none -v aipt-rustfs-data:/data alpine:3.24 chown -R 10001:10001 /data
    docker run -d --name aipt-rustfs --restart unless-stopped --security-opt no-new-privileges:true -p 9000:9000 --env-file "$HOME/.aipt-rustfs/env" -v aipt-rustfs-data:/data \(image) >/dev/null || { docker rm -f aipt-rustfs >/dev/null 2>&1; echo "RustFS could not start. Is port 9000 in use?"; exit 23; }
    echo "RustFS is running on port 9000."
    """ }
    static func install(_ server: String, key: String, secret: String) -> String? {
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "--", server, "sh -s"]
        p.standardInput = i; p.standardOutput = o; p.standardError = o
        do { try p.run() } catch { return error.localizedDescription }
        try? i.fileHandleForWriting.write(contentsOf: Data(script(key: key, secret: secret).utf8)); try? i.fileHandleForWriting.close()
        let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        switch p.terminationStatus {
        case 0: return nil
        case 20: return L("Docker is not installed on this server.")
        case 21: return L("This user may not use Docker, or Docker is not running.")
        case 22: return L("RustFS was already set up here. Fill in its address and keys above; they are on the server in ~/.aipt-rustfs/env.")
        case 23: return L("RustFS could not start. Port 9000 may be in use.")
        case 255: return L("Could not sign in to the server. First run this once in Terminal, with an SSH key: ssh \(server)")
        default: return t.split(separator: "\n").last.map { String($0.prefix(200)) } ?? L("Something went wrong.")
        }
    }
}

final class BackupModel: ObservableObject {
    static let shared = BackupModel()
    @Published var secret = ""
    @Published var recovery = ""
    @Published var notice = ""
    @Published var problem = false
    @Published var busy = ""
    @Published var progress = 0.0
    @Published var snapshots: [Snapshot] = []
    @Published var chosen = ""
    @Published var showKey = false
    let i = AppSettings.shared
    private var process: Process?, schedule: NSBackgroundActivityScheduler?
    private let work = DispatchQueue(label: "aipt.backup", qos: .utility)
    static var last: Date? { UserDefaults.standard.object(forKey: "backupLast") as? Date }
    static var failed: String? { UserDefaults.standard.string(forKey: "backupProblem") }
    private func say(_ s: String, bad: Bool = false) { notice = s; problem = bad }
    private func restic(_ password: String? = nil) -> Restic? {
        guard let s = secret.isEmpty ? APIKeyStore.read("backup-s3") : secret, let p = password ?? APIKeyStore.read("backup-recovery") else { return nil }
        return Restic(settings: i.d.backup, secret: s, password: p) { p in DispatchQueue.main.async { self.process = p } }
    }
    private func perform(_ title: String, _ job: @escaping () -> () -> Void) {
        guard busy.isEmpty else { return }
        busy = title; progress = 0; say("")
        work.async { let end = job(); DispatchQueue.main.async { self.busy = ""; self.process = nil; end() } }
    }
    func connect() {
        if let p = i.d.backup.problem { return say(p, bad: true) }
        secret = secret.trimmingCharacters(in: .whitespacesAndNewlines); recovery = recovery.trimmingCharacters(in: .whitespacesAndNewlines)
        // An existing key always wins; a new one is only made when there is none yet.
        let password = !recovery.isEmpty ? recovery : APIKeyStore.read("backup-recovery") ?? RustFS.random(32)
        guard let r = restic(password) else { return say(L("Enter the secret key."), bad: true) }
        guard busy.isEmpty else { return }
        busy = L("Connecting…"); say("")
        Task { @MainActor in
            do { try await Restic.install() } catch { busy = ""; return say(error.localizedDescription, bad: true) }
            busy = ""
            perform(L("Connecting…")) {
                // Stored before the backup is created: a backup without its key would be worthless.
                let old = APIKeyStore.read("backup-recovery"), kept = APIKeyStore.assign("backup-recovery", password) && APIKeyStore.assign("backup-s3", r.secret)
                let e = kept ? r.connect() : L("Could not save to the Keychain.")
                if e != nil, old != password { _ = APIKeyStore.assign("backup-recovery", old ?? "") }
                let l = e == nil ? r.snapshots() : []
                return {
                    if let e { return self.say(e, bad: true) }
                    self.i.d.backup.ready = true; self.secret = ""; self.recovery = ""; self.snapshots = l; self.chosen = l.first?.id ?? ""; self.showKey = true; self.say(L("Connected.")); self.reschedule()
                }
            }
        }
    }
    func backUp() {
        guard i.d.backup.ready, let r = restic() else { return }
        let folders = i.d.backup.folders
        perform(L("Backing up…")) {
            let awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .suddenTerminationDisabled], reason: "Backup"); defer { ProcessInfo.processInfo.endActivity(awake) }
            let b = r.backup(folders) { p in DispatchQueue.main.async { self.progress = p } }
            let t = b.problem == nil ? r.tidy() : nil, l = b.problem == nil ? r.snapshots() : []
            logLine("backup: \(b.files) files, \(bytes(b.added)) sent, incomplete \(b.skipped), problem \(b.problem != nil), tidy \(t == nil)")
            return {
                UserDefaults.standard.set(b.problem, forKey: "backupProblem")
                if let e = b.problem { return self.say(e, bad: true) }
                UserDefaults.standard.set(Date(), forKey: "backupLast"); self.snapshots = l; self.chosen = l.first?.id ?? ""
                self.say(L("\(b.files) files are safe, \(bytes(b.added)) sent.") + (b.skipped ? " " + L("Some files could not be read. Allow access in Privacy > Full Disk Access.") : "") + (t == nil ? "" : " " + L("Old backups could not be tidied up.")), bad: b.skipped || t != nil)
            }
        }
    }
    func verify() { guard let r = restic() else { return }; perform(L("Checking…")) { let e = r.verify(); return { self.say(e ?? L("The backup is intact."), bad: e != nil) } } }
    func load() { guard i.d.backup.ready, busy.isEmpty, let r = restic() else { return }; perform(L("Loading…")) { let l = r.snapshots(); return { self.snapshots = l; if !l.contains(where: { $0.id == self.chosen }) { self.chosen = l.first?.id ?? "" } } } }
    func restore() {
        guard let s = snapshots.first(where: { $0.id == chosen }), let r = restic() else { return }
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = L("Restore here")
        guard p.runModal() == .OK, let u = p.url else { return }
        // Always a new folder, so nothing is overwritten.
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; let target = u.appendingPathComponent(L("Restored \(f.string(from: Date()))"))
        perform(L("Restoring…")) { let e = r.restore(s.id, to: target.path); return { self.say(e ?? L("Your files are in \(target.lastPathComponent)."), bad: e != nil); if e == nil { NSWorkspace.shared.activateFileViewerSelecting([target]) } } }
    }
    func stop() { process?.terminate() }
    func copyKey() { if let k = APIKeyStore.read("backup-recovery") { copyText(k); say(L("Recovery key copied. Keep it in a password manager or on paper, not only on this Mac.")) } }
    func addFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true; p.prompt = L("Add")
        if p.runModal() == .OK { for u in p.urls { let n = (u.path as NSString).abbreviatingWithTildeInPath; if !i.d.backup.folders.contains(n) { i.d.backup.folders.append(n) } } }
    }
    private func newKeys() -> Bool {
        i.d.backup.server = i.d.backup.server.trimmingCharacters(in: .whitespaces)
        guard RustFS.valid(i.d.backup.server) else { say(L("Enter the server as name@address, for example admin@192.168.1.10."), bad: true); return false }
        i.d.backup.key = RustFS.random(20); secret = RustFS.random(40); i.d.backup.url = RustFS.address(i.d.backup.server); return true
    }
    func setUpServer() {
        guard busy.isEmpty else { return }
        let old = i.d.backup, s0 = secret; guard newKeys() else { return }
        let a = NSAlert(); a.messageText = L("Set up RustFS on \(i.d.backup.server)?"); a.informativeText = L("This starts a Docker container named aipt-rustfs that restarts by itself and listens on port 9000. Use a server in your own network, not one that is open to the internet.")
        a.addButton(withTitle: L("Set Up")); a.addButton(withTitle: L("Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { i.d.backup = old; secret = s0; return }
        let k = i.d.backup.key, s = secret, server = i.d.backup.server
        perform(L("Setting up RustFS…")) {
            let e = RustFS.install(server, key: k, secret: s); if e == nil { Thread.sleep(forTimeInterval: 8) }
            return { if let e { self.i.d.backup.key = old.key; self.i.d.backup.url = old.url; self.secret = s0; self.say(e, bad: true) } else { self.connect() } }
        }
    }
    func copyScript() { guard newKeys() else { return }; copyText(RustFS.script(key: i.d.backup.key, secret: secret)); say(L("Script copied. Paste it in a terminal on your server, then click Connect.")) }
    /// macOS picks a quiet moment; it only runs while the app is open.
    func reschedule() {
        schedule?.invalidate(); schedule = nil
        guard i.d.backup.ready, i.d.backup.daily else { return }
        let s = NSBackgroundActivityScheduler(identifier: "io.github.ahamris.ai-powertools.backup"); s.repeats = true; s.interval = 4 * 3600; s.qualityOfService = .utility
        s.schedule { end in DispatchQueue.main.async { if Self.due(Self.last) { self.backUp() }; end(.finished) } }
        schedule = s
    }
    static func due(_ last: Date?, _ now: Date = Date()) -> Bool { last.map { now.timeIntervalSince($0) > 20 * 3600 } ?? true }
}

struct BackupView: View {
    @ObservedObject var m: BackupModel
    @ObservedObject var i = AppSettings.shared
    var body: some View {
        VStack(spacing: 0) {
            Form {
                if i.d.backup.ready { status; folders; restore }
                storage
                if !i.d.backup.ready { server }
            }.formStyle(.grouped).disabled(!m.busy.isEmpty)
            Divider()
            HStack(spacing: 10) {
                if !m.busy.isEmpty { ProgressView(value: m.progress > 0 ? m.progress : nil).frame(width: 90).controlSize(.small); Text(m.busy).foregroundStyle(.secondary) }
                else if !m.notice.isEmpty { Label(m.notice, systemImage: m.problem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(m.problem ? .orange : .green).lineLimit(3).textSelection(.enabled) }
                Spacer()
                if !m.busy.isEmpty { Button(L("Stop")) { m.stop() } }
                else if i.d.backup.ready { Button(L("Back Up Now")) { m.backUp() }.keyboardShortcut(.defaultAction) }
                else { Button(L("Connect")) { m.connect() }.keyboardShortcut(.defaultAction) }
            }.padding(14)
        }.frame(minWidth: 480, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
    }
    var status: some View {
        Section {
            LabeledContent(L("Last backup"), value: BackupModel.last?.formatted(date: .abbreviated, time: .shortened) ?? L("Never"))
            Toggle(L("Back up every day"), isOn: Binding(get: { i.d.backup.daily }, set: { i.d.backup.daily = $0; m.reschedule() }))
            LabeledContent(L("Recovery key")) { Button(L("Copy")) { m.copyKey() } }
        } footer: { Text(L("Without the recovery key nobody can open the backup, not even you on a new Mac. Keep it somewhere else too.")).foregroundStyle(m.showKey ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)) }
    }
    var folders: some View {
        Section {
            ForEach(i.d.backup.folders, id: \.self) { f in HStack { Label(f, systemImage: "folder"); Spacer(); Button { i.d.backup.folders.removeAll { $0 == f } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).accessibilityLabel(L("Remove \(f)")) } }
            Button(L("Add folder…")) { m.addFolder() }
        } header: { Text(L("Folders")) } footer: { Text(L("Files that are only in iCloud, caches and node_modules are skipped. Kept: 7 days, 5 weeks and 12 months.")).foregroundStyle(.secondary) }
    }
    var restore: some View {
        Section(L("Restore")) {
            if m.snapshots.isEmpty { LabeledContent(L("No backups loaded")) { Button(L("Show backups")) { m.load() } } }
            else { Picker(L("Backup"), selection: $m.chosen) { ForEach(m.snapshots) { Text($0.date.formatted(date: .abbreviated, time: .shortened)).tag($0.id) } } }
            HStack { Button(L("Restore to a folder…")) { m.restore() }.disabled(m.chosen.isEmpty); Button(L("Check backup")) { m.verify() } }
        }
    }
    var storage: some View {
        Section {
            TextField(L("Address"), text: $i.d.backup.url, prompt: Text(verbatim: "http://192.168.1.10:9000"))
            TextField("Bucket", text: $i.d.backup.bucket)
            TextField(L("Region (optional)"), text: $i.d.backup.region)
            TextField(L("Access key"), text: $i.d.backup.key)
            SecureField(L("Secret key"), text: $m.secret, prompt: Text(i.d.backup.ready ? L("In your Keychain") : ""))
            SecureField(L("Recovery key"), text: $m.recovery, prompt: Text(L("Only for an existing backup")))
            if i.d.backup.ready { Button(L("Connect again")) { m.connect() } }
        } header: { Text(L("S3 storage")) } footer: { Text(L("Works with RustFS, MinIO, Garage, Backblaze B2, Cloudflare R2, Amazon S3 and others. Your files are encrypted on this Mac before they are sent.")).foregroundStyle(.secondary) }
    }
    var server: some View {
        Section {
            TextField("Server", text: $i.d.backup.server, prompt: Text(verbatim: "admin@192.168.1.10"))
            HStack { Button(L("Set up RustFS…")) { m.setUpServer() }; Button(L("Copy script")) { m.copyScript() } }
        } header: { Text(L("No storage yet? Use your own server")) } footer: { Text(L("Installs RustFS with Docker over SSH and fills in everything above. A backup in the same building does not protect against fire or theft.")).foregroundStyle(.secondary) }
    }
}
/// One ordinary window per tool: resizable, and it remembers its size.
final class ToolWindow {
    static var all: [String: NSWindow] = [:]
    static func show<V: View>(_ id: String, _ title: String, _ size: NSSize, _ view: @autoclosure () -> V) {
        let w = all[id] ?? {
            let c = NSHostingController(rootView: view()); c.sizingOptions = .minSize
            let w = NSWindow(contentViewController: c); w.title = title; w.styleMask = [.titled, .closable, .miniaturizable, .resizable]; w.isReleasedWhenClosed = false
            w.setContentSize(size); w.center(); w.setFrameAutosaveName("window-" + id); all[id] = w; return w
        }()
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
    }
}
func backupTest() -> [(String, Bool)] {
    var b = BackupSettings(); b.url = "http://10.0.0.2:9000/"; b.key = "k"
    var bad = b; bad.bucket = "../x"; var noURL = b; noURL.url = "10.0.0.2"
    let e = Restic(settings: b, secret: "s3cret", password: "pw").environment
    let l = Restic.parse(#"[{"id":"a","time":"2026-12-01T10:00:00.123456789+01:00","paths":["/x"]},{"id":"b","time":"2026-12-02T10:00:00Z"}]"#)
    let s = RustFS.script(key: "KEY", secret: "SECRET"), now = Date()
    return [("backup: address", b.repository == "s3:http://10.0.0.2:9000/ai-powertools-backup" && b.problem == nil && bad.problem != nil && noURL.problem != nil),
            ("backup: secrets only in the environment", e["RESTIC_PASSWORD"] == "pw" && e["AWS_SECRET_ACCESS_KEY"] == "s3cret" && !b.repository.contains("s3cret")),
            ("backup: changed download is refused", !Restic.verified(Data("x".utf8))), ("backup: newest first", l.map(\.id) == ["b", "a"]),
            ("backup: server name cannot be an option", RustFS.valid("admin@10.0.0.2") && RustFS.valid("nas.local") && !RustFS.valid("-oProxyCommand=x") && !RustFS.valid("a@-x") && !RustFS.valid("a b") && !RustFS.valid("a;b")),
            ("backup: script stops when it exists", s.contains("exit 22") && s.contains("RUSTFS_SECRET_KEY=SECRET\n") && !s.contains("\n    ")),
            ("backup: once a day", BackupModel.due(nil) && BackupModel.due(now.addingTimeInterval(-90000), now) && !BackupModel.due(now.addingTimeInterval(-3600), now))]
}
