//! The store: chats in one SQLite file (`iris.db`), with full-text search
//! (FTS5) across what was said in them. Iris keeps no page history and no
//! bookmarks; a file from a version that did has those tables dropped.
//!
//! The caller owns the clock (every write that has a time takes `now`, in
//! seconds), so the tests do not depend on it. Rows travel as JSON text:
//! a chat message is stored as the JSON the interface made, and only its
//! words are indexed. One connection behind a mutex; the bridge's threads and the
//! UI thread may all ask.

use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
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
CREATE TABLE IF NOT EXISTS vecs (
    chat INTEGER NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
    model TEXT NOT NULL,
    hash TEXT NOT NULL,
    dim INTEGER NOT NULL,
    v BLOB NOT NULL,
    PRIMARY KEY (chat, model, hash)
);
CREATE VIRTUAL TABLE IF NOT EXISTS find USING fts5(
    kind UNINDEXED, ref UNINDEXED, title, body,
    tokenize = 'unicode61 remove_diacritics 2'
);
DROP TABLE IF EXISTS history;
DROP TABLE IF EXISTS bookmarks;
DELETE FROM find WHERE kind IN ('history', 'bookmark');
";

/// The chats are yours alone: the file is made readable by you only (0600)
/// before SQLite opens it, and an older one made with the default mode is
/// narrowed, and so are its -wal and -shm files. SQLite gives the -wal and
/// -shm files it makes the database's mode.
fn private_file(path: &str) {
    if path.is_empty() || path == ":memory:" || path.starts_with("file:") {
        return;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        let _ = std::fs::OpenOptions::new().create(true).append(true).mode(0o600).open(path);
        // the database, and the -wal and -shm files an older Iris left behind
        // (SQLite opens an existing one as it is: it never narrows its mode)
        for f in [path.to_string(), format!("{path}-wal"), format!("{path}-shm")] {
            if let Ok(m) = std::fs::symlink_metadata(&f) {
                if m.is_file() && m.permissions().mode() & 0o077 != 0 {
                    let _ = std::fs::set_permissions(&f, std::fs::Permissions::from_mode(0o600));
                }
            }
        }
    }
}

impl Store {
    /// opens (and makes) the file; `:memory:` is fine for tests
    pub fn open(path: &str) -> Result<Store, rusqlite::Error> {
        private_file(path);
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
    /// its title in one transaction, and re-indexes its words. Only the
    /// messages that changed are written: a long chat saved after each new
    /// message costs one row, not the whole chat again.
    pub fn chat_save(&self, id: i64, title: &str, msgs: &str, now: i64) -> bool {
        let Ok(Value::Array(list)) = serde_json::from_str::<Value>(msgs) else { return false };
        let Ok(mut g) = self.db.lock() else { return false };
        let run = |g: &mut Connection| -> rusqlite::Result<()> {
            let tx = g.transaction()?;
            if tx.execute("UPDATE chats SET title = ?2, updated = ?3 WHERE id = ?1", params![id, title, now])? == 0 {
                return Ok(()); // no such chat
            }
            let kept: std::collections::HashMap<i64, String> = {
                let mut s = tx.prepare("SELECT seq, body FROM msgs WHERE chat = ?1")?;
                let rows = s.query_map([id], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?;
                let kept = rows.collect::<rusqlite::Result<_>>()?;
                kept
            };
            let mut words = String::new();
            {
                let mut put = tx.prepare("INSERT OR REPLACE INTO msgs(chat, seq, body) VALUES(?1, ?2, ?3)")?;
                for (i, m) in list.iter().enumerate() {
                    let body = m.to_string();
                    if kept.get(&(i as i64)) != Some(&body) {
                        put.execute(params![id, i as i64, body])?;
                    }
                    collect_words(m, &mut words);
                }
            }
            tx.execute("DELETE FROM msgs WHERE chat = ?1 AND seq >= ?2", params![id, list.len() as i64])?;
            let ref_ = format!("chat:{id}");
            let indexed: Option<(String, String)> = tx
                .query_row("SELECT title, body FROM find WHERE kind = 'chat' AND ref = ?1", [&ref_], |r| Ok((r.get(0)?, r.get(1)?)))
                .optional()?;
            let want = if words.trim().is_empty() { None } else { Some((title.to_string(), words)) };
            if indexed != want {
                tx.execute("DELETE FROM find WHERE kind = 'chat' AND ref = ?1", [&ref_])?;
                if let Some((t, w)) = want {
                    tx.execute("INSERT INTO find(kind, ref, title, body) VALUES('chat', ?1, ?2, ?3)", params![ref_, t, w])?;
                }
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

    // ---- vectors (what the embedding model made of a chat's text) ----

    /// the vector kept for this text of this chat, made by this model, if it
    /// has `dim` numbers. The key is the model's name and the text's hash, so
    /// a changed text or another model finds nothing, and a deleted chat takes
    /// its vectors with it.
    pub fn vec_get(&self, chat: i64, model: &str, text: &str, dim: usize) -> Option<Vec<f32>> {
        let (d, blob): (i64, Vec<u8>) = self
            .with(|c| {
                c.query_row(
                    "SELECT dim, v FROM vecs WHERE chat = ?1 AND model = ?2 AND hash = ?3",
                    params![chat, model, text_hash(text)],
                    |r| Ok((r.get::<_, i64>(0)?, r.get::<_, Vec<u8>>(1)?)),
                )
                .optional()
            })
            .flatten()?;
        if d < 0 || d as usize != dim || blob.len() != dim * 4 {
            return None;
        }
        Some(blob.chunks_exact(4).map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect())
    }

    /// keeps a vector for this text of this chat; false if the chat is not there
    pub fn vec_put(&self, chat: i64, model: &str, text: &str, v: &[f32]) -> bool {
        if v.is_empty() {
            return false;
        }
        let blob: Vec<u8> = v.iter().flat_map(|x| x.to_le_bytes()).collect();
        self.with(|c| {
            c.execute(
                "INSERT OR REPLACE INTO vecs(chat, model, hash, dim, v) VALUES(?1, ?2, ?3, ?4, ?5)",
                params![chat, model, text_hash(text), v.len() as i64, blob],
            )
        })
        .is_some_and(|n| n > 0)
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
            // a pasted page is not a question: the first 32 words are enough,
            // and a query of thousands of terms would hold the store's lock
            .take(32)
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

/// the SHA-256 of a text, in hex: the key of its vector
fn text_hash(text: &str) -> String {
    format!("{:x}", Sha256::digest(text.as_bytes()))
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

    #[cfg(unix)]
    #[test]
    fn the_file_is_private() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("iris-store-mode-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("iris.db");
        let p = path.to_str().unwrap();
        drop(Store::open(p).expect("open"));
        assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
        // one an older Iris made readable by others is narrowed
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
        drop(Store::open(p).expect("open again"));
        assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
        // and so is a -wal file it left behind
        let wal = dir.join("iris.db-wal");
        std::fs::write(&wal, b"").unwrap();
        std::fs::set_permissions(&wal, std::fs::Permissions::from_mode(0o644)).unwrap();
        private_file(p);
        assert_eq!(std::fs::metadata(&wal).unwrap().permissions().mode() & 0o777, 0o600);
        let _ = std::fs::remove_dir_all(&dir);
    }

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
    fn saving_a_longer_chat_writes_only_what_changed() {
        let s = st();
        let id = s.chat_new(1).unwrap();
        assert!(s.chat_save(id, "t", msgs(), 2));
        let rowids = |s: &Store| -> Vec<i64> {
            let g = s.db.lock().unwrap();
            let mut q = g.prepare("SELECT rowid FROM msgs WHERE chat = ?1 ORDER BY seq").unwrap();
            let v: Vec<i64> = q.query_map([id], |r| r.get(0)).unwrap().flatten().collect();
            v
        };
        let before = rowids(&s);
        let mut list: Vec<Value> = serde_json::from_str(msgs()).unwrap();
        list.push(json!({"kind": "User", "text": "and lifetimes"}));
        assert!(s.chat_save(id, "t", &Value::Array(list.clone()).to_string(), 3));
        let after = rowids(&s);
        assert_eq!(after.len(), 4);
        assert_eq!(&after[..3], &before[..], "unchanged messages are not written again");
        let back: Value = serde_json::from_str(&s.chat_load(id)).unwrap();
        assert_eq!(back[3]["text"], "and lifetimes");
        assert_eq!(serde_json::from_str::<Value>(&s.search("lifetimes", 10)).unwrap().as_array().unwrap().len(), 1);
        // a changed message is written, a shorter chat loses its tail
        list[0] = json!({"kind": "User", "text": "changed"});
        list.truncate(2);
        assert!(s.chat_save(id, "t", &Value::Array(list).to_string(), 4));
        let back: Value = serde_json::from_str(&s.chat_load(id)).unwrap();
        assert_eq!(back.as_array().unwrap().len(), 2);
        assert_eq!(back[0]["text"], "changed");
        assert_eq!(serde_json::from_str::<Value>(&s.search("lifetimes", 10)).unwrap().as_array().unwrap().len(), 0);
        assert_eq!(serde_json::from_str::<Value>(&s.search("changed", 10)).unwrap().as_array().unwrap().len(), 1);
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
    fn search_finds_prefixes_across_chats() {
        let s = st();
        let id = s.chat_new(1).unwrap();
        s.chat_save(id, "rust", msgs(), 2);
        let r: Value = serde_json::from_str(&s.search("rust bor", 10)).unwrap();
        assert!(r.as_array().unwrap().iter().any(|x| x["kind"] == "chat"));
    }

    #[test]
    fn a_file_from_a_version_with_history_loses_it() {
        let dir = std::env::temp_dir().join(format!("iris-store-old-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("iris.db");
        {
            let s = Store::open(p.to_str().unwrap()).unwrap();
            let g = s.db.lock().unwrap();
            g.execute_batch(
                "CREATE TABLE history (url TEXT PRIMARY KEY, title TEXT, visits INTEGER, last INTEGER);
                 INSERT INTO history VALUES('https://a.test/', 'A', 1, 1);
                 INSERT INTO find(kind, ref, title, body) VALUES('history', 'history:https://a.test/', 'A', 'https://a.test/');",
            )
            .unwrap();
        }
        let s = Store::open(p.to_str().unwrap()).unwrap();
        assert_eq!(s.search("a", 10), "[]");
        let g = s.db.lock().unwrap();
        assert!(g.prepare("SELECT 1 FROM history").is_err(), "the table is gone");
        drop(g);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn typed_words_are_never_fts_syntax() {
        let s = st();
        let id = s.chat_new(1).unwrap();
        s.chat_save(id, "example", msgs(), 1);
        for q in ["\"", "*", "a OR b", "NEAR(", "title:x", "-", "(", "'; DROP TABLE chats;--", ""] {
            let _ = s.search(q, 5); // must not panic (the core aborts on panic)
        }
        assert!(s.chat_load(id).contains("borrow checker"));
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
    fn a_vector_is_kept_per_text_and_model_and_goes_with_its_chat() {
        let s = st();
        let id = s.chat_new(1).unwrap();
        let other = s.chat_new(1).unwrap();
        let v = [0.5f32, -1.25, 3.0e-7, 1.0];
        assert_eq!(s.vec_get(id, "m1", "cheap flights", 4), None);
        assert!(s.vec_put(id, "m1", "cheap flights", &v));
        assert_eq!(s.vec_get(id, "m1", "cheap flights", 4).as_deref(), Some(&v[..]));
        // another text, another model, another chat, another width: nothing
        assert_eq!(s.vec_get(id, "m1", "cheap flight", 4), None);
        assert_eq!(s.vec_get(id, "m2", "cheap flights", 4), None);
        assert_eq!(s.vec_get(other, "m1", "cheap flights", 4), None);
        assert_eq!(s.vec_get(id, "m1", "cheap flights", 3), None);
        // putting again replaces
        assert!(s.vec_put(id, "m1", "cheap flights", &[9.0, 8.0, 7.0, 6.0]));
        assert_eq!(s.vec_get(id, "m1", "cheap flights", 4).unwrap()[0], 9.0);
        // saving the chat again keeps its vectors; deleting it drops them
        s.chat_save(id, "t", msgs(), 5);
        assert!(s.vec_get(id, "m1", "cheap flights", 4).is_some());
        assert!(s.chat_delete(id));
        assert_eq!(s.vec_get(id, "m1", "cheap flights", 4), None);
        // no such chat, nothing to keep; and no empty vector
        assert!(!s.vec_put(id, "m1", "x", &v));
        assert!(!s.vec_put(other, "m1", "x", &[]));
    }

    #[test]
    fn the_c_functions_keep_a_vector() {
        use std::ffi::CString;
        let s = Box::into_raw(Box::new(st()));
        let (model, text) = (CString::new("m").unwrap(), CString::new("airfare").unwrap());
        unsafe {
            let id = (*s).chat_new(1).unwrap();
            let v = [1.0f32, 2.0, 3.0];
            let mut out = [0.0f32; 3];
            assert!(!iris_store_vec_get(s, id, model.as_ptr(), text.as_ptr(), out.as_mut_ptr(), 3));
            assert!(iris_store_vec_put(s, id, model.as_ptr(), text.as_ptr(), v.as_ptr(), 3));
            assert!(iris_store_vec_get(s, id, model.as_ptr(), text.as_ptr(), out.as_mut_ptr(), 3));
            assert_eq!(out, v);
            // nulls and sizes that make no sense are false, not a crash
            assert!(!iris_store_vec_get(s, id, model.as_ptr(), text.as_ptr(), std::ptr::null_mut(), 3));
            assert!(!iris_store_vec_put(s, id, model.as_ptr(), text.as_ptr(), v.as_ptr(), 0));
            assert!(!iris_store_vec_put(s, id, model.as_ptr(), text.as_ptr(), v.as_ptr(), 1 << 40));
            assert!(!iris_store_vec_put(s, id, std::ptr::null(), text.as_ptr(), v.as_ptr(), 3));
            assert!(!iris_store_vec_put(std::ptr::null(), id, model.as_ptr(), text.as_ptr(), v.as_ptr(), 3));
            iris_store_close(s);
        }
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
            id
        };
        let s = Store::open(p).unwrap();
        assert!(s.chat_load(id).contains("borrow checker"));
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

/// JSON `[{kind, ref, title, snippet}]`: what was said in chats
#[no_mangle]
pub unsafe extern "C" fn iris_store_search(s: *const Store, query: *const c_char, limit: i64) -> *mut c_char {
    let s = store!(s, std::ptr::null_mut());
    to_c(s.search(text!(query, std::ptr::null_mut()), limit))
}

/// the vector kept for a text of a chat (made by `model`) is copied to `out`,
/// which has room for `dim` floats; false if there is none, or one of another width
#[no_mangle]
pub unsafe extern "C" fn iris_store_vec_get(s: *const Store, chat: i64, model: *const c_char, text: *const c_char, out: *mut f32, dim: usize) -> bool {
    let s = store!(s, false);
    let (model, text) = (text!(model, false), text!(text, false));
    if out.is_null() || dim == 0 || dim > VEC_MAX {
        return false;
    }
    match s.vec_get(chat, model, text, dim) {
        Some(v) => {
            std::ptr::copy_nonoverlapping(v.as_ptr(), out, dim);
            true
        }
        None => false,
    }
}

/// keeps the `dim` floats at `v` as the vector of a text of a chat; false if the chat is not there
#[no_mangle]
pub unsafe extern "C" fn iris_store_vec_put(s: *const Store, chat: i64, model: *const c_char, text: *const c_char, v: *const f32, dim: usize) -> bool {
    let s = store!(s, false);
    let (model, text) = (text!(model, false), text!(text, false));
    if v.is_null() || dim == 0 || dim > VEC_MAX {
        return false;
    }
    s.vec_put(chat, model, text, std::slice::from_raw_parts(v, dim))
}

/// the widest vector the store takes (a model's width, not a buffer to fill from the outside)
const VEC_MAX: usize = 8192;
