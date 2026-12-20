//! The store, one SQLite file: saved pages and their `#tags`, history, and
//! the sites where Shields are off. There are no bookmark folders: a page is
//! found by its tags, its container, its words.
//!
//! Pages in private containers never reach history. The caller gives the
//! clock (`now`, in seconds), so tests do not depend on it.

use crate::query::Space;
use rusqlite::{Connection, OptionalExtension, params, params_from_iter};
use std::path::Path;

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("store: {0}")]
    Sql(#[from] rusqlite::Error),
}

pub type Result<T> = std::result::Result<T, StoreError>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedPage {
    pub id: i64,
    pub url: String,
    pub title: String,
    pub favicon_path: Option<String>,
    /// the persistent container it was saved from; None for `@default`
    pub container: Option<String>,
    pub tags: Vec<String>,
    pub created_at: i64,
}

impl SavedPage {
    pub fn space(&self) -> Space {
        self.container.clone().map_or(Space::Default, Space::Named)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Visit {
    pub url: String,
    pub title: String,
}

const SCHEMA: &str = "
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
CREATE TABLE IF NOT EXISTS pages (
    id INTEGER PRIMARY KEY,
    url TEXT NOT NULL UNIQUE,
    title TEXT NOT NULL DEFAULT '',
    favicon_path TEXT,
    container TEXT,
    created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS page_tags (
    page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
    tag TEXT NOT NULL,
    PRIMARY KEY (page_id, tag)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS page_tags_by_tag ON page_tags(tag);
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
CREATE TRIGGER IF NOT EXISTS history_au AFTER UPDATE OF url, title ON history BEGIN
    INSERT INTO history_find(history_find, rowid, url, title) VALUES ('delete', old.id, old.url, old.title);
    INSERT INTO history_find(rowid, url, title) VALUES (new.id, new.url, new.title);
END;
";

/// a word of what was typed, safe inside an FTS5 query (as a prefix)
fn fts_term(w: &str) -> Option<String> {
    let clean: String = w.chars().filter(|c| c.is_alphanumeric()).collect();
    (!clean.is_empty()).then(|| format!("\"{clean}\"*"))
}

fn like_term(text: &str) -> String {
    let escaped = text.to_lowercase().replace('\\', "\\\\").replace('%', "\\%").replace('_', "\\_");
    format!("%{escaped}%")
}

/// history worth keeping: web pages, not internal or data addresses
fn recordable(url: &str) -> bool {
    url.starts_with("https://") || url.starts_with("http://")
}

pub struct Store {
    db: Connection,
}

impl Store {
    pub fn open(path: &Path) -> Result<Store> {
        let db = Connection::open(path)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
        }
        Self::init(db)
    }

    #[cfg(test)]
    pub fn memory() -> Result<Store> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(db: Connection) -> Result<Store> {
        db.execute_batch(SCHEMA)?;
        Ok(Store { db })
    }

    // ---- saved pages ----

    /// saves (or re-tags) a page; its tags become exactly `tags`
    pub fn save_page(&mut self, page: &SavedPage) -> Result<i64> {
        let tx = self.db.transaction()?;
        tx.execute(
            "INSERT INTO pages(url, title, favicon_path, container, created_at) VALUES(?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(url) DO UPDATE SET title = excluded.title,
                 favicon_path = COALESCE(excluded.favicon_path, pages.favicon_path),
                 container = excluded.container",
            params![page.url, page.title, page.favicon_path, page.container, page.created_at],
        )?;
        let id: i64 = tx.query_row("SELECT id FROM pages WHERE url = ?1", [&page.url], |r| r.get(0))?;
        tx.execute("DELETE FROM page_tags WHERE page_id = ?1", [id])?;
        for t in &page.tags {
            tx.execute("INSERT OR IGNORE INTO page_tags(page_id, tag) VALUES(?1, ?2)", params![id, t])?;
        }
        tx.commit()?;
        Ok(id)
    }

    pub fn remove_page(&self, url: &str) -> Result<bool> {
        Ok(self.db.execute("DELETE FROM pages WHERE url = ?1", [url])? > 0)
    }

    pub fn page(&self, url: &str) -> Result<Option<SavedPage>> {
        let id: Option<i64> = self.db.query_row("SELECT id FROM pages WHERE url = ?1", [url], |r| r.get(0)).optional()?;
        match id {
            Some(id) => Ok(self.pages_where("p.id = ?", vec![id.into()], 1)?.pop()),
            None => Ok(None),
        }
    }

    /// pages with every one of `tags`, from `container` (None: any), whose
    /// title or address holds `text`, newest first
    pub fn find_pages(&self, tags: &[String], container: Option<&Space>, text: &str, limit: usize) -> Result<Vec<SavedPage>> {
        let mut clauses = Vec::new();
        let mut args: Vec<rusqlite::types::Value> = Vec::new();
        for t in tags {
            clauses.push("EXISTS (SELECT 1 FROM page_tags x WHERE x.page_id = p.id AND x.tag = ?)");
            args.push(t.clone().into());
        }
        match container {
            Some(Space::Named(slug)) => {
                clauses.push("p.container = ?");
                args.push(slug.clone().into());
            }
            Some(Space::Default) => clauses.push("p.container IS NULL"),
            Some(Space::Private(_)) => return Ok(Vec::new()),
            None => {}
        }
        if !text.trim().is_empty() {
            clauses.push("(lower(p.title) LIKE ? ESCAPE '\\' OR lower(p.url) LIKE ? ESCAPE '\\')");
            let like = like_term(text.trim());
            args.push(like.clone().into());
            args.push(like.into());
        }
        let filter = if clauses.is_empty() { "1".to_owned() } else { clauses.join(" AND ") };
        self.pages_where(&filter, args, limit)
    }

    fn pages_where(&self, filter: &str, args: Vec<rusqlite::types::Value>, limit: usize) -> Result<Vec<SavedPage>> {
        let sql = format!(
            "SELECT p.id, p.url, p.title, p.favicon_path, p.container, p.created_at,
                    COALESCE((SELECT group_concat(tag, ' ') FROM (SELECT tag FROM page_tags t WHERE t.page_id = p.id ORDER BY tag)), '')
             FROM pages p WHERE {filter} ORDER BY p.created_at DESC, p.id DESC LIMIT {limit}"
        );
        let mut st = self.db.prepare(&sql)?;
        let rows = st.query_map(params_from_iter(args), |r| {
            let tags: String = r.get(6)?;
            Ok(SavedPage {
                id: r.get(0)?,
                url: r.get(1)?,
                title: r.get(2)?,
                favicon_path: r.get(3)?,
                container: r.get(4)?,
                created_at: r.get(5)?,
                tags: tags.split_whitespace().map(str::to_owned).collect(),
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// the tags in use, most used first
    pub fn top_tags(&self, limit: usize) -> Result<Vec<(String, u32)>> {
        let mut st = self.db.prepare("SELECT tag, count(*) AS n FROM page_tags GROUP BY tag ORDER BY n DESC, tag LIMIT ?1")?;
        let rows = st.query_map([limit as i64], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn tags_like(&self, prefix: &str, limit: usize) -> Result<Vec<String>> {
        let mut st =
            self.db.prepare("SELECT tag FROM page_tags WHERE tag LIKE ?1 ESCAPE '\\' GROUP BY tag ORDER BY count(*) DESC, tag LIMIT ?2")?;
        let pat = format!("{}%", prefix.to_lowercase().replace('\\', "\\\\").replace('%', "\\%").replace('_', "\\_"));
        let rows = st.query_map(params![pat, limit as i64], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// how many saved pages each container holds
    pub fn container_counts(&self) -> Result<Vec<(Option<String>, u32)>> {
        let mut st = self.db.prepare("SELECT container, count(*) FROM pages GROUP BY container")?;
        let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    // ---- Shields ----

    pub fn shields_off(&self) -> Result<Vec<String>> {
        let mut st = self.db.prepare("SELECT host FROM shields_off ORDER BY host")?;
        let rows = st.query_map([], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn set_shields(&self, host: &str, on: bool) -> Result<()> {
        if on {
            self.db.execute("DELETE FROM shields_off WHERE host = ?1", [host])?;
        } else {
            self.db.execute("INSERT OR IGNORE INTO shields_off(host) VALUES(?1)", [host])?;
        }
        Ok(())
    }

    // ---- history ----

    pub fn visit(&self, url: &str, title: &str, now: i64) -> Result<()> {
        if !recordable(url) {
            return Ok(());
        }
        self.db.execute(
            "INSERT INTO history(url, title, visits, last) VALUES(?1, ?2, 1, ?3)
             ON CONFLICT(url) DO UPDATE SET visits = visits + 1, last = excluded.last,
                 title = CASE WHEN excluded.title = '' THEN history.title ELSE excluded.title END",
            params![url, title, now],
        )?;
        Ok(())
    }

    pub fn set_title(&self, url: &str, title: &str) -> Result<()> {
        if !title.is_empty() {
            self.db.execute("UPDATE history SET title = ?2 WHERE url = ?1 AND title <> ?2", params![url, title])?;
        }
        Ok(())
    }

    /// what the history holds for the words typed, by frecency: visits,
    /// weighed down by how long ago the last one was
    pub fn suggest(&self, text: &str, limit: usize, now: i64) -> Result<Vec<Visit>> {
        let terms: Vec<String> = text.split_whitespace().filter_map(fts_term).collect();
        if terms.is_empty() {
            return Ok(Vec::new());
        }
        let mut st = self.db.prepare(
            "SELECT h.url, h.title FROM history_find f JOIN history h ON h.id = f.rowid
             WHERE history_find MATCH ?1
             ORDER BY h.visits * 1.0 / (1 + (?2 - h.last) / 86400.0) DESC LIMIT ?3",
        )?;
        let rows = st.query_map(params![terms.join(" "), now, limit as i64], |r| Ok(Visit { url: r.get(0)?, title: r.get(1)? }))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn clear_history(&self) -> Result<()> {
        self.db.execute("DELETE FROM history", [])?;
        self.db.execute("INSERT INTO history_find(history_find) VALUES('rebuild')", [])?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn page(url: &str, tags: &[&str], container: Option<&str>, at: i64) -> SavedPage {
        SavedPage {
            id: 0,
            url: url.into(),
            title: format!("Title of {url}"),
            favicon_path: None,
            container: container.map(Into::into),
            tags: tags.iter().map(|t| (*t).into()).collect(),
            created_at: at,
        }
    }

    #[test]
    fn pages_by_tags_container_and_words() {
        let mut s = Store::memory().unwrap();
        s.save_page(&page("https://a.dev/rust", &["rust", "read"], Some("dev"), 1)).unwrap();
        s.save_page(&page("https://b.com/docs", &["docs", "rust"], Some("work"), 2)).unwrap();
        s.save_page(&page("https://c.org/cake", &["food"], None, 3)).unwrap();

        let urls = |v: Vec<SavedPage>| v.into_iter().map(|p| p.url).collect::<Vec<_>>();
        let rust = vec!["rust".to_string()];
        assert_eq!(urls(s.find_pages(&rust, None, "", 10).unwrap()), ["https://b.com/docs", "https://a.dev/rust"]);
        let work = Space::Named("work".into());
        assert_eq!(urls(s.find_pages(&rust, Some(&work), "", 10).unwrap()), ["https://b.com/docs"]);
        assert_eq!(urls(s.find_pages(&[], Some(&Space::Default), "", 10).unwrap()), ["https://c.org/cake"]);
        assert_eq!(urls(s.find_pages(&[], None, "CAKE", 10).unwrap()), ["https://c.org/cake"]);
        assert!(s.find_pages(&[], None, "100%", 10).unwrap().is_empty());
        assert!(s.find_pages(&[], Some(&Space::Private(String::new())), "", 10).unwrap().is_empty());

        assert_eq!(s.top_tags(2).unwrap(), vec![("rust".to_string(), 2), ("docs".to_string(), 1)]);
        assert_eq!(s.tags_like("r", 5).unwrap(), ["rust", "read"]);
    }

    #[test]
    fn saving_again_replaces_the_tags_and_keeps_the_favicon() {
        let mut s = Store::memory().unwrap();
        let mut p = page("https://a.dev", &["one", "two"], None, 1);
        p.favicon_path = Some("/f.png".into());
        s.save_page(&p).unwrap();
        let mut again = page("https://a.dev", &["three"], Some("dev"), 5);
        again.title = "New".into();
        s.save_page(&again).unwrap();
        let got = s.page("https://a.dev").unwrap().unwrap();
        assert_eq!(got.tags, ["three"]);
        assert_eq!(got.title, "New");
        assert_eq!(got.favicon_path.as_deref(), Some("/f.png"));
        assert_eq!(got.space(), Space::Named("dev".into()));
        assert!(s.top_tags(10).unwrap().iter().all(|(t, _)| t == "three"));
        assert!(s.remove_page("https://a.dev").unwrap());
        assert!(s.top_tags(10).unwrap().is_empty());
    }

    #[test]
    fn history_by_words_and_frecency() {
        let s = Store::memory().unwrap();
        let day = 86_400;
        s.visit("https://docs.rs/cef", "cef - Rust", 100 * day).unwrap();
        s.visit("https://crates.io/crates/cef", "cef on crates.io", 10 * day).unwrap();
        s.visit("https://crates.io/crates/cef", "", 11 * day).unwrap();
        s.visit("about:blank", "", 100 * day).unwrap();
        let got = s.suggest("cef", 5, 100 * day).unwrap();
        assert_eq!(got[0].url, "https://docs.rs/cef");
        assert_eq!(got[1].title, "cef on crates.io");
        assert_eq!(got.len(), 2);
        assert!(s.suggest("\"*()", 5, 0).unwrap().is_empty());
        s.clear_history().unwrap();
        assert!(s.suggest("cef", 5, 100 * day).unwrap().is_empty());
    }

    #[test]
    fn shields_by_site() {
        let s = Store::memory().unwrap();
        s.set_shields("example.com", false).unwrap();
        s.set_shields("example.com", false).unwrap();
        assert_eq!(s.shields_off().unwrap(), ["example.com"]);
        s.set_shields("example.com", true).unwrap();
        assert!(s.shields_off().unwrap().is_empty());
    }
}
