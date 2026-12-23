//! Tools made by the user or the community. A tool is a folder with a `tool.json` and a program, or an MCP server.
//! The user turns each one on; if a file changes afterwards it stays off until it is approved again.
use crate::{l, Cfg};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{BufRead, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::{mpsc, Arc, LazyLock, Mutex};
use std::time::{Duration, Instant};

#[derive(Clone, Debug)]
pub struct Extension { pub id: String, pub hash: String, pub dir: PathBuf, pub data: PathBuf, pub manifest: Value }
/// One function of an extension, the way the model sees it.
#[derive(Clone, Debug)]
pub struct Function { pub name: String, pub tool: String, pub description: String, pub parameters: Value, pub from: Arc<Extension> }

const TIMEOUT: Duration = Duration::from_secs(60);
pub fn folder(c: &Cfg) -> PathBuf { c.map.with_file_name("Tools") }
fn valid(id: &str, n: usize) -> bool { !id.is_empty() && id.len() <= n && id.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-' || c == '_') }

/// Every file counts, with its name. Links are refused: they could point to something that changes unseen.
fn files(dir: &Path, base: &Path, out: &mut Vec<(String, PathBuf)>) -> Result<(), String> {
    for f in std::fs::read_dir(dir).map_err(|e| e.to_string())?.flatten() {
        let (p, t) = (f.path(), f.file_type().map_err(|e| e.to_string())?);
        if f.file_name() == ".DS_Store" || f.file_name() == "__pycache__" { continue; }
        if t.is_symlink() { return Err(l("Links in een toolmap zijn niet toegestaan.", "Links in a tool folder are not allowed.")); }
        if t.is_dir() { files(&p, base, out)?; } else { out.push((p.strip_prefix(base).unwrap_or(&p).display().to_string(), p)); }
        if out.len() > 500 { return Err(l("Te veel bestanden.", "Too many files.")); }
    }
    Ok(())
}
fn hash(dir: &Path) -> Result<String, String> {
    let mut l = vec![]; files(dir, dir, &mut l)?; l.sort();
    let mut p = Command::new("/usr/bin/shasum").args(["-a", "256"]).env("LC_ALL", "C").stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().map_err(|e| e.to_string())?;
    let mut i = p.stdin.take().ok_or("stdin")?;
    for (n, f) in l { let b = std::fs::read(&f).map_err(|e| e.to_string())?; i.write_all(format!("{n}\0{}\0", b.len()).as_bytes()).and_then(|_| i.write_all(&b)).map_err(|e| e.to_string())?; }
    drop(i);
    let o = p.wait_with_output().map_err(|e| e.to_string())?;
    Ok(String::from_utf8_lossy(&o.stdout).split_whitespace().next().unwrap_or("").to_string())
}
fn read(c: &Cfg, dir: &Path) -> Result<Extension, String> {
    let id = dir.file_name().unwrap_or_default().to_string_lossy().to_string();
    let t = std::fs::read_to_string(dir.join("tool.json")).map_err(|_| l("tool.json ontbreekt.", "tool.json is missing."))?;
    let m: Value = serde_json::from_str(&t).map_err(|e| format!("tool.json: {e}"))?;
    let words = |v: &Value| v.as_array().is_some_and(|l| !l.is_empty() && l.iter().all(|x| x.as_str().is_some_and(|s| !s.is_empty())));
    if !valid(&id, 32) || m["id"] != id.as_str() { return Err(l("Het id moet gelijk zijn aan de mapnaam: kleine letters, cijfers en streepjes.", "The id must equal the folder name: lowercase letters, digits and hyphens.")); }
    if m["name"].as_str().is_none_or(|n| n.is_empty()) { return Err(l("name ontbreekt.", "name is missing.")); }
    if words(&m["command"]) == words(&m["mcp"]) { return Err(l("Geef command of mcp op, als lijst.", "Give either command or mcp, as a list.")); }
    if words(&m["command"]) {
        let l0 = m["tools"].as_array().filter(|l| !l.is_empty() && l.len() <= 20).ok_or_else(|| l("tools ontbreekt.", "tools is missing."))?;
        for f in l0 { if !valid(f["name"].as_str().unwrap_or(""), 40) || f["description"].as_str().is_none() || f["parameters"]["type"] != "object" { return Err(format!("tools: {}", l("elke tool heeft name, description en parameters nodig.", "every tool needs name, description and parameters."))); } }
    }
    Ok(Extension { hash: hash(dir)?, data: c.map.with_file_name("Tool data").join(&id), id, dir: dir.to_path_buf(), manifest: m })
}
/// All folders, also broken ones, so the maker sees what is wrong.
pub fn scan(c: &Cfg) -> Value {
    let mut l: Vec<PathBuf> = std::fs::read_dir(folder(c)).into_iter().flatten().flatten().map(|f| f.path()).filter(|p| p.is_dir() && !p.file_name().unwrap_or_default().to_string_lossy().starts_with('.')).collect();
    l.sort();
    json!({"t":"ext","items": l.iter().map(|d| match read(c, d) {
        Ok(x) => json!({"id":x.id,"hash":x.hash,"manifest":x.manifest,"tools": x.manifest["tools"].as_array().map(|l| l.iter().map(|f| f["name"].clone()).collect::<Vec<_>>())}),
        Err(e) => json!({"id":d.file_name().unwrap_or_default().to_string_lossy(),"error":e}) }).collect::<Vec<_>>()})
}
fn access(x: &Extension, k: &str) -> bool { x.manifest["access"][k] == true }
fn paths(c: &Cfg, x: &Extension, k: &str) -> Vec<PathBuf> {
    x.manifest["access"][k].as_array().into_iter().flatten().filter_map(|p| p.as_str()).filter(|p| !p.contains(['"', '\\', '\n'])).map(|p| p.strip_prefix("~/").map(|r| c.home.join(r)).unwrap_or_else(|| p.into())).filter(|p| p.is_absolute() && !p.components().any(|c| c == std::path::Component::ParentDir)).collect()
}
/// Cannot reach the internet and cannot write: then a call needs no approval.
pub fn harmless(x: &Extension) -> bool { !access(x, "network") && !access(x, "full") && x.manifest["mcp"].is_null() && x.manifest["access"]["write"].as_array().is_none_or(|l| l.is_empty()) }

/// Only what the manifest asks for. No personal files, no other apps, no internet unless it says so.
fn profile(c: &Cfg, x: &Extension) -> String {
    let real = |p: &Path| p.canonicalize().unwrap_or_else(|_| p.to_path_buf()).display().to_string().replace(['"', '\\'], "");
    let sub = |l: &[PathBuf]| l.iter().map(|p| format!("(subpath \"{}\")", real(p))).collect::<Vec<_>>().join(" ");
    let (mut reads, writes) = (paths(c, x, "read"), [paths(c, x, "write"), vec![x.data.clone()]].concat());
    reads.extend(writes.clone()); reads.push(x.dir.clone());
    let mach = "com.apple.system.opendirectoryd.libinfo com.apple.system.opendirectoryd.membership com.apple.system.logger com.apple.system.notification_center com.apple.logd com.apple.diagnosticd com.apple.SystemConfiguration.configd com.apple.SystemConfiguration.DNSConfiguration com.apple.trustd com.apple.trustd.agent com.apple.dnssd.service com.apple.networkd com.apple.cfprefsd.agent com.apple.cfprefsd.daemon"
        .split(' ').map(|n| format!("(global-name \"{n}\")")).collect::<Vec<_>>().join(" ");
    format!("(version 1)(allow default)(deny mach-lookup)(allow mach-lookup {mach})(deny appleevent-send)(deny job-creation)(deny signal)(allow signal (target same-sandbox)){}
(deny file-write*)(allow file-write* {} (literal \"/dev/null\") (literal \"/dev/tty\"))
(deny file-read-data (subpath \"{}\") (subpath \"/Volumes\") (subpath \"/private/tmp\") (subpath \"/private/var/folders\"))(allow file-read-data {})",
        if access(x, "network") { "" } else { "(deny network*)" }, sub(&writes), real(&c.home), sub(&reads))
}
fn command(c: &Cfg, x: &Extension, words: &Value) -> Result<Command, String> {
    let w: Vec<&str> = words.as_array().into_iter().flatten().filter_map(|x| x.as_str()).collect();
    let path = format!("/usr/local/bin:/opt/homebrew/bin:{}:/usr/bin:/bin:/usr/sbin:/sbin", c.home.join(".local/bin").display());
    let own = x.dir.join(w[0]);
    let first = if !w[0].starts_with('/') && own.is_file() { own } else if w[0].contains('/') { PathBuf::from(w[0]) } else { std::env::split_paths(&path).map(|p| p.join(w[0])).find(|p| p.is_file()).ok_or_else(|| format!("{}: {}", l("Programma niet gevonden", "Program not found"), w[0]))? };
    std::fs::create_dir_all(x.data.join("tmp")).map_err(|e| e.to_string())?;
    let full = access(x, "full");
    let mut p = if full { Command::new(&first) } else { let mut p = Command::new("/usr/bin/sandbox-exec"); p.args(["-p", &profile(c, x)]).arg(&first); p };
    p.args(&w[1..]).current_dir(&x.dir).env_clear().env("PATH", path).env("LANG", "en_US.UTF-8").env("PYTHONDONTWRITEBYTECODE", "1").env("TMPDIR", x.data.join("tmp")).env("HOME", if full { &c.home } else { &x.data }).env("AIPT_TOOL_DATA", &x.data).env("AIPT_LANG", l("nl", "en"));
    Ok(p)
}

/// What the user turned on, for this question. A changed tool drops out and is reported.
pub fn load(c: &Cfg, on: &Value) -> (Vec<Function>, Vec<String>) {
    let (mut out, mut wrong) = (vec![], vec![]);
    for (id, h) in on.as_object().into_iter().flatten() {
        if !valid(id, 32) { continue; }
        let x = match read(c, &folder(c).join(id)) { Ok(x) if *h == x.hash.as_str() => Arc::new(x), Ok(_) => { wrong.push(format!("{id}: {}", l("gewijzigd; zet de tool opnieuw aan", "changed; turn the tool on again"))); continue } Err(e) => { wrong.push(format!("{id}: {e}")); continue } };
        let list = if x.manifest["mcp"].is_null() { Ok(x.manifest["tools"].clone()) } else { Server::with(c, &x, |s| Ok(s.tools.clone())) };
        match list {
            Err(e) => wrong.push(format!("{id}: {e}")),
            Ok(t) => for f in t.as_array().into_iter().flatten().take(20) {
                let tool = f["name"].as_str().unwrap_or("").to_string();
                let safe: String = tool.chars().map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' }).collect();
                let name: String = format!("x_{id}_{safe}").chars().take(64).collect();
                if tool.is_empty() || out.iter().any(|f: &Function| f.name == name) { continue; }
                let p = if f["parameters"].is_object() { &f["parameters"] } else { &f["inputSchema"] };
                out.push(Function { name, tool, description: f["description"].as_str().unwrap_or("").chars().take(600).collect(), parameters: if p.is_object() { p.clone() } else { json!({"type":"object","properties":{}}) }, from: x.clone() });
            }
        }
    }
    (out, wrong)
}
pub fn call(c: &Cfg, f: &Function, a: &Value, stopped: &dyn Fn() -> bool) -> Result<String, String> {
    if f.from.manifest["mcp"].is_null() { program(c, f, a, stopped) } else { Server::with(c, &f.from, |s| s.call(&f.tool, a, stopped)) }
}
fn collect(mut r: impl Read + Send + 'static) -> mpsc::Receiver<Vec<u8>> {
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || { let mut b = vec![]; let _ = r.by_ref().take(400_000).read_to_end(&mut b); let _ = std::io::copy(&mut r, &mut std::io::sink()); let _ = tx.send(b); });
    rx
}
fn program(c: &Cfg, f: &Function, a: &Value, stopped: &dyn Fn() -> bool) -> Result<String, String> {
    let mut p = command(c, &f.from, &f.from.manifest["command"])?.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(|e| e.to_string())?;
    if let Some(mut i) = p.stdin.take() { let _ = i.write_all(json!({"tool":f.tool,"arguments":a}).to_string().as_bytes()); }
    let (o, e) = (collect(p.stdout.take().ok_or("stdout")?), collect(p.stderr.take().ok_or("stderr")?));
    let begin = Instant::now();
    let done = loop {
        if let Some(s) = p.try_wait().map_err(|e| e.to_string())? { break s; }
        if begin.elapsed() > TIMEOUT || stopped() { let _ = p.kill(); let _ = p.wait(); return Err(l("Gestopt: het duurde te lang of je drukte op stop.", "Stopped: it took too long or you pressed stop.")); }
        std::thread::sleep(Duration::from_millis(30));
    };
    let text = |r: mpsc::Receiver<Vec<u8>>| String::from_utf8_lossy(&r.recv_timeout(Duration::from_secs(2)).unwrap_or_default()).trim().to_string();
    if done.success() { Ok(text(o)) } else { let t = text(e); Err(t.lines().last().unwrap_or("").chars().take(400).collect()) }
}

/// Connection with an MCP server; it stays open as long as the engine runs.
struct Server { p: Child, i: ChildStdin, o: mpsc::Receiver<Value>, nr: u64, modern: bool, tools: Value, hash: String }
static SERVERS: LazyLock<Mutex<HashMap<String, Server>>> = LazyLock::new(Default::default);
impl Drop for Server { fn drop(&mut self) { let _ = self.p.kill(); let _ = self.p.wait(); } }
impl Server {
    fn with<T>(c: &Cfg, x: &Extension, f: impl FnOnce(&mut Server) -> Result<T, String>) -> Result<T, String> {
        let mut all = SERVERS.lock().unwrap_or_else(|e| e.into_inner());
        if all.get_mut(&x.id).is_some_and(|s| s.hash != x.hash || s.p.try_wait().ok().flatten().is_some()) { all.remove(&x.id); }
        if !all.contains_key(&x.id) { all.insert(x.id.clone(), Server::start(c, x)?); }
        f(all.get_mut(&x.id).ok_or("server")?)
    }
    fn start(c: &Cfg, x: &Extension) -> Result<Server, String> {
        let mut p = command(c, x, &x.manifest["mcp"])?.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().map_err(|e| e.to_string())?;
        let (i, o, (tx, rx)) = (p.stdin.take().ok_or("stdin")?, p.stdout.take().ok_or("stdout")?, mpsc::channel());
        std::thread::spawn(move || for r in std::io::BufReader::new(o).lines().map_while(Result::ok) { if let Ok(v) = serde_json::from_str(&r) { if tx.send(v).is_err() { break } } });
        let mut s = Server { p, i, o: rx, nr: 0, modern: false, tools: json!([]), hash: x.hash.clone() };
        let me = json!({"name":"ai-powertools","version":env!("CARGO_PKG_VERSION")});
        // Servers since July 2026 no longer know `initialize`; they get the version with every request.
        match s.request("initialize", json!({"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":me}), &|| false) {
            Ok(_) => s.send(json!({"jsonrpc":"2.0","method":"notifications/initialized"}))?,
            Err(e) if e.starts_with("rpc") => s.modern = true,
            Err(e) => return Err(e),
        }
        let r = s.request("tools/list", json!({}), &|| false)?; s.tools = r["tools"].clone();
        Ok(s)
    }
    fn send(&mut self, v: Value) -> Result<(), String> { writeln!(self.i, "{v}").and_then(|_| self.i.flush()).map_err(|e| e.to_string()) }
    fn request(&mut self, method: &str, mut params: Value, stopped: &dyn Fn() -> bool) -> Result<Value, String> {
        self.nr += 1; let nr = self.nr;
        if self.modern { params["_meta"] = json!({"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"ai-powertools","version":env!("CARGO_PKG_VERSION")}}); }
        self.send(json!({"jsonrpc":"2.0","id":nr,"method":method,"params":params}))?;
        let begin = Instant::now();
        loop {
            if begin.elapsed() > TIMEOUT || stopped() { return Err(l("De tool gaf geen antwoord.", "The tool did not answer.")); }
            match self.o.recv_timeout(Duration::from_millis(100)) {
                Ok(v) if v["id"] == nr && v["method"].is_null() => return if v["error"].is_null() { Ok(v["result"].clone()) } else { Err(format!("rpc: {}", v["error"]["message"].as_str().unwrap_or("error"))) },
                // We offer nothing to the server; it gets a clear no instead of silence.
                Ok(v) if v["method"].is_string() && !v["id"].is_null() => self.send(json!({"jsonrpc":"2.0","id":v["id"],"error":{"code":-32601,"message":"Not supported"}}))?,
                Ok(_) | Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(_) => return Err(l("De tool is gestopt.", "The tool stopped.")),
            }
        }
    }
    fn call(&mut self, tool: &str, a: &Value, stopped: &dyn Fn() -> bool) -> Result<String, String> {
        let r = self.request("tools/call", json!({"name":tool,"arguments":a}), stopped)?;
        let t: Vec<&str> = r["content"].as_array().into_iter().flatten().filter_map(|c| c["text"].as_str()).collect();
        let t = if t.is_empty() { r["structuredContent"].to_string() } else { t.join("\n") };
        if r["isError"] == true { Err(t) } else { Ok(t) }
    }
}
