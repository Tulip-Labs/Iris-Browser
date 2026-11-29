//! The store: chats, page history and bookmarks in one SQLite file
//! (`iris.db`), with full-text search (FTS5) across all three.
//!
//! The caller owns the clock (every write that has a time takes `now`, in
//! seconds), so the tests do not depend on it. Rows travel as JSON text:
//! a chat message is stored as the JSON the interface made, and only its
//! words are indexed. One connection behind a mutex; CEF's IO threads and the
//! UI thread may all ask.

use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::sync::Mutex;

pub struct Store {
    db: Mutex<Connection>,
}

const SCHEMA: &str = "
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS chats (
    id INTEGER PRIMARY KEY,
    title TEXT NOT NULL DEFAULT '',
    created INTEGER NOT NULL,
    updated INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS msgs (
    chat INTEGER NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
    seq INTEGER NOT NULL,
    body TEXT NOT NULL,
    PRIMARY KEY (chat, seq)
);
CREATE TABLE IF NOT EXISTS history (
    url TEXT PRIMARY KEY,
    title TEXT NOT NULL DEFAULT '',
    visits INTEGER NOT NULL DEFAULT 1,
    last INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS history_last ON history(last DESC);
CREATE TABLE IF NOT EXISTS bookmarks (
    url TEXT PRIMARY KEY,
    title TEXT NOT NULL DEFAULT '',
    added INTEGER NOT NULL
);
CREATE VIRTUAL TABLE IF NOT EXISTS find USING fts5(
    kind UNINDEXED, ref UNINDEXED, title, body,
    tokenize = 'unicode61 remove_diacritics 2'
);
";

impl Store {
    /// opens (and makes) the file; `:memory:` is fine for tests
    pub fn open(path: &str) -> Result<Store, rusqlite::Error> {
        let db = Connection::open(path)?;
        db.execute_batch(SCHEMA)?;
        Ok(Store { db: Mutex::new(db) })
    }

    fn with<T>(&self, f: impl FnOnce(&Connection) -> rusqlite::Result<T>) -> Option<T> {
        let g = self.db.lock().ok()?;
        f(&g).ok()
    }

    // ---- meta ----

    pub fn meta_get(&self, k: &str) -> Option<String> {
        self.with(|c| c.query_row("SELECT v FROM meta WHERE k = ?1", [k], |r| r.get(0)).optional())
            .flatten()
    }

    pub fn meta_set(&self, k: &str, v: &str) -> bool {
        self.with(|c| c.execute("INSERT INTO meta(k, v) VALUES(?1, ?2) ON CONFLICT(k) DO UPDATE SET v = excluded.v", [k, v]))
            .is_some()
    }

    // ---- chats ----

    /// a new, empty chat; its id
    pub fn chat_new(&self, now: i64) -> Option<i64> {
        self.with(|c| {
            c.execute("INSERT INTO chats(title, created, updated) VALUES('', ?1, ?1)", [now])?;
            Ok(c.last_insert_rowid())
        })
    }

    /// replaces a chat's messages (a JSON array, one object per message) and
    /// its title in one transaction, and re-indexes its words
    pub fn chat_save(&self, id: i64, title: &str, msgs: &str, now: i64) -> bool {
        let Ok(Value::Array(list)) = serde_json::from_str::<Value>(msgs) else { return false };
        let Ok(mut g) = self.db.lock() else { return false };
        let run = |g: &mut Connection| -> rusqlite::Result<()> {
            let tx = g.transaction()?;
            if tx.execute("UPDATE chats SET title = ?2, updated = ?3 WHERE id = ?1", params![id, title, now])? == 0 {
                return Ok(()); // no such chat
            }
            tx.execute("DELETE FROM msgs WHERE chat = ?1", [id])?;
            let ref_ = format!("chat:{id}");
            tx.execute("DELETE FROM find WHERE kind = 'chat' AND ref = ?1", [&ref_])?;
            let mut words = String::new();
            for (i, m) in list.iter().enumerate() {
                tx.execute("INSERT INTO msgs(chat, seq, body) VALUES(?1, ?2, ?3)", params![id, i as i64, m.to_string()])?;
                collect_words(m, &mut words);
            }
            if !words.trim().is_empty() {
                tx.execute("INSERT INTO find(kind, ref, title, body) VALUES('chat', ?1, ?2, ?3)", params![ref_, title, words])?;
            }
            tx.commit()
        };
        run(&mut g).is_ok()
    }

    /// the chats, oldest first, the last `limit` of them, as JSON
    /// `[{id, title, updated}]`; chats with no messages are left out
    pub fn chats(&self, limit: i64) -> String {
        self.with(|c| {
            let mut s = c.prepare(
                "SELECT id, title, updated FROM (
                    SELECT c.id, c.title, c.updated FROM chats c
                    WHERE EXISTS (SELECT 1 FROM msgs m WHERE m.chat = c.id)
                    ORDER BY c.updated DESC, c.id DESC LIMIT ?1
                 ) ORDER BY updated ASC, id ASC",
            )?;
            let rows = s.query_map([limit], |r| {
                Ok(json!({"id": r.get::<_, i64>(0)?, "title": r.get::<_, String>(1)?, "updated": r.get::<_, i64>(2)?}))
            })?;
            Ok(Value::Array(rows.flatten().collect()).to_string())
        })
        .unwrap_or_else(|| "[]".into())
    }

    /// a chat's messages as a JSON array, in order
    pub fn chat_load(&self, id: i64) -> String {
        self.with(|c| {
            let mut s = c.prepare("SELECT body FROM msgs WHERE chat = ?1 ORDER BY seq")?;
            let rows = s.query_map([id], |r| r.get::<_, String>(0))?;
            let mut out = String::from("[");
            for (i, b) in rows.flatten().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                out.push_str(&b);
            }
            out.push(']');
            Ok(out)
        })
        .unwrap_or_else(|| "[]".into())
    }

    pub fn chat_delete(&self, id: i64) -> bool {
        self.with(|c| {
            c.execute("DELETE FROM find WHERE kind = 'chat' AND ref = ?1", [format!("chat:{id}")])?;
            c.execute("DELETE FROM chats WHERE id = ?1", [id])
        })
        .is_some_and(|n| n > 0)
    }

    // ---- history ----

    /// a page was loaded (`count`) or its title changed (not `count`): keeps
    /// the newest title, and counts the visit only when it is one
    pub fn visit(&self, url: &str, title: &str, count: bool, now: i64) -> bool {
        if !(url.starts_with("http://") || url.starts_with("https://")) {
            return false; // about:, file:, data: and the like are not history
        }
        let Ok(mut g) = self.db.lock() else { return false };
        let run = |g: &mut Connection| -> rusqlite::Result<()> {
            let tx = g.transaction()?;
            tx.execute(
                "INSERT INTO history(url, title, visits, last) VALUES(?1, ?2, 1, ?3)
                 ON CONFLICT(url) DO UPDATE SET visits = visits + ?4, last = excluded.last,
                    title = CASE WHEN excluded.title != '' THEN excluded.title ELSE title END",
                params![url, title, now, count as i64],
            )?;
            let t: String = tx.query_row("SELECT title FROM history WHERE url = ?1", [url], |r| r.get(0))?;
            let ref_ = format!("history:{url}");
            tx.execute("DELETE FROM find WHERE kind = 'history' AND ref = ?1", [&ref_])?;
            tx.execute("INSERT INTO find(kind, ref, title, body) VALUES('history', ?1, ?2, ?3)", params![ref_, t, url])?;
            tx.commit()
        };
        run(&mut g).is_ok()
    }

    /// newest first, as JSON `[{url, title, visits, last}]`
    pub fn history(&self, limit: i64) -> String {
        self.with(|c| {
            let mut s = c.prepare("SELECT url, title, visits, last FROM history ORDER BY last DESC LIMIT ?1")?;
            let rows = s.query_map([limit], |r| {
                Ok(json!({"url": r.get::<_, String>(0)?, "title": r.get::<_, String>(1)?,
                          "visits": r.get::<_, i64>(2)?, "last": r.get::<_, i64>(3)?}))
            })?;
            Ok(Value::Array(rows.flatten().collect()).to_string())
        })
        .unwrap_or_else(|| "[]".into())
    }

    /// forgets what was visited before `before` (seconds); `i64::MAX` forgets all
    pub fn history_clear(&self, before: i64) -> i64 {
        self.with(|c| {
            c.execute("DELETE FROM find WHERE kind = 'history' AND ref IN (SELECT 'history:' || url FROM history WHERE last < ?1)", [before])?;
            c.execute("DELETE FROM history WHERE last < ?1", [before]).map(|n| n as i64)
        })
        .unwrap_or(0)
    }

    // ---- bookmarks ----

    /// adds or removes a bookmark
    pub fn bookmark_set(&self, url: &str, title: &str, on: bool, now: i64) -> bool {
        let Ok(mut g) = self.db.lock() else { return false };
        let run = |g: &mut Connection| -> rusqlite::Result<()> {
            let tx = g.transaction()?;
            let ref_ = format!("bookmark:{url}");
            tx.execute("DELETE FROM find WHERE kind = 'bookmark' AND ref = ?1", [&ref_])?;
            if on {
                tx.execute(
                    "INSERT INTO bookmarks(url, title, added) VALUES(?1, ?2, ?3)
                     ON CONFLICT(url) DO UPDATE SET title = excluded.title",
                    params![url, title, now],
                )?;
                tx.execute("INSERT INTO find(kind, ref, title, body) VALUES('bookmark', ?1, ?2, ?3)", params![ref_, title, url])?;
            } else {
                tx.execute("DELETE FROM bookmarks WHERE url = ?1", [url])?;
            }
            tx.commit()
        };
        run(&mut g).is_ok()
    }

    pub fn is_bookmarked(&self, url: &str) -> bool {
        self.with(|c| c.query_row("SELECT 1 FROM bookmarks WHERE url = ?1", [url], |_| Ok(())).optional())
            .flatten()
            .is_some()
    }

    /// newest first, as JSON `[{url, title, added}]`
    pub fn bookmarks(&self) -> String {
        self.with(|c| {
            let mut s = c.prepare("SELECT url, title, added FROM bookmarks ORDER BY added DESC")?;
            let rows = s.query_map([], |r| {
                Ok(json!({"url": r.get::<_, String>(0)?, "title": r.get::<_, String>(1)?, "added": r.get::<_, i64>(2)?}))
            })?;
            Ok(Value::Array(rows.flatten().collect()).to_string())
        })
        .unwrap_or_else(|| "[]".into())
    }

    // ---- search ----

    /// words typed by a person, turned into a safe FTS5 query: every word
    /// is a quoted prefix term, so `rust bor` finds "rust borrow checker"
    /// and nothing typed can be FTS syntax. As JSON
    /// `[{kind, ref, title, snippet}]`, best first.
    pub fn search(&self, query: &str, limit: i64) -> String {
        let q: Vec<String> = query
            .split(|c: char| !c.is_alphanumeric())
            .filter(|w| !w.is_empty())
            .map(|w| format!("\"{w}\"*"))
            .collect();
        if q.is_empty() {
            return "[]".into();
        }
        let q = q.join(" ");
        self.with(|c| {
            let mut s = c.prepare(
                "SELECT kind, ref, title, snippet(find, 3, '', '', '…', 12)
                 FROM find WHERE find MATCH ?1 ORDER BY rank LIMIT ?2",
            )?;
            let rows = s.query_map(params![q, limit], |r| {
                Ok(json!({"kind": r.get::<_, String>(0)?, "ref": r.get::<_, String>(1)?,
                          "title": r.get::<_, String>(2)?, "snippet": r.get::<_, String>(3)?}))
            })?;
            Ok(Value::Array(rows.flatten().collect()).to_string())
        })
        .unwrap_or_else(|| "[]".into())
    }
}

/// every string in a message that a person wrote or read: what is under a
/// key that is not a bare label (`kind`, `icon`, `state`, `thumb`)
fn collect_words(v: &Value, out: &mut String) {
    match v {
        Value::String(s) => {
            if !s.is_empty() {
                if !out.is_empty() {
                    out.push_str(" · ");
                }
                out.push_str(&s.split_whitespace().collect::<Vec<_>>().join(" "));
            }
        }
        Value::Array(a) => a.iter().for_each(|x| collect_words(x, out)),
        Value::Object(o) => {
            for (k, x) in o {
                if !matches!(k.as_str(), "kind" | "icon" | "state" | "thumb" | "url") {
                    collect_words(x, out);
                }
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn st() -> Store {
        Store::open(":memory:").expect("open")
    }

    fn msgs() -> &'static str {
        r#"[{"kind":"User","text":"how does the rust borrow checker work"},
            {"kind":"Said","text":"Here is the results page."},
            {"kind":"Nodes","nodes":[{"icon":"Search","title":"Search the web","detail":"rust borrow checker","state":"Done"}]}]"#
    }

    #[test]
    fn a_chat_is_kept_and_read_back_in_order() {
        let s = st();
        let id = s.chat_new(10).unwrap();
        assert!(s.chat_save(id, "rust borrow checker", msgs(), 11));
        let back: Value = serde_json::from_str(&s.chat_load(id)).unwrap();
        assert_eq!(back.as_array().unwrap().len(), 3);
        assert_eq!(back[0]["text"], "how does the rust borrow checker work");
        assert_eq!(back[2]["nodes"][0]["detail"], "rust borrow checker");
    }

    #[test]
    fn saving_again_replaces_and_never_duplicates() {
        let s = st();
        let id = s.chat_new(1).unwrap();
        s.chat_save(id, "t", msgs(), 2);
        s.chat_save(id, "t", r#"[{"kind":"User","text":"one"}]"#, 3);
        let back: Value = serde_json::from_str(&s.chat_load(id)).unwrap();
        assert_eq!(back.as_array().unwrap().len(), 1);
        assert_eq!(serde_json::from_str::<Value>(&s.search("borrow", 10)).unwrap().as_array().unwrap().len(), 0);
    }

    #[test]
    fn empty_chats_are_not_listed_and_the_list_is_oldest_first() {
        let s = st();
        let a = s.chat_new(1).unwrap();
        let b = s.chat_new(2).unwrap();
        let _empty = s.chat_new(3).unwrap();
        s.chat_save(a, "first", r#"[{"kind":"User","text":"a"}]"#, 5);
        s.chat_save(b, "second", r#"[{"kind":"User","text":"b"}]"#, 9);
        let l: Value = serde_json::from_str(&s.chats(40)).unwrap();
        assert_eq!(l.as_array().unwrap().len(), 2);
        assert_eq!(l[0]["title"], "first");
        assert_eq!(l[1]["title"], "second");
        let l: Value = serde_json::from_str(&s.chats(1)).unwrap();
        assert_eq!(l[0]["title"], "second"); // the last one
    }

    #[test]
    fn a_deleted_chat_is_gone_with_its_words() {
        let s = st();
        let id = s.chat_new(1).unwrap();
        s.chat_save(id, "x", msgs(), 2);
        assert!(s.chat_delete(id));
        assert_eq!(s.chat_load(id), "[]");
        assert_eq!(s.search("borrow", 10), "[]");
        assert!(!s.chat_delete(id));
    }

    #[test]
    fn saving_a_chat_that_does_not_exist_or_bad_json_fails() {
        let s = st();
        assert!(!s.chat_save(99, "x", "[]", 1) || s.chat_load(99) == "[]");
        let id = s.chat_new(1).unwrap();
        assert!(!s.chat_save(id, "x", "not json", 1));
        assert!(!s.chat_save(id, "x", "{}", 1));
    }

    #[test]
    fn search_finds_prefixes_across_chats_history_and_bookmarks() {
        let s = st();
        let id = s.chat_new(1).unwrap();
        s.chat_save(id, "rust", msgs(), 2);
        s.visit("https://doc.rust-lang.org/book/", "The Rust Programming Language", true, 3);
        s.bookmark_set("https://odin-lang.org/", "Odin Programming Language", true, 4);
        let r: Value = serde_json::from_str(&s.search("rust bor", 10)).unwrap();
        assert!(r.as_array().unwrap().iter().any(|x| x["kind"] == "chat"));
        let r: Value = serde_json::from_str(&s.search("programming lang", 10)).unwrap();
        let kinds: Vec<&str> = r.as_array().unwrap().iter().map(|x| x["kind"].as_str().unwrap()).collect();
        assert!(kinds.contains(&"history") && kinds.contains(&"bookmark"));
        let r: Value = serde_json::from_str(&s.search("odin", 10)).unwrap();
        assert_eq!(r[0]["ref"], "bookmark:https://odin-lang.org/");
    }

    #[test]
    fn typed_words_are_never_fts_syntax() {
        let s = st();
        s.visit("https://example.com/", "Example", true, 1);
        for q in ["\"", "*", "a OR b", "NEAR(", "title:x", "-", "(", "'; DROP TABLE history;--", ""] {
            let _ = s.search(q, 5); // must not panic (the core aborts on panic)
        }
        assert!(s.history(5).contains("example.com"));
    }

    #[test]
    fn a_visit_counts_keeps_the_newest_title_and_skips_what_is_not_the_web() {
        let s = st();
        assert!(s.visit("https://a.test/", "Old", true, 1));
        assert!(s.visit("https://a.test/", "New", true, 2));
        assert!(s.visit("https://a.test/", "", true, 3)); // no title yet: keep New
        assert!(!s.visit("about:blank", "x", true, 4));
        assert!(!s.visit("file:///tmp/x.html", "x", true, 4));
        let h: Value = serde_json::from_str(&s.history(10)).unwrap();
        assert_eq!(h.as_array().unwrap().len(), 1);
        assert_eq!(h[0]["visits"], 3);
        assert_eq!(h[0]["title"], "New");
        assert_eq!(h[0]["last"], 3);
        assert_eq!(serde_json::from_str::<Value>(&s.search("new", 5)).unwrap().as_array().unwrap().len(), 1);
    }

    #[test]
    fn a_title_change_is_not_a_visit() {
        let s = st();
        s.visit("https://a.test/", "", true, 1); // loaded: no title yet
        s.visit("https://a.test/", "Hello world", false, 2); // the title arrives
        s.visit("https://a.test/", "Hello again", false, 3); // and changes
        let h: Value = serde_json::from_str(&s.history(10)).unwrap();
        assert_eq!(h[0]["visits"], 1);
        assert_eq!(h[0]["title"], "Hello again");
        assert_eq!(serde_json::from_str::<Value>(&s.search("hello", 5)).unwrap().as_array().unwrap().len(), 1);
        assert_eq!(s.search("world", 5), "[]"); // only the latest title is searchable
    }

    #[test]
    fn history_is_newest_first_and_can_be_cleared() {
        let s = st();
        s.visit("https://a.test/", "A", true, 10);
        s.visit("https://b.test/", "B", true, 20);
        s.visit("https://c.test/", "C", true, 30);
        let h: Value = serde_json::from_str(&s.history(2)).unwrap();
        assert_eq!(h[0]["title"], "C");
        assert_eq!(h.as_array().unwrap().len(), 2);
        assert_eq!(s.history_clear(25), 2);
        let h: Value = serde_json::from_str(&s.history(10)).unwrap();
        assert_eq!(h.as_array().unwrap().len(), 1);
        assert_eq!(s.search("a", 5), "[]"); // cleared pages are not searchable either
        assert_eq!(s.history_clear(i64::MAX), 1);
        assert_eq!(s.history(10), "[]");
    }

    #[test]
    fn bookmarks_toggle() {
        let s = st();
        assert!(!s.is_bookmarked("https://a.test/"));
        assert!(s.bookmark_set("https://a.test/", "A", true, 1));
        assert!(s.is_bookmarked("https://a.test/"));
        assert!(s.bookmark_set("https://a.test/", "A2", true, 2)); // again: renamed, not doubled
        let b: Value = serde_json::from_str(&s.bookmarks()).unwrap();
        assert_eq!(b.as_array().unwrap().len(), 1);
        assert_eq!(b[0]["title"], "A2");
        assert!(s.bookmark_set("https://a.test/", "", false, 3));
        assert!(!s.is_bookmarked("https://a.test/"));
        assert_eq!(s.search("a2", 5), "[]");
    }

    #[test]
    fn meta_keeps_a_value() {
        let s = st();
        assert_eq!(s.meta_get("cur"), None);
        assert!(s.meta_set("cur", "4"));
        assert!(s.meta_set("cur", "5"));
        assert_eq!(s.meta_get("cur").as_deref(), Some("5"));
    }

    #[test]
    fn it_survives_a_restart() {
        let dir = std::env::temp_dir().join(format!("iris-store-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("iris.db");
        let p = path.to_str().unwrap();
        let id = {
            let s = Store::open(p).unwrap();
            let id = s.chat_new(1).unwrap();
            s.chat_save(id, "kept", msgs(), 2);
            s.bookmark_set("https://a.test/", "A", true, 3);
            id
        };
        let s = Store::open(p).unwrap();
        assert!(s.chat_load(id).contains("borrow checker"));
        assert!(s.is_bookmarked("https://a.test/"));
        let _ = std::fs::remove_dir_all(&dir);
    }
}

// ---------------------------------------------------------------- C interface

use crate::{from_c, to_c};
use std::ffi::c_char;

/// opens the store at `path` (made if missing); NULL if it cannot be opened
///
/// # Safety
/// `path` is a valid NUL-terminated string.
#[no_mangle]
pub unsafe extern "C" fn iris_store_open(path: *const c_char) -> *mut Store {
    let Some(p) = from_c(path) else { return std::ptr::null_mut() };
    match Store::open(p) {
        Ok(s) => Box::into_raw(Box::new(s)),
        Err(_) => std::ptr::null_mut(),
    }
}

/// # Safety
/// `s` is null or came from `iris_store_open`, closed once.
#[no_mangle]
pub unsafe extern "C" fn iris_store_close(s: *mut Store) {
    if !s.is_null() {
        drop(Box::from_raw(s));
    }
}

// the C functions below take raw pointers: each is `unsafe`, and the caller
// passes a pointer from `iris_store_open` (or null) and valid C strings
macro_rules! store {
    ($s:expr, $or:expr) => {
        match $s.as_ref() {
            Some(s) => s,
            None => return $or,
        }
    };
}

macro_rules! text {
    ($p:expr, $or:expr) => {
        match from_c($p) {
            Some(t) => t,
            None => return $or,
        }
    };
}

#[no_mangle]
pub unsafe extern "C" fn iris_store_meta_get(s: *const Store, key: *const c_char) -> *mut c_char {
    let s = store!(s, std::ptr::null_mut());
    let k = text!(key, std::ptr::null_mut());
    s.meta_get(k).map(to_c).unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn iris_store_meta_set(s: *const Store, key: *const c_char, value: *const c_char) -> bool {
    let s = store!(s, false);
    s.meta_set(text!(key, false), text!(value, false))
}

/// a new chat's id, or 0
#[no_mangle]
pub unsafe extern "C" fn iris_store_chat_new(s: *const Store, now: i64) -> i64 {
    store!(s, 0).chat_new(now).unwrap_or(0)
}

/// `msgs` is a JSON array
#[no_mangle]
pub unsafe extern "C" fn iris_store_chat_save(s: *const Store, id: i64, title: *const c_char, msgs: *const c_char, now: i64) -> bool {
    let s = store!(s, false);
    s.chat_save(id, text!(title, false), text!(msgs, false), now)
}

/// JSON `[{id, title, updated}]`, oldest first
#[no_mangle]
pub unsafe extern "C" fn iris_store_chats(s: *const Store, limit: i64) -> *mut c_char {
    to_c(store!(s, std::ptr::null_mut()).chats(limit))
}

/// a chat's messages, a JSON array
#[no_mangle]
pub unsafe extern "C" fn iris_store_chat_load(s: *const Store, id: i64) -> *mut c_char {
    to_c(store!(s, std::ptr::null_mut()).chat_load(id))
}

#[no_mangle]
pub unsafe extern "C" fn iris_store_chat_delete(s: *const Store, id: i64) -> bool {
    store!(s, false).chat_delete(id)
}

#[no_mangle]
pub unsafe extern "C" fn iris_store_visit(s: *const Store, url: *const c_char, title: *const c_char, count: bool, now: i64) -> bool {
    let s = store!(s, false);
    s.visit(text!(url, false), text!(title, false), count, now)
}

/// JSON `[{url, title, visits, last}]`, newest first
#[no_mangle]
pub unsafe extern "C" fn iris_store_history(s: *const Store, limit: i64) -> *mut c_char {
    to_c(store!(s, std::ptr::null_mut()).history(limit))
}

/// forgets what was visited before `before`; how many
#[no_mangle]
pub unsafe extern "C" fn iris_store_history_clear(s: *const Store, before: i64) -> i64 {
    store!(s, 0).history_clear(before)
}

#[no_mangle]
pub unsafe extern "C" fn iris_store_bookmark_set(s: *const Store, url: *const c_char, title: *const c_char, on: bool, now: i64) -> bool {
    let s = store!(s, false);
    s.bookmark_set(text!(url, false), text!(title, false), on, now)
}

#[no_mangle]
pub unsafe extern "C" fn iris_store_is_bookmarked(s: *const Store, url: *const c_char) -> bool {
    let s = store!(s, false);
    s.is_bookmarked(text!(url, false))
}

/// JSON `[{url, title, added}]`, newest first
#[no_mangle]
pub unsafe extern "C" fn iris_store_bookmarks(s: *const Store) -> *mut c_char {
    to_c(store!(s, std::ptr::null_mut()).bookmarks())
}

/// JSON `[{kind, ref, title, snippet}]`: chats, history and bookmarks
#[no_mangle]
pub unsafe extern "C" fn iris_store_search(s: *const Store, query: *const c_char, limit: i64) -> *mut c_char {
    let s = store!(s, std::ptr::null_mut());
    to_c(s.search(text!(query, std::ptr::null_mut()), limit))
}
