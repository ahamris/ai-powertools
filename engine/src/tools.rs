//! What the assistant may do. Reading is free within fixed limits; anything that changes something asks for approval first.
use crate::{db::Db, extend, l, memory::Memory, model::Choice, Turn, Cfg};
use serde_json::{json, Value};
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Component, Path, PathBuf};
use std::process::Command;

pub fn exec(p: &str, a: &[&str]) -> String {
    match Command::new(p).args(a).env("PATH", "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin").stdin(std::process::Stdio::null()).output() {
        Ok(o) => format!("{}{}", String::from_utf8_lossy(&o.stdout), if o.status.success() { "".into() } else { format!("\n(error) {}", String::from_utf8_lossy(&o.stderr)) }),
        Err(e) => format!("(error) {e}"),
    }
}

/// Without consent (`personal`) an online provider only gets tools that reveal nothing personal.
pub fn list(k: &Choice) -> Value {
    let f = |name: &str, explanation: &str, fields: &[(&str, &str)]| {
        let p: serde_json::Map<String, Value> = fields.iter().map(|(n, d)| (n.to_string(), json!({"type":"string","description":d}))).collect();
        json!({"type":"function","function":{"name":name,"description":explanation,"parameters":{"type":"object","properties":p,"required":fields.iter().map(|v| v.0).collect::<Vec<_>>()}}})
    };
    let mut out = vec![];
    if k.personal { out.extend([
        f("remember", "Remember one lasting fact about the user", &[("fact", "One complete sentence in the user's language, for example: Works in Utrecht on Mondays")]),
        f("forget", "Remove lines containing this text from your memory", &[("text", "Part of the line")]),
        f("memory_search", "Search everything you remember about the user", &[("query", "A few words")]),
        f("notes_search", "Search the user's notes, sticky notes and voice memos; returns file names and lines", &[("query", "One word or short phrase")]),
        f("file_read", "Read a text file. A bare file name is looked up in the notes", &[("path", "File name or full path")]),
        f("note_create", "Create a new note as a file", &[("title", "Short title"), ("text", "Content in Markdown")]),
        f("calendar_read", "Read the user's calendar for a period", &[("from", "First day, YYYY-MM-DD"), ("until", "Last day, YYYY-MM-DD")]),
        f("tasks_read", "Read the user's open tasks (Reminders)", &[]),
        f("task_create", "Add a task to Reminders", &[("title", "Short description"), ("date", "YYYY-MM-DD or YYYY-MM-DD HH:MM; empty when there is no date")]),
    ]); }
    // Earlier conversations may have been local, so they never go online.
    if k.local() { out.push(f("conversations_search", "Search earlier conversations with the user", &[("query", "One word or short phrase")])); }
    out.push(f("mac_status", "Current status of this Mac: memory, disk, battery and heaviest programs", &[]));
    if k.personal && !k.vpn.is_empty() {
        out.push(f("vpn_status", "Current VPN profile, network and public IP address", &[]));
        out.push(f("vpn_switch", "Switch to another VPN profile", &[("profile", &format!("One of: {}", k.vpn.join(", ")))]));
    }
    out.push(f("website_open", "Open a web address in the user's browser", &[("url", "Full address starting with https://")]));
    if k.personal && k.bot.as_ref().is_some_and(|b| !b.apps.is_empty()) { out.extend([
        f("screen_look", "Look at an app: opens it if needed and lists what is on the screen, with a number for everything you can use", &[("app", &format!("One of: {}", k.bot.as_ref().map(|b| b.apps.join(", ")).unwrap_or_default()))]),
        f("screen_click", "Click something you saw with screen_look", &[("number", "The number in front of it")]),
        f("screen_type", "Type text into a field you saw with screen_look. Replaces the text of a one-line field", &[("number", "The number of the field"), ("text", "The text")]),
        f("screen_key", "Press one key in the app", &[("key", "One of: return, tab, escape, space, up, down, left, right, pageup, pagedown")]),
    ]); }
    out.extend(k.functions.iter().map(|x| json!({"type":"function","function":{"name":x.name,"description":x.description,"parameters":x.parameters}})));
    if let Some(b) = &k.bot { out.retain(|f| b.allowed.iter().any(|m| *m == right(k, f["function"]["name"].as_str().unwrap_or("")))); }
    json!(out)
}
/// The right that belongs to a tool; the app uses the same names (`Bots.swift`).
pub fn right(k: &Choice, name: &str) -> String { k.functions.iter().find(|x| x.name == name).map(|x| format!("x:{}", x.from.id)).unwrap_or_else(|| group(name).into()) }
pub fn group(name: &str) -> &'static str {
    match name {
        "calendar_read" => "calendar", "tasks_read" | "task_create" => "tasks", "notes_search" | "file_read" | "note_create" => "notes",
        "screen_look" | "screen_click" | "screen_type" | "screen_key" => "screen", "remember" | "forget" | "memory_search" | "conversations_search" => "memory", "mac_status" => "mac", "vpn_status" | "vpn_switch" => "vpn", "website_open" => "web", _ => "",
    }
}
/// Rights the bot was given, but for which this provider has no tool at all.
pub fn lacking(k: &Choice) -> Vec<String> {
    let l = list(k);
    k.bot.iter().flat_map(|b| &b.allowed).filter(|m| !l.as_array().into_iter().flatten().any(|f| right(k, f["function"]["name"].as_str().unwrap_or("")) == **m))
        .map(|m| match m.as_str() { "calendar" => "the calendar", "tasks" => "tasks", "notes" => "notes and files", "memory" => "memory and earlier conversations", "screen" => "the apps on this Mac", x => x.trim_start_matches("x:") }.to_string()).collect()
}
/// What a bot reads ahead when it starts, so that even a small model begins with the real data.
const PREREAD: [&str; 3] = ["calendar_read", "tasks_read", "mac_status"];
pub fn preread(b: &mut Turn, k: &Choice, conversation: i64) -> Option<String> {
    let day = |n: &str| exec("/bin/date", &["-v", n, "+%Y-%m-%d"]).trim().to_string();
    let mut out = vec![];
    for f in list(k).as_array().into_iter().flatten() {
        let name = f["function"]["name"].as_str().unwrap_or("").to_string();
        if !PREREAD.contains(&name.as_str()) || b.stopped() { continue; }
        let a = if name == "calendar_read" { json!({"from": day("+0d"), "until": day("+1d")}) } else { json!({}) };
        b.notify(json!({"t":"tool","name":name,"text":describe(&name, &a)}));
        let r: String = perform(b, conversation, &name, &a).chars().take(3_000).collect();
        b.notify(json!({"t":"tool_done","name":name,"outcome":r}));
        out.push(format!("[{}]\n{r}", match name.as_str() { "calendar_read" => "Calendar, today and tomorrow", "tasks_read" => "Open tasks", _ => "Status of this Mac" }));
    }
    (!out.is_empty()).then(|| out.join("\n\n"))
}
pub fn without_preread(all: &Value, loaded: bool) -> Value { json!(all.as_array().into_iter().flatten().filter(|f| !loaded || !PREREAD.contains(&f["function"]["name"].as_str().unwrap_or(""))).cloned().collect::<Vec<_>>()) }

/// Tools that fit the question. For a short follow-up ("and Friday?") the question before it counts too.
pub fn fitting(all: &Value, b: &[Value]) -> Value {
    let questions: Vec<&Value> = b.iter().filter(|m| m["role"] == "user").collect();
    let text = |m: &Value| m["content"].as_str().unwrap_or("").to_lowercase();
    let Some(now) = questions.last().map(|m| text(m)) else { return json!([]) };
    let begin = |q: &str, w: &[&str]| q.split(|c: char| !c.is_alphanumeric()).any(|x| w.iter().any(|w| x.starts_with(w)));
    if now.contains("[attachment: ") || begin(&now, &["samenvat", "vertaal", "vertalen", "herschrijf", "herschrijven", "summar", "translat", "rewrite"]) || now.contains("vat samen") || (now.starts_with("vat ") && now.contains(" samen")) { return json!([]); }
    let q = if now.split_whitespace().count() <= 4 && questions.len() > 1 { format!("{} {now}", text(questions[questions.len() - 2])) } else { now };
    let past = |name: &str| match name {
        "calendar_read" => begin(&q, &["agenda", "afspra", "kalender", "calendar", "appointment", "event", "meeting", "vergadering", "vandaag", "morgen", "overmorgen", "today", "tomorrow", "schedule"]),
        "tasks_read" | "task_create" => begin(&q, &["taak", "taken", "todo", "herinner", "remind", "task"]) || q.contains("to-do") || q.contains("to do"),
        "memory_search" => begin(&q, &["geheugen", "herinner", "memory"]),
        "remember" | "forget" => begin(&q, &["onthoud", "onthouden", "vergeet", "remember", "forget"]),
        "notes_search" | "file_read" | "note_create" => begin(&q, &["notitie", "note", "notes", "memo", "bestand", "file", "postit", "opgeschreven", "aantekening"]) || q.contains("post-it"),
        "conversations_search" => begin(&q, &["gesprek", "conversation", "eerder", "earlier", "vorige"]),
        "mac_status" => begin(&q, &["mac", "schijf", "geheugen", "batterij", "accu", "opslag", "traag", "disk", "memory", "battery", "storage", "slow"]),
        "vpn_status" | "vpn_switch" => begin(&q, &["vpn", "netwerk", "network", "ip"]),
        "website_open" => begin(&q, &["website", "http", "www", "open"]),
        _ => false,
    };
    json!(all.as_array().into_iter().flatten().filter(|f| past(f["function"]["name"].as_str().unwrap_or(""))).cloned().collect::<Vec<_>>())
}

pub fn describe(name: &str, a: &Value) -> String {
    let s = |k: &str| a[k].as_str().unwrap_or("").to_string();
    match name {
        "remember" => format!("{}: {}", l("Onthouden", "Remember"), s("fact")),
        "forget" => format!("{}: {}", l("Vergeten", "Forget"), s("text")),
        "memory_search" => format!("{}: {}", l("Zoekt in het geheugen", "Searches memory"), s("query")),
        "screen_look" => format!("{} {}", l("Kijkt naar", "Looks at"), s("app")),
        "screen_click" => l("Klikt", "Clicks"),
        "screen_type" => format!("{}: {}", l("Typt", "Types"), s("text")),
        "screen_key" => format!("{} {}", l("Toets", "Key"), s("key")),
        "conversations_search" => format!("{}: {}", l("Zoekt in gesprekken", "Searches conversations"), s("query")),
        "notes_search" => format!("{}: {}", l("Zoekt in notities", "Searches notes"), s("query")),
        "file_read" => format!("{} {}", l("Leest", "Reads"), s("path")),
        "note_create" => format!("{}: {}", l("Notitie", "Note"), s("title")),
        "calendar_read" => format!("{}: {} – {}", l("Leest je agenda", "Reads your calendar"), s("from"), s("until")),
        "tasks_read" => l("Leest je taken", "Reads your tasks"),
        "task_create" => format!("{}: {}", l("Taak", "Task"), s("title")),
        "mac_status" => l("Bekijkt je Mac", "Checks your Mac"),
        "vpn_status" => l("Bekijkt je VPN", "Checks your VPN"),
        "vpn_switch" => format!("{} {}", l("VPN wisselen naar", "Switch VPN to"), s("profile")),
        "website_open" => format!("{} {}", l("Opent", "Opens"), s("url")),
        x if x.starts_with("x_") => { let t = x[2..].replace('_', " "); let mut c = t.chars(); c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default() }
        _ => format!("{}: {name}", l("Onbekende tool", "Unknown tool")),
    }
}

/// Small models sometimes garble a field name (`tekst` instead of `text`). If exactly one field is missing and one is unknown, that must be it.
pub fn fields(k: &Choice, name: &str, mut a: Value) -> Value {
    let all = list(k);
    let Some(f) = all.as_array().and_then(|l| l.iter().find(|f| f["function"]["name"] == name)) else { return a };
    let needed: Vec<&str> = f["function"]["parameters"]["required"].as_array().map(|r| r.iter().filter_map(|x| x.as_str()).collect()).unwrap_or_default();
    let Some(o) = a.as_object_mut() else { return json!({}) };
    let missing: Vec<&&str> = needed.iter().filter(|n| !o.contains_key(**n)).collect();
    let odd: Vec<String> = o.keys().filter(|k| f["function"]["parameters"]["properties"].get(k.as_str()).is_none()).cloned().collect();
    if let ([m], [v]) = (&missing[..], &odd[..]) { let w = o.remove(v).unwrap_or_default(); o.insert(m.to_string(), w); }
    a
}
pub fn is_action(name: &str) -> bool { matches!(name, "remember" | "forget" | "note_create" | "task_create" | "vpn_switch" | "website_open") }

/// Search words, and how many of them occur in a text.
pub fn words(q: &str) -> Vec<String> { q.to_lowercase().split(|c: char| !c.is_alphanumeric() && c != '.').filter(|w| w.chars().count() > 1).map(String::from).collect() }
pub fn matches(t: &str, w: &[String]) -> usize { let t = t.to_lowercase(); w.iter().filter(|w| t.contains(w.as_str())).count() }

fn refused() -> String { l("De gebruiker heeft dit geweigerd. Er is niets gedaan.", "The user declined this. Nothing was done.") }

pub fn perform(b: &mut Turn, conversation: i64, name: &str, a: &Value) -> String {
    let s = |k: &str| a[k].as_str().unwrap_or("").trim().to_string();
    let r: Result<String, String> = match name {
        "remember" => remember(&b.cfg, &s("fact")),
        "forget" => forget(b, &s("text")),
        "memory_search" => query(&s("query")).and_then(|q| Memory::open(&b.cfg.map)?.search(&q, false, 12)).map(|r| if r.is_empty() { l("Niets gevonden.", "Nothing found.") } else { r.iter().map(|m| format!("- {}", m["text"].as_str().unwrap_or(""))).collect::<Vec<_>>().join("\n") }),
        x if x.starts_with("screen_") => screen(b, x, a),
        "conversations_search" => query(&s("query")).and_then(|q| Db::open(&b.cfg.map)?.search(&q, conversation)).map(|r| if r.is_empty() { l("Niets gevonden.", "Nothing found.") } else { r.join("\n---\n") }),
        "notes_search" => query(&s("query")).and_then(|q| notes_search(&b.cfg.notes, &q)),
        "file_read" => file_read(b, &s("path")),
        "note_create" => note_create(b, &s("title"), &s("text")),
        "calendar_read" | "tasks_read" => b.ask_app(name, a),
        "task_create" => {
            let (t, d) = (s("title"), s("date"));
            if t.is_empty() { Err(l("Titel ontbreekt.", "The title is missing.")) }
            else if b.ask_approval(&l("Taak toevoegen?", "Add task?"), &if d.is_empty() { t } else { format!("{t}\n{d}") }) { b.ask_app(name, a) }
            else { Ok(refused()) }
        }
        "mac_status" => Ok(mac_status()),
        "vpn_status" => b.ask_app(name, a),
        "vpn_switch" => if b.ask_approval(&l("VPN-profiel wisselen?", "Switch VPN profile?"), &s("profile")) { b.ask_app(name, a) } else { Ok(refused()) },
        "website_open" => {
            let u = s("url");
            if !(u.starts_with("https://") || u.starts_with("http://")) || u.chars().any(|c| c.is_whitespace() || c.is_control()) { Err(l("Alleen een volledig http(s)-adres.", "Only a full http(s) address.")) }
            else if b.ask_approval(&l("Website openen?", "Open website?"), &u) { exec("/usr/bin/open", &[&u]); Ok(l("Geopend.", "Opened.")) }
            else { Ok(refused()) }
        }
        _ if b.functions.iter().any(|f| f.name == name) => {
            let all = b.functions.clone(); let f = all.iter().find(|f| f.name == name).expect("checked above");
            let title = f.from.manifest["name"].as_str().unwrap_or(&f.from.id).to_string();
            if !extend::harmless(&f.from) && !b.ask_for(&format!("{} {title}?", l("Gebruik", "Use")), &format!("{}\n{}", f.tool, serde_json::to_string_pretty(a).unwrap_or_default()), &format!("x:{}", f.from.id)) { Ok(refused()) }
            else { let stop = b.stop.clone(); extend::call(&b.cfg, f, a, &move || stop.load(std::sync::atomic::Ordering::Relaxed)) }
        }
        _ => Err(l("Deze tool bestaat niet.", "This tool does not exist.")),
    };
    short(&r.unwrap_or_else(|e| format!("{}: {e}", l("Mislukt", "Failed"))), 6000)
}

fn short(t: &str, n: usize) -> String {
    if t.chars().count() <= n { t.trim().into() } else { format!("{}\n… (…)", t.chars().take(n).collect::<String>()) }
}
fn query(q: &str) -> Result<String, String> { if q.chars().count() < 2 { Err(l("Zoekterm is te kort.", "The search term is too short.")) } else { Ok(q.into()) } }

// MARK: memory
fn remember(c: &Cfg, fact: &str) -> Result<String, String> {
    let f = Memory::clean(fact)?;
    Ok(if Memory::open(&c.map)?.add(&f, "fact", "chat", false)? { format!("{}: {f}", l("Onthouden", "Remembered")) } else { l("Dat wist ik al.", "I already knew that.") })
}
fn forget(b: &mut Turn, q: &str) -> Result<String, String> {
    let m = Memory::open(&b.cfg.map)?;
    let gone = m.containing(&query(q)?)?;
    if gone.is_empty() { return Ok(l("Niets gevonden in het geheugen.", "Nothing found in memory.")); }
    let shown = gone.iter().map(|g| format!("- {}", g.1)).collect::<Vec<_>>().join("\n");
    if !b.ask_approval(&l("Uit het geheugen verwijderen?", "Remove from memory?"), &shown) { return Ok(refused()); }
    // Only the lines shown are removed.
    for (id, _) in &gone { m.erase(*id)?; }
    Ok(format!("{}:\n{shown}", l("Verwijderd", "Removed")))
}

// MARK: working in other apps
/// Steps that can cost money, send something or remove something are asked every time, whatever the user allowed before.
pub fn sensitive(t: &str) -> bool {
    let t = t.to_lowercase();
    ["send", "verzend", "verstuur", "submit", "post", "plaats", "publish", "publice", "buy", "koop", "order", "bestel", "pay", "betal", "afreken", "checkout", "book", "boek", "reserv", "delete", "verwijder", "remove", "wis", "erase", "discard", "trash", "prullen", "confirm", "bevestig", "accept", "akkoord", "agree", "sign", "teken", "transfer", "overmak", "overboek", "subscribe", "abonn", "unsubscribe", "install", "download", "share", "deel", "allow", "sta toe", "toestaan", "save", "bewaar", "opslaan", "log out", "uitlog", "log in", "inlog", "ok"].iter()
        .any(|w| t.split(|c: char| !c.is_alphanumeric()).any(|x| if w.len() < 4 { x == *w } else { x.starts_with(w) }) || (w.contains(' ') && t.contains(w)))
}
/// Something a browser would open: a page address can carry data to a stranger.
fn address(t: &str) -> bool {
    t.contains("://") || t.split_whitespace().any(|w| w.split('.').collect::<Vec<_>>().windows(2).any(|p| p[0].ends_with(|c: char| c.is_alphanumeric()) && p[1].chars().take_while(|c| c.is_alphanumeric()).count() >= 2))
}
fn screen(b: &mut Turn, name: &str, a: &Value) -> Result<String, String> {
    let s = |k: &str| match &a[k] { Value::String(t) => t.trim().to_string(), Value::Null => String::new(), v => v.to_string() };
    if name == "screen_look" { return b.ask_app(name, a); }
    // The app says what is really behind the number; the model's own description does not count.
    let target = b.ask_app("screen_target", a)?;
    let Some((app, label)) = target.split_once('\n').map(|(a, l)| (a.to_string(), l.to_string())) else { return Ok(not_done(&target)) };
    let text = s("text");
    let what = match name { "screen_click" => format!("clicked {label}"), "screen_type" => format!("typed the text in {label}"), _ => format!("pressed {}", s("key")) };
    let always = match name { "screen_click" => sensitive(&label) || !label.contains('"'), "screen_type" => label.ends_with("browser") || address(&text) || text.len() > 400, _ => matches!(s("key").as_str(), "return" | "space") };
    let (title, detail) = match name {
        "screen_click" => (format!("{} {app}?", l("Klikken in", "Click in")), label),
        "screen_type" => (format!("{} {app}?", l("Typen in", "Type in")), format!("{label}\n\n{text}")),
        _ => (format!("{} {app}?", l("Toets indrukken in", "Press a key in")), format!("{}\n\n{label}", s("key"))),
    };
    if b.ask_for(&title, &detail, &if always { String::new() } else { format!("screen:{app}") }) {
        // Small models otherwise repeat a step that worked, or report one that did not.
        let r = b.ask_app(name, a)?;
        Ok(if failed(&r) { not_done(&r) } else { format!("Done: {what}. Do not repeat this step. The screen now:\n{r}") })
    } else { Ok(refused()) }
}
fn failed(t: &str) -> bool { t.starts_with("Failed") || t.starts_with("Mislukt") || t.is_empty() }
fn not_done(t: &str) -> String { format!("{t}\nThis step was NOT done: nothing was clicked or typed. Use screen_look and try it again, or tell the user it did not work.") }

// MARK: notes and files
fn is_text(p: &Path) -> bool { p.extension().and_then(|e| e.to_str()).is_some_and(|e| matches!(e.to_lowercase().as_str(), "md" | "txt" | "markdown")) }
fn hidden(p: &Path) -> bool { p.components().any(|c| matches!(c, Component::Normal(n) if n.to_string_lossy().starts_with('.'))) }
fn files(map: &Path, depth: u8, out: &mut Vec<PathBuf>) {
    let Ok(d) = std::fs::read_dir(map) else { return };
    for e in d.flatten() {
        let (p, Ok(t)) = (e.path(), e.file_type()) else { continue };
        if out.len() >= 2000 || e.file_name().to_string_lossy().starts_with('.') || t.is_symlink() { continue; }
        if t.is_dir() && depth > 0 { files(&p, depth - 1, out) } else if t.is_file() && is_text(&p) { out.push(p) }
    }
}
pub fn notes_search(map: &Path, q: &str) -> Result<String, String> {
    std::fs::read_dir(map).map_err(|e| format!("{} ({}): {e}", l("Notitiemap niet leesbaar", "Cannot read the notes folder"), map.display()))?;
    let (mut f, mut out, w) = (Vec::new(), Vec::new(), words(q));
    files(map, 4, &mut f);
    f.sort();
    for p in f {
        let name = p.strip_prefix(map).unwrap_or(&p).display().to_string();
        if std::fs::metadata(&p).map_or(true, |m| m.len() > 2_000_000) { continue; }
        let t = std::fs::read_to_string(&p).unwrap_or_default();
        let n = matches(&format!("{name}\n{t}"), &w);
        if n == 0 { continue; }
        let mut r: Vec<(usize, usize, &str)> = t.lines().enumerate().map(|(i, l)| (matches(l, &w), i + 1, l)).filter(|r| r.0 > 0).collect();
        r.sort_by_key(|r| (std::cmp::Reverse(r.0), r.1));
        let r: Vec<String> = r.iter().take(4).map(|(_, i, l)| format!("  {i}: {}", l.trim().chars().take(240).collect::<String>())).collect();
        out.push((n, format!("{name}\n{}", r.join("\n"))));
    }
    out.sort_by_key(|u| std::cmp::Reverse(u.0));   // most search words first
    Ok(if out.is_empty() { l("Niets gevonden.", "Nothing found.") } else { out.into_iter().take(8).map(|u| u.1).collect::<Vec<_>>().join("\n") })
}
/// The real path (after symlinks) must be inside the home folder, not hidden, not in Library and not a key file.
pub fn permitted(c: &Cfg, path: &str) -> Result<PathBuf, String> {
    let p = if let Some(r) = path.strip_prefix("~/") { c.home.join(r) } else if path.starts_with('/') { path.into() } else { c.notes.join(path) };
    let real = p.canonicalize().map_err(|_| l("Bestand niet gevonden.", "File not found."))?;
    let home = c.home.canonicalize().map_err(|e| e.to_string())?;
    let rel = real.strip_prefix(&home).map_err(|_| l("Buiten je thuismap; dat mag niet.", "Outside your home folder; not allowed."))?;
    let name = real.file_name().unwrap_or_default().to_string_lossy().to_lowercase();
    let sensitive = ["secret", "password", "wachtwoord", "credential", "token", "id_rsa", "id_ed25519", ".env", ".pem", ".key", ".p12", ".kdbx"].iter().any(|g| name.contains(g));
    if hidden(rel) || rel.starts_with("Library") || sensitive { return Err(l("Dit bestand is afgeschermd.", "This file is protected.")); }
    let m = real.metadata().map_err(|e| e.to_string())?;
    if !m.is_file() || m.len() > 2_000_000 { return Err(l("Geen gewoon bestand of te groot.", "Not a regular file, or too large.")); }
    Ok(real)
}
fn file_read(b: &mut Turn, path: &str) -> Result<String, String> {
    let p = permitted(&b.cfg, path)?;
    let in_notes = b.cfg.notes.canonicalize().is_ok_and(|n| p.starts_with(n));
    if !in_notes && !b.ask_approval(&l("Bestand laten lezen?", "Allow reading this file?"), &p.display().to_string()) { return Ok(refused()); }
    std::fs::read_to_string(&p).map_err(|_| l("Geen leesbaar tekstbestand.", "Not a readable text file."))
}
fn note_create(b: &mut Turn, title: &str, text: &str) -> Result<String, String> {
    let slug = title.to_lowercase().chars().map(|c| if c.is_alphanumeric() { c } else { '-' }).collect::<String>().split('-').filter(|s| !s.is_empty()).collect::<Vec<_>>().join("-");
    let slug: String = slug.chars().take(80).collect();
    if slug.is_empty() || text.is_empty() { return Err(l("Titel en tekst zijn nodig.", "A title and text are required.")); }
    let p = b.cfg.notes.join(format!("{slug}.md"));
    if p.exists() { return Err(format!("{} {}", p.display(), l("bestaat al; kies een andere titel.", "already exists; choose another title."))); }
    if !b.ask_approval(&l("Notitie opslaan?", "Save note?"), &format!("{}\n\n{text}", p.display())) { return Ok(refused()); }
    std::fs::create_dir_all(&b.cfg.notes).map_err(|e| e.to_string())?;
    let mut f = std::fs::OpenOptions::new().write(true).create_new(true).open(&p).map_err(|e| e.to_string())?;
    let _ = f.set_permissions(std::fs::Permissions::from_mode(0o644));
    write!(f, "# {title}\n\n{text}\n").map_err(|e| e.to_string())?;
    Ok(format!("{}: {}", l("Opgeslagen", "Saved"), p.display()))
}
fn mac_status() -> String {
    let top = exec("/bin/ps", &["-Aceo", "pmem,pcpu,comm", "-m"]).lines().take(9).collect::<Vec<_>>().join("\n");
    format!("{}\nMemory: {}\nDisk:\n{}\nBattery: {}\nHeaviest programs (%memory %cpu name):\n{top}",
        exec("/usr/bin/uptime", &[]).trim(), exec("/usr/bin/memory_pressure", &["-Q"]).lines().last().unwrap_or(""),
        exec("/bin/df", &["-H", "/System/Volumes/Data"]), exec("/usr/bin/pmset", &["-g", "batt"]))
}
