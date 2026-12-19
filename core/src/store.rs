//! The store: what Iris itself keeps, in one SQLite file (`iris.db`).
//!
//! - containers: the named ones (Personal, Work, Social and School to start
//!   with, as in Brave), each with a colour and a place in the list. The
//!   private container and temporary ones are never written here.
//! - the sites where Shields are off
//! - history: one row per address, with its title, how often and when it was
//!   last opened, searched with FTS5 for the address bar. Pages in the private
//!   container never reach it.
//!
//! The caller owns the clock (writes take `now`, in seconds), so the tests do
//! not depend on it. Rows travel as JSON text. One connection behind a mutex.

use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::sync::Mutex;

pub struct Store {
    db: Mutex<Connection>,
}

const SCHEMA: &str = "
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS containers (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    color TEXT NOT NULL,
    icon TEXT NOT NULL DEFAULT '',
    pos INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS shields_off (host TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS history (
    id INTEGER PRIMARY KEY,
    url TEXT NOT NULL UNIQUE,
    title TEXT NOT NULL DEFAULT '',
    visits INTEGER NOT NULL DEFAULT 0,
    last INTEGER NOT NULL DEFAULT 0
);
CREATE VIRTUAL TABLE IF NOT EXISTS history_find USING fts5(
    url, title, content='history', content_rowid='id',
    tokenize = 'unicode61 remove_diacritics 2'
);
CREATE TRIGGER IF NOT EXISTS history_ai AFTER INSERT ON history BEGIN
    INSERT INTO history_find(rowid, url, title) VALUES (new.id, new.url, new.title);
END;
CREATE TRIGGER IF NOT EXISTS history_ad AFTER DELETE ON history BEGIN
    INSERT INTO history_find(history_find, rowid, url, title) VALUES ('delete', old.id, old.url, old.title);
END;
CREATE TRIGGER IF NOT EXISTS history_au AFTER UPDATE ON history BEGIN
    INSERT INTO history_find(history_find, rowid, url, title) VALUES ('delete', old.id, old.url, old.title);
    INSERT INTO history_find(rowid, url, title) VALUES (new.id, new.url, new.title);
END;
DROP TABLE IF EXISTS msgs;
DROP TABLE IF EXISTS vecs;
DROP TABLE IF EXISTS chats;
DROP TABLE IF EXISTS find;
";

/// Brave's four to start with; colours from Iris's container palette (tokens.edn)
pub const DEFAULT_CONTAINERS: [(&str, &str, &str); 4] = [
    ("personal", "Personal", "#3b82f6"),
    ("work", "Work", "#f59e0b"),
    ("social", "Social", "#ec4899"),
    ("school", "School", "#10b981"),
];

/// the file is yours alone (0600), and so are its -wal and -shm files
fn private_file(path: &str) {
    if path.is_empty() || path == ":memory:" || path.starts_with("file:") {
        return;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        let _ = std::fs::OpenOptions::new().create(true).append(true).mode(0o600).open(path);
        for f in [path.to_string(), format!("{path}-wal"), format!("{path}-shm")] {
            if let Ok(m) = std::fs::symlink_metadata(&f) {
                if m.is_file() && m.permissions().mode() & 0o077 != 0 {
                    let _ = std::fs::set_permissions(&f, std::fs::Permissions::from_mode(0o600));
                }
            }
        }
    }
}

/// a word of what was typed, safe inside an FTS5 query (a prefix search)
fn fts_term(w: &str) -> Option<String> {
    let clean: String = w.chars().filter(|c| c.is_alphanumeric()).collect();
    if clean.is_empty() {
        None
    } else {
        Some(format!("\"{clean}\"*"))
    }
}

impl Store {
    /// opens (and makes) the file; `:memory:` is fine for tests. The four
    /// containers are made the first time only: one the user deletes stays gone.
    pub fn open(path: &str) -> Result<Store, rusqlite::Error> {
        private_file(path);
        let db = Connection::open(path)?;
        db.execute_batch(SCHEMA)?;
        let seeded: Option<String> = db.query_row("SELECT v FROM meta WHERE k = 'containers_seeded'", [], |r| r.get(0)).optional()?;
        if seeded.is_none() {
            for (i, (id, name, color)) in DEFAULT_CONTAINERS.iter().enumerate() {
                db.execute("INSERT OR IGNORE INTO containers(id, name, color, pos) VALUES(?1, ?2, ?3, ?4)", params![id, name, color, i as i64])?;
            }
            db.execute("INSERT INTO meta(k, v) VALUES('containers_seeded', '1')", [])?;
        }
        Ok(Store { db: Mutex::new(db) })
    }

    fn with<T>(&self, f: impl FnOnce(&Connection) -> rusqlite::Result<T>) -> Option<T> {
        let g = self.db.lock().ok()?;
        f(&g).ok()
    }

    // ---- meta ----

    pub fn meta_get(&self, k: &str) -> Option<String> {
        self.with(|c| c.query_row("SELECT v FROM meta WHERE k = ?1", [k], |r| r.get(0)).optional()).flatten()
    }

    pub fn meta_set(&self, k: &str, v: &str) -> bool {
        self.with(|c| c.execute("INSERT INTO meta(k, v) VALUES(?1, ?2) ON CONFLICT(k) DO UPDATE SET v = excluded.v", [k, v])).is_some()
    }

    // ---- containers ----

    /// [{id, name, color, icon}], in their order
    pub fn containers(&self) -> String {
        self.with(|c| {
            let mut s = c.prepare("SELECT id, name, color, icon FROM containers ORDER BY pos, name")?;
            let rows = s.query_map([], |r| {
                Ok(json!({"id": r.get::<_, String>(0)?, "name": r.get::<_, String>(1)?, "color": r.get::<_, String>(2)?, "icon": r.get::<_, String>(3)?}))
            })?;
            Ok(Value::Array(rows.collect::<rusqlite::Result<Vec<_>>>()?).to_string())
        })
        .unwrap_or_else(|| "[]".into())
    }

    /// makes or changes one; the ids "private" and "tmp-…" are the engine's own
    pub fn container_put(&self, id: &str, name: &str, color: &str, icon: &str, pos: i64) -> bool {
        if id.is_empty() || id == "private" || id.starts_with("tmp-") {
            return false;
        }
        self.with(|c| {
            c.execute(
                "INSERT INTO containers(id, name, color, icon, pos) VALUES(?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT(id) DO UPDATE SET name = excluded.name, color = excluded.color, icon = excluded.icon, pos = excluded.pos",
                params![id, name, color, icon, pos],
            )
        })
        .is_some()
    }

    pub fn container_delete(&self, id: &str) -> bool {
        self.with(|c| c.execute("DELETE FROM containers WHERE id = ?1", [id])).map(|n| n > 0).unwrap_or(false)
    }

    // ---- Shields ----

    /// the hosts where Shields are off, as a JSON array
    pub fn shields_off(&self) -> String {
        self.with(|c| {
            let mut s = c.prepare("SELECT host FROM shields_off ORDER BY host")?;
            let rows = s.query_map([], |r| r.get::<_, String>(0))?;
            Ok(Value::Array(rows.collect::<rusqlite::Result<Vec<String>>>()?.into_iter().map(Value::String).collect()).to_string())
        })
        .unwrap_or_else(|| "[]".into())
    }

    pub fn shields_set(&self, host: &str, off: bool) -> bool {
        let host = host.trim().trim_start_matches("www.").to_lowercase();
        if host.is_empty() {
            return false;
        }
        self.with(|c| {
            if off {
                c.execute("INSERT OR IGNORE INTO shields_off(host) VALUES(?1)", [&host])
            } else {
                c.execute("DELETE FROM shields_off WHERE host = ?1", [&host])
            }
        })
        .is_some()
    }

    // ---- history ----

    /// a page was opened (or its title came)
    pub fn visit(&self, url: &str, title: &str, now: i64) -> bool {
        if !(url.starts_with("http://") || url.starts_with("https://")) {
            return false; // falkon:, file:, data: and the like are not history
        }
        self.with(|c| {
            c.execute(
                "INSERT INTO history(url, title, visits, last) VALUES(?1, ?2, 1, ?3)
                 ON CONFLICT(url) DO UPDATE SET visits = visits + 1, last = excluded.last,
                   title = CASE WHEN excluded.title = '' THEN title ELSE excluded.title END",
                params![url, title, now],
            )
        })
        .is_some()
    }

    pub fn set_title(&self, url: &str, title: &str) -> bool {
        if title.is_empty() {
            return false;
        }
        self.with(|c| c.execute("UPDATE history SET title = ?2 WHERE url = ?1 AND title <> ?2", params![url, title])).is_some()
    }

    /// what the address bar offers for what was typed: [{url, title}], the
    /// pages opened most and lately first
    pub fn suggest(&self, query: &str, limit: i64, now: i64) -> String {
        let terms: Vec<String> = query.split_whitespace().filter_map(fts_term).collect();
        if terms.is_empty() {
            return "[]".into();
        }
        let q = terms.join(" ");
        // frecency: visits, weighed down by days since the last one
        self.with(|c| {
            let mut s = c.prepare(
                "SELECT h.url, h.title FROM history_find f JOIN history h ON h.id = f.rowid
                 WHERE history_find MATCH ?1
                 ORDER BY (h.visits * 1.0) / (1.0 + (?3 - h.last) / 86400.0) DESC
                 LIMIT ?2",
            )?;
            let rows = s.query_map(params![q, limit, now], |r| Ok(json!({"url": r.get::<_, String>(0)?, "title": r.get::<_, String>(1)?})))?;
            Ok(Value::Array(rows.collect::<rusqlite::Result<Vec<_>>>()?).to_string())
        })
        .unwrap_or_else(|| "[]".into())
    }

    /// the pages opened most (and lately): the new-tab page's tiles
    pub fn top(&self, limit: i64, now: i64) -> String {
        self.with(|c| {
            let mut s = c.prepare("SELECT url, title FROM history ORDER BY (visits * 1.0) / (1.0 + (?2 - last) / 86400.0) DESC LIMIT ?1")?;
            let rows = s.query_map(params![limit, now], |r| Ok(json!({"url": r.get::<_, String>(0)?, "title": r.get::<_, String>(1)?})))?;
            Ok(Value::Array(rows.collect::<rusqlite::Result<Vec<_>>>()?).to_string())
        })
        .unwrap_or_else(|| "[]".into())
    }

    /// everything opened since `since` (seconds); 0 forgets all of it
    pub fn history_clear(&self, since: i64) -> bool {
        self.with(|c| c.execute("DELETE FROM history WHERE last >= ?1", [since])).is_some()
    }
}

// ---------------------------------------------------------------- C interface

use crate::{from_c, to_c};
use std::ffi::c_char;

/// # Safety
/// `path` is a NUL-terminated string.
#[no_mangle]
pub unsafe extern "C" fn iris_store_open(path: *const c_char) -> *mut Store {
    let Some(p) = from_c(path) else { return std::ptr::null_mut() };
    match Store::open(p) {
        Ok(s) => Box::into_raw(Box::new(s)),
        Err(_) => std::ptr::null_mut(),
    }
}

/// # Safety
/// `s` is null or from `iris_store_open`, closed once.
#[no_mangle]
pub unsafe extern "C" fn iris_store_close(s: *mut Store) {
    if !s.is_null() {
        drop(Box::from_raw(s));
    }
}

macro_rules! store_or {
    ($s:expr, $v:expr) => {
        match $s.as_ref() {
            Some(s) => s,
            None => return $v,
        }
    };
}

/// # Safety
/// `s` is live; `key` is NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn iris_store_meta_get(s: *const Store, key: *const c_char) -> *mut c_char {
    let s = store_or!(s, std::ptr::null_mut());
    let Some(k) = from_c(key) else { return std::ptr::null_mut() };
    s.meta_get(k).map(to_c).unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `s` is live; the strings are NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn iris_store_meta_set(s: *const Store, key: *const c_char, value: *const c_char) -> bool {
    let s = store_or!(s, false);
    let (Some(k), Some(v)) = (from_c(key), from_c(value)) else { return false };
    s.meta_set(k, v)
}

/// # Safety
/// `s` is live.
#[no_mangle]
pub unsafe extern "C" fn iris_store_containers(s: *const Store) -> *mut c_char {
    let s = store_or!(s, std::ptr::null_mut());
    to_c(s.containers())
}

/// # Safety
/// `s` is live; the strings are NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn iris_store_container_put(s: *const Store, id: *const c_char, name: *const c_char, color: *const c_char, icon: *const c_char, pos: i64) -> bool {
    let s = store_or!(s, false);
    let (Some(id), Some(n), Some(c), Some(i)) = (from_c(id), from_c(name), from_c(color), from_c(icon)) else { return false };
    s.container_put(id, n, c, i, pos)
}

/// # Safety
/// `s` is live; `id` is NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn iris_store_container_delete(s: *const Store, id: *const c_char) -> bool {
    let s = store_or!(s, false);
    let Some(id) = from_c(id) else { return false };
    s.container_delete(id)
}

/// # Safety
/// `s` is live.
#[no_mangle]
pub unsafe extern "C" fn iris_store_shields_off(s: *const Store) -> *mut c_char {
    let s = store_or!(s, std::ptr::null_mut());
    to_c(s.shields_off())
}

/// # Safety
/// `s` is live; `host` is NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn iris_store_shields_set(s: *const Store, host: *const c_char, off: bool) -> bool {
    let s = store_or!(s, false);
    let Some(h) = from_c(host) else { return false };
    s.shields_set(h, off)
}

/// # Safety
/// `s` is live; the strings are NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn iris_store_visit(s: *const Store, url: *const c_char, title: *const c_char, now: i64) -> bool {
    let s = store_or!(s, false);
    let (Some(u), Some(t)) = (from_c(url), from_c(title)) else { return false };
    s.visit(u, t, now)
}

/// # Safety
/// `s` is live; the strings are NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn iris_store_set_title(s: *const Store, url: *const c_char, title: *const c_char) -> bool {
    let s = store_or!(s, false);
    let (Some(u), Some(t)) = (from_c(url), from_c(title)) else { return false };
    s.set_title(u, t)
}

/// # Safety
/// `s` is live; `query` is NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn iris_store_suggest(s: *const Store, query: *const c_char, limit: i64, now: i64) -> *mut c_char {
    let s = store_or!(s, std::ptr::null_mut());
    let Some(q) = from_c(query) else { return std::ptr::null_mut() };
    to_c(s.suggest(q, limit, now))
}

/// # Safety
/// `s` is live.
#[no_mangle]
pub unsafe extern "C" fn iris_store_top(s: *const Store, limit: i64, now: i64) -> *mut c_char {
    let s = store_or!(s, std::ptr::null_mut());
    to_c(s.top(limit, now))
}

/// # Safety
/// `s` is live.
#[no_mangle]
pub unsafe extern "C" fn iris_store_history_clear(s: *const Store, since: i64) -> bool {
    let s = store_or!(s, false);
    s.history_clear(since)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn containers_start_with_four_and_stay_deleted() {
        let s = Store::open(":memory:").unwrap();
        let v: Value = serde_json::from_str(&s.containers()).unwrap();
        assert_eq!(v.as_array().unwrap().len(), 4);
        assert_eq!(v[0]["id"], "personal");
        assert!(s.container_delete("work"));
        assert!(s.container_put("bank", "Bank", "#111111", "", 9));
        let v: Value = serde_json::from_str(&s.containers()).unwrap();
        let ids: Vec<&str> = v.as_array().unwrap().iter().map(|c| c["id"].as_str().unwrap()).collect();
        assert_eq!(ids, ["personal", "social", "school", "bank"]);
        assert!(!s.container_put("private", "x", "#000", "", 0));
        assert!(!s.container_put("tmp-3", "x", "#000", "", 0));
    }

    #[test]
    fn shields_off_by_site() {
        let s = Store::open(":memory:").unwrap();
        assert!(s.shields_set("www.Example.com", true));
        assert!(s.shields_set("news.site", true));
        assert_eq!(s.shields_off(), r#"["example.com","news.site"]"#);
        assert!(s.shields_set("example.com", false));
        assert_eq!(s.shields_off(), r#"["news.site"]"#);
    }

    #[test]
    fn history_suggests_by_words_and_frecency() {
        let s = Store::open(":memory:").unwrap();
        let day = 86400;
        assert!(s.visit("https://docs.rust-lang.org/book/", "The Rust Book", 10 * day));
        assert!(s.visit("https://www.rust-lang.org/", "Rust Programming Language", 10 * day));
        assert!(s.visit("https://www.rust-lang.org/", "", 10 * day + 5));
        assert!(!s.visit("falkon:about", "About", 0));
        let v: Value = serde_json::from_str(&s.suggest("rust", 5, 11 * day)).unwrap();
        assert_eq!(v[0]["url"], "https://www.rust-lang.org/");
        assert_eq!(v[0]["title"], "Rust Programming Language");
        let v: Value = serde_json::from_str(&s.suggest("book ru", 5, 11 * day)).unwrap();
        assert_eq!(v.as_array().unwrap().len(), 1);
        assert_eq!(s.suggest("\"*)(", 5, 0), "[]");
        assert!(s.history_clear(0));
        assert_eq!(s.suggest("rust", 5, 0), "[]");
    }
}
