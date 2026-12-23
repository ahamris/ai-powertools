use rusqlite::{params, Connection};
use serde_json::{json, Value};
use std::fs::{self, OpenOptions};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::Path;

pub struct Db(Connection);
fn e(x: rusqlite::Error) -> String { format!("Conversations: {x}") }
fn storage_error(action: &str, path: &Path, error: impl std::fmt::Display) -> String {
    format!("Conversations: {action} '{}': {error}", path.display())
}

impl Db {
    pub fn open(map: &Path) -> Result<Self, String> {
        fs::create_dir_all(map).map_err(|x| storage_error("create data directory", map, x))?;
        fs::set_permissions(map, fs::Permissions::from_mode(0o700))
            .map_err(|x| storage_error("protect data directory", map, x))?;
        let path = map.join("conversations.sqlite");
        // New database files are private from creation, not only after SQLite opens them.
        // Never truncate an existing conversation store.
        match OpenOptions::new().write(true).create_new(true).mode(0o600).open(&path) {
            Ok(_) => {}
            Err(x) if x.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(x) => return Err(storage_error("create database", &path, x)),
        }
        let meta = fs::symlink_metadata(&path).map_err(|x| storage_error("inspect database", &path, x))?;
        if !meta.is_file() {
            return Err(storage_error("open database", &path, "expected a regular file"));
        }
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600))
            .map_err(|x| storage_error("protect database", &path, x))?;
        let c = Connection::open(&path).map_err(|x| storage_error("open database", &path, x))?;
        c.busy_timeout(std::time::Duration::from_secs(5)).map_err(e)?;
        c.execute_batch(
            "PRAGMA foreign_keys=ON;
             CREATE TABLE IF NOT EXISTS conversation(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, modified INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS message(id INTEGER PRIMARY KEY, conversation INTEGER NOT NULL REFERENCES conversation(id) ON DELETE CASCADE, role TEXT NOT NULL, text TEXT NOT NULL, json TEXT NOT NULL);
             CREATE INDEX IF NOT EXISTS message_conversation ON message(conversation);",
        ).map_err(e)?;
        Ok(Db(c))
    }
    pub fn new(&self, ask: &str) -> Result<i64, String> {
        let line = ask.split_whitespace().collect::<Vec<_>>().join(" ");
        let mut title: String = line.chars().take(60).collect();
        if line.chars().count() > 60 { title.push('…'); }
        self.0.execute("INSERT INTO conversation(title,modified) VALUES(?1,unixepoch())", [title]).map_err(e)?;
        Ok(self.0.last_insert_rowid())
    }
    pub fn save(&self, id: i64, m: &Value) -> Result<(), String> {
        self.0.execute("INSERT INTO message(conversation,role,text,json) VALUES(?1,?2,?3,?4)",
            params![id, m["role"].as_str().unwrap_or(""), m["content"].as_str().unwrap_or(""), m.to_string()]).map_err(e)?;
        self.0.execute("UPDATE conversation SET modified=unixepoch() WHERE id=?1", [id]).map_err(e)?;
        Ok(())
    }
    pub fn messages(&self, id: i64) -> Result<Vec<Value>, String> {
        let mut s = self.0.prepare("SELECT json FROM message WHERE conversation=?1 ORDER BY id").map_err(e)?;
        let r = s.query_map([id], |r| r.get::<_, String>(0)).map_err(e)?;
        r.map(|x| x.map_err(e).and_then(|t| serde_json::from_str(&t).map_err(|x| x.to_string()))).collect()
    }
    pub fn erase(&self, id: i64) -> Result<(), String> { self.0.execute("DELETE FROM conversation WHERE id=?1", [id]).map(|_| ()).map_err(e) }
    pub fn list(&self, q: &str) -> Result<Vec<Value>, String> {
        let mut s = self.0.prepare(
            "SELECT id,title,modified FROM conversation g WHERE ?1='' OR instr(lower(title),lower(?1))
             OR EXISTS(SELECT 1 FROM message b WHERE b.conversation=g.id AND b.role IN('user','assistant') AND instr(lower(b.text),lower(?1)))
             ORDER BY modified DESC, id DESC LIMIT 200").map_err(e)?;
        let r = s.query_map([q.trim()], |r| Ok(json!({"id":r.get::<_,i64>(0)?,"title":r.get::<_,String>(1)?,"timeText":r.get::<_,i64>(2)?}))).map_err(e)?;
        r.collect::<Result<_, _>>().map_err(e)
    }
    /// Fragments of other conversations, for the tool conversations_search.
    pub fn search(&self, q: &str, except: i64) -> Result<Vec<String>, String> {
        let w = crate::tools::words(q);
        let mut s = self.0.prepare("SELECT g.title,b.role,b.text FROM message b JOIN conversation g ON g.id=b.conversation WHERE b.conversation<>?1 AND b.role IN('user','assistant') ORDER BY b.id DESC LIMIT 5000").map_err(e)?;
        let r = s.query_map([except], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?))).map_err(e)?;
        let mut out = Vec::new();
        for x in r {
            let (title, role, text) = x.map_err(e)?;
            let n = crate::tools::matches(&text, &w);
            if n > 0 { out.push((n, format!("[{title}] {role}: {}", text.chars().take(500).collect::<String>()))); }
        }
        out.sort_by_key(|u| std::cmp::Reverse(u.0));
        Ok(out.into_iter().take(8).map(|u| u.1).collect())
    }
}
