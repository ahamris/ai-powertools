//! Opens the databases of the assistant: private, versioned, and never changed by an update without a copy first.
use crate::l;
use rusqlite::{Connection, TransactionBehavior};
use std::fs::{self, OpenOptions, Permissions};
use std::io::ErrorKind;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;

/// One database file. Step n of `steps` brings it from version n to n+1; a released step is never edited, only followed by a new one.
pub struct Store { pub file: &'static str, pub steps: &'static [&'static str] }
pub const STORES: [(&str, &Store); 2] = [("conversations", &crate::db::STORE), ("memory", &crate::memory::STORE)];

fn problem(action: &str, path: &Path, error: impl std::fmt::Display) -> String { format!("Storage: {action} '{}': {error}", path.display()) }
/// Unique within this Mac, also when two programs do this at the same moment.
fn stamp() -> String {
    static N: AtomicU32 = AtomicU32::new(0);
    let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs();
    format!("{t}-{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed))
}
fn private_dir(d: &Path) -> Result<(), String> {
    fs::create_dir_all(d).map_err(|x| problem("create data directory", d, x))?;
    fs::set_permissions(d, Permissions::from_mode(0o700)).map_err(|x| problem("protect data directory", d, x))
}
/// Creates the file private from the start, and never empties one that exists.
fn private_file(path: &Path) -> Result<(), String> {
    match OpenOptions::new().write(true).create_new(true).mode(0o600).open(path) {
        Ok(_) => {}
        Err(x) if x.kind() == ErrorKind::AlreadyExists => {}
        Err(x) => return Err(problem("create database", path, x)),
    }
    if !fs::symlink_metadata(path).map_err(|x| problem("inspect database", path, x))?.is_file() { return Err(problem("open database", path, "expected a regular file")); }
    fs::set_permissions(path, Permissions::from_mode(0o600)).map_err(|x| problem("protect database", path, x))
}
fn version(c: &Connection) -> rusqlite::Result<usize> { c.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0)).map(|v| v.max(0) as usize) }
fn check(c: &Connection) -> Result<(), String> {
    let r: String = c.query_row("PRAGMA integrity_check(1)", [], |r| r.get(0)).map_err(|x| x.to_string())?;
    if r == "ok" { Ok(()) } else { Err(r) }
}
fn stem(s: &Store) -> &str { s.file.trim_end_matches(".sqlite") }
pub fn backups(map: &Path) -> PathBuf { map.join("Backups") }

pub fn open(map: &Path, s: &Store) -> Result<Connection, String> {
    private_dir(map)?;
    let path = map.join(s.file);
    private_file(&path)?;
    let bad = |x: rusqlite::Error| match x.sqlite_error_code() {
        Some(rusqlite::ErrorCode::NotADatabase | rusqlite::ErrorCode::DatabaseCorrupt) => damaged(&path),
        _ => problem("open database", &path, x),
    };
    let mut c = Connection::open(&path).map_err(bad)?;
    c.busy_timeout(Duration::from_secs(5)).map_err(bad)?;
    c.execute_batch("PRAGMA foreign_keys=ON").map_err(bad)?;
    let now = version(&c).map_err(bad)?;
    if now > s.steps.len() {
        return Err(format!("{} '{}'", l("Deze gegevens zijn gemaakt door een nieuwere versie van AI PowerTools. Werk de app bij; er is niets gewijzigd.", "This data was made by a newer version of AI PowerTools. Update the app; nothing was changed."), path.display()));
    }
    if now == s.steps.len() { return Ok(c); }
    // Something is in it already: check it and put a copy aside before changing anything.
    if c.query_row("SELECT count(*) FROM sqlite_master", [], |r| r.get::<_, i64>(0)).map_err(bad)? > 0 {
        check(&c).map_err(|_| damaged(&path))?;
        copy(map, s, &c, now)?;
    }
    let t = c.transaction_with_behavior(TransactionBehavior::Immediate).map_err(bad)?;
    // Another program may have done it while this one waited. All steps or none.
    for (n, step) in s.steps.iter().enumerate().skip(version(&t).map_err(bad)?) {
        t.execute_batch(step).map_err(|x| problem(&format!("update to version {}, nothing was changed,", n + 1), &path, x))?;
        t.pragma_update(None, "user_version", (n + 1) as i64).map_err(bad)?;
    }
    t.commit().map_err(bad)?;
    Ok(c)
}
fn damaged(path: &Path) -> String {
    format!("{} '{}'", l("Dit bestand is beschadigd en is niet gewijzigd. In docs/STORAGE.md staat hoe je een reservekopie terugzet.", "This file is damaged and was not changed. See docs/STORAGE.md for putting back a copy."), path.display())
}
/// A complete, checked copy in Backups. Copies are never overwritten or removed.
fn copy(map: &Path, s: &Store, c: &Connection, version: usize) -> Result<PathBuf, String> {
    let d = backups(map); private_dir(&d)?;
    let to = d.join(format!("{}-v{version}-{}.sqlite", stem(s), stamp()));
    // SQLite wants to create the file itself; the folder is already private.
    let r = c.execute("VACUUM INTO ?1", [to.to_string_lossy()]).map_err(|x| x.to_string()).and_then(|_| private_file(&to)).and_then(|_| Connection::open(&to).map_err(|x| x.to_string())).and_then(|k| check(&k));
    if let Err(x) = r { let _ = fs::remove_file(&to); return Err(problem("make a copy before the update, nothing was changed,", &to, x)); }
    Ok(to)
}
/// Puts back the newest healthy copy. What was there is set aside, never deleted. The app must be closed.
pub fn restore(map: &Path, s: &Store) -> Result<(PathBuf, Option<PathBuf>), String> {
    let d = backups(map);
    let mut all: Vec<_> = fs::read_dir(&d).map_err(|x| problem("read copies", &d, x))?.flatten()
        .filter(|f| f.file_name().to_string_lossy().starts_with(&format!("{}-v", stem(s))) && f.path().extension().is_some_and(|x| x == "sqlite"))
        .filter_map(|f| Some((f.metadata().ok()?.modified().ok()?, f.path()))).collect();
    all.sort();
    let from = all.into_iter().rev().map(|x| x.1).find(|p| Connection::open(p).is_ok_and(|c| check(&c).is_ok() && version(&c).is_ok_and(|v| v <= s.steps.len())))
        .ok_or_else(|| problem("find a healthy copy", &d, "none"))?;
    let (path, mark) = (map.join(s.file), stamp());
    // Complete under another name first, so a crash halfway never leaves half a database.
    let new = map.join(format!("{}-restoring-{mark}", stem(s)));
    private_file(&new)?;
    fs::copy(&from, &new).and_then(|_| fs::File::open(&new)?.sync_all()).map_err(|x| problem("copy", &from, x))?;
    let mut aside = None;
    // A leftover journal belongs to the old file; SQLite would apply it to the restored one.
    for end in ["", "-journal", "-wal", "-shm"] {
        let old = map.join(format!("{}{end}", s.file));
        if !old.exists() { continue; }
        let to = d.join(format!("replaced-{}-{mark}.sqlite{end}", stem(s)));
        fs::rename(&old, &to).map_err(|x| problem("set aside", &old, x))?;
        if end.is_empty() { aside = Some(to); }
    }
    fs::rename(&new, &path).map_err(|x| problem("put back", &path, x))?;
    Ok((from, aside))
}
