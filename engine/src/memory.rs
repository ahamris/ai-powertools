//! What the assistant knows, in a searchable database on this Mac. Other AI tools can use it through MCP, but only when the user turns that on.
use crate::l;
use rusqlite::{params, Connection, Row};
use serde_json::{json, Value};
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

pub const KINDS: [&str; 4] = ["fact", "preference", "howto", "decision"];
pub struct Memory(Connection);
fn e(x: rusqlite::Error) -> String { format!("Memory: {x}") }
fn item(r: &Row) -> rusqlite::Result<Value> {
    Ok(json!({"id":r.get::<_,i64>(0)?,"kind":r.get::<_,String>(1)?,"text":r.get::<_,String>(2)?,"source":r.get::<_,String>(3)?,"private":r.get::<_,bool>(4)?,"pinned":r.get::<_,bool>(5)?,"pending":r.get::<_,bool>(6)?,"created":r.get::<_,i64>(7)?}))
}
const FIELDS: &str = "m.id,m.kind,m.text,m.source,m.private,m.pinned,m.pending,m.created";
/// Any of the words, also as the start of a longer word. Quoted, so nothing the user types is read as a search command.
fn fts(q: &str) -> String {
    const COMMON: [&str; 34] = ["the", "and", "for", "what", "which", "that", "this", "with", "you", "your", "how", "are", "can", "een", "het", "van", "wat", "hoe", "mijn", "ik", "je", "en", "de", "is", "met", "voor", "die", "dat", "kan", "op", "my", "do", "in", "to"];
    let w: Vec<String> = q.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| w.chars().count() > 1 && !COMMON.contains(w)).take(24).map(|w| format!("\"{w}\"*")).collect();
    w.join(" OR ")
}
impl Memory {
    pub fn open(map: &Path) -> Result<Self, String> {
        std::fs::create_dir_all(map).map_err(|x| x.to_string())?;
        let path = map.join("memory.sqlite");
        let mut c = Connection::open(&path).map_err(e)?;
        let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
        c.busy_timeout(std::time::Duration::from_secs(5)).map_err(e)?;
        c.execute_batch(
            "CREATE TABLE IF NOT EXISTS memory(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL DEFAULT 'fact', text TEXT NOT NULL COLLATE NOCASE UNIQUE, source TEXT NOT NULL, private INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0, pending INTEGER NOT NULL DEFAULT 0, created INTEGER NOT NULL);
             CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts USING fts5(text, content='memory', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
             CREATE TRIGGER IF NOT EXISTS memory_ai AFTER INSERT ON memory BEGIN INSERT INTO memory_fts(rowid,text) VALUES(new.id,new.text); END;
             CREATE TRIGGER IF NOT EXISTS memory_ad AFTER DELETE ON memory BEGIN INSERT INTO memory_fts(memory_fts,rowid,text) VALUES('delete',old.id,old.text); END;
             CREATE TRIGGER IF NOT EXISTS memory_au AFTER UPDATE OF text ON memory BEGIN INSERT INTO memory_fts(memory_fts,rowid,text) VALUES('delete',old.id,old.text); INSERT INTO memory_fts(rowid,text) VALUES(new.id,new.text); END;",
        ).map_err(e)?;
        // Earlier versions kept one fact per line in a text file. Taken over once; the file stays as a copy.
        let old = map.join("Memory.md");
        if let Ok(t) = std::fs::read_to_string(&old) {
            let x = c.transaction().map_err(e)?;
            for r in t.lines().filter_map(|r| r.trim().strip_prefix("- ")).map(str::trim).filter(|r| !r.is_empty()) {
                x.execute("INSERT OR IGNORE INTO memory(text,source,created) VALUES(?1,'user',unixepoch())", [r]).map_err(e)?;
            }
            x.commit().map_err(e)?;
            std::fs::rename(&old, map.join("Memory (imported).md")).map_err(|x| x.to_string())?;
        }
        Ok(Memory(c))
    }
    pub fn clean(t: &str) -> Result<String, String> {
        let t = t.split_whitespace().collect::<Vec<_>>().join(" ");
        if t.is_empty() || t.chars().count() > 600 { Err(l("Geef één korte tekst, hooguit 600 tekens.", "Give one short text, at most 600 characters.")) } else { Ok(t) }
    }
    /// Returns false when it was already known.
    pub fn add(&self, text: &str, kind: &str, source: &str, pending: bool) -> Result<bool, String> {
        let kind = if KINDS.contains(&kind) { kind } else { "fact" };
        let source: String = source.chars().filter(|c| !c.is_control()).take(40).collect();
        self.0.execute("INSERT OR IGNORE INTO memory(kind,text,source,pending,created) VALUES(?1,?2,?3,?4,unixepoch())", params![kind, Self::clean(text)?, source, pending]).map(|n| n > 0).map_err(e)
    }
    fn rows(&self, sql: &str, p: &[&dyn rusqlite::ToSql]) -> Result<Vec<Value>, String> {
        let mut s = self.0.prepare(sql).map_err(e)?;
        let r = s.query_map(p, item).map_err(e)?.collect::<Result<_, _>>().map_err(e); r
    }
    /// For the memory window: everything, waiting items first.
    pub fn list(&self, q: &str) -> Result<Vec<Value>, String> {
        let f = fts(q);
        if q.trim().is_empty() { return self.rows(&format!("SELECT {FIELDS} FROM memory m ORDER BY m.pending DESC,m.pinned DESC,m.id DESC LIMIT 1000"), &[]); }
        if f.is_empty() { return Ok(vec![]); }
        self.rows(&format!("SELECT {FIELDS} FROM memory_fts f JOIN memory m ON m.id=f.rowid WHERE memory_fts MATCH ?1 ORDER BY bm25(memory_fts) LIMIT 200"), &[&f])
    }
    /// Approved memories that fit the words; `shared` leaves out what the user marked as private.
    pub fn search(&self, q: &str, shared: bool, n: usize) -> Result<Vec<Value>, String> {
        let f = fts(q); if f.is_empty() { return Ok(vec![]); }
        self.rows(&format!("SELECT {FIELDS} FROM memory_fts f JOIN memory m ON m.id=f.rowid WHERE memory_fts MATCH ?1 AND m.pending=0 AND (m.private=0 OR ?2=0) ORDER BY bm25(memory_fts) LIMIT ?3"), &[&f, &shared, &(n as i64)])
    }
    /// What goes along with a question: pinned, then what fits, then the newest, as long as there is room.
    pub fn relevant(&self, question: &str, max: usize) -> Result<String, String> {
        let mut all = self.rows(&format!("SELECT {FIELDS} FROM memory m WHERE m.pinned=1 AND m.pending=0 ORDER BY m.id DESC LIMIT 40"), &[])?;
        all.extend(self.search(question, false, 12)?);
        all.extend(self.rows(&format!("SELECT {FIELDS} FROM memory m WHERE m.pending=0 ORDER BY m.id DESC LIMIT 12"), &[])?);
        let (mut seen, mut sum, mut out) = (std::collections::HashSet::new(), 0, vec![]);
        for m in all {
            let t = m["text"].as_str().unwrap_or("");
            if !seen.insert(m["id"].as_i64()) || sum + t.chars().count() > max { continue; }
            sum += t.chars().count(); out.push(format!("- {t}"));
        }
        Ok(out.join("\n"))
    }
    pub fn containing(&self, q: &str) -> Result<Vec<(i64, String)>, String> {
        let mut s = self.0.prepare("SELECT id,text FROM memory WHERE instr(lower(text),lower(?1)) ORDER BY id LIMIT 50").map_err(e)?;
        let r = s.query_map([q], |r| Ok((r.get(0)?, r.get(1)?))).map_err(e)?.collect::<Result<_, _>>().map_err(e); r
    }
    pub fn erase(&self, id: i64) -> Result<(), String> { self.0.execute("DELETE FROM memory WHERE id=?1", [id]).map(|_| ()).map_err(e) }
    /// The window of the app. `v` holds the operation and its fields.
    pub fn operate(&self, v: &Value) -> Result<Value, String> {
        let (s, id) = (|k: &str| v[k].as_str().unwrap_or(""), v["id"].as_i64().unwrap_or(0));
        match s("op") {
            "add" => { self.add(s("text"), s("kind"), "user", false)?; }
            "update" => { self.0.execute("UPDATE OR IGNORE memory SET text=?2,kind=?3,private=?4,pinned=?5 WHERE id=?1", params![id, Self::clean(s("text"))?, if KINDS.contains(&s("kind")) { s("kind") } else { "fact" }, v["private"] == true, v["pinned"] == true]).map_err(e)?; }
            "approve" => { self.0.execute("UPDATE memory SET pending=0 WHERE id=?1", [id]).map_err(e)?; }
            "erase" => self.erase(id)?,
            "export" => {
                let l: Vec<Value> = self.rows(&format!("SELECT {FIELDS} FROM memory m WHERE m.pending=0 AND m.private=0 ORDER BY m.id"), &[])?.iter().map(|m| json!({"kind":m["kind"],"text":m["text"]})).collect();
                return Ok(json!({"t":"mem_export","count":l.len(),"text":serde_json::to_string_pretty(&json!({"format":"aipt-memory-1","items":l})).unwrap_or_default()}));
            }
            // From somebody else, so everything waits for approval.
            "import" => {
                let j: Value = serde_json::from_str(s("text")).unwrap_or_default();
                let l = j["items"].as_array().filter(|_| j["format"] == "aipt-memory-1").ok_or_else(|| l("Dit is geen kennisbestand van AI PowerTools.", "This is not a knowledge file of AI PowerTools."))?;
                for m in l.iter().take(2000) { let _ = self.add(m["text"].as_str().unwrap_or(""), m["kind"].as_str().unwrap_or(""), "import", true); }
            }
            _ => {}
        }
        Ok(json!({"t":"mem","items":self.list(s("q"))?}))
    }
}
/// The user's switch for other AI tools; the app creates or removes this file.
pub fn shared(map: &Path) -> bool { map.join("share-memory").exists() }

/// `powertools-assistant --mcp`: a small MCP server over stdin/stdout for Claude Code, Codex, LM Studio and others.
pub fn answer(map: &Path, client: &mut String, v: &Value) -> Option<Value> {
    let id = v.get("id").filter(|i| !i.is_null())?.clone();
    let ok = |r: Value| Some(json!({"jsonrpc":"2.0","id":id,"result":r}));
    let text = |t: String, bad: bool| json!({"content":[{"type":"text","text":t}],"isError":bad});
    match v["method"].as_str().unwrap_or("") {
        "initialize" => {
            *client = v["params"]["clientInfo"]["name"].as_str().unwrap_or("mcp").to_string();
            let asked = v["params"]["protocolVersion"].as_str().unwrap_or("");
            ok(json!({"protocolVersion": if ["2024-11-05","2025-03-26","2025-06-18","2025-11-25"].contains(&asked) { asked } else { "2025-11-25" }, "capabilities":{"tools":{}},"serverInfo":{"name":"ai-powertools-memory","version":env!("CARGO_PKG_VERSION")},
                "instructions":"Long-term memory of the user, shared between their AI tools. Search it before you ask the user something they may have settled before. Save lasting facts, preferences, decisions and working instructions; never passwords or keys."}))
        }
        "ping" => ok(json!({})),
        "tools/list" => ok(json!({"tools":[
            {"name":"memory_search","description":"Search what the user's AI tools remember about the user and their work","inputSchema":{"type":"object","properties":{"query":{"type":"string","description":"A few words"}},"required":["query"]},"annotations":{"readOnlyHint":true}},
            {"name":"memory_save","description":"Propose one lasting fact, preference, decision or working instruction. The user approves it in AI PowerTools","inputSchema":{"type":"object","properties":{"text":{"type":"string","description":"One complete sentence"},"kind":{"type":"string","enum":KINDS}},"required":["text"]}}]})),
        "tools/call" => {
            if !shared(map) { return ok(text("The user has not turned on sharing. It can be turned on in AI PowerTools, under Memory.".into(), true)); }
            let a = &v["params"]["arguments"]; let s = |k: &str| a[k].as_str().unwrap_or("");
            let r = Memory::open(map).and_then(|m| match v["params"]["name"].as_str().unwrap_or("") {
                "memory_search" => m.search(s("query"), true, 12).map(|l| if l.is_empty() { "Nothing found.".into() } else { l.iter().map(|m| format!("[{}] {}", m["kind"].as_str().unwrap_or(""), m["text"].as_str().unwrap_or(""))).collect::<Vec<_>>().join("\n") }),
                "memory_save" => m.add(s("text"), s("kind"), client, true).map(|new| if new { "Saved. It waits for the user's approval." } else { "Already known." }.into()),
                _ => Err("Unknown tool".into()),
            });
            ok(match r { Ok(t) => text(t, false), Err(t) => text(t, true) })
        }
        m => Some(json!({"jsonrpc":"2.0","id":id,"error":{"code":-32601,"message":format!("Method not found: {m}")}})),
    }
}
