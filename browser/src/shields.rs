//! Shields: Brave's adblock-rust engine with uBlock Origin's and EasyList's
//! lists, asked by CEF's IO thread before every subresource request.
//!
//! The lists are cached in `~/.cache/iris/shields` and fetched again when four
//! days old, on a thread of their own; the engine in use is swapped whole, so
//! a request never waits for a rebuild. The page a user opened is never
//! blocked, only what it loads, and a site can have Shields off on its own.

use adblock::Engine;
use adblock::lists::{FilterSet, ParseOptions};
use adblock::request::Request;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, RwLock};
use std::time::{Duration, SystemTime};

const LISTS: [(&str, &str); 7] = [
    ("ubo-filters", "https://ublockorigin.github.io/uAssets/filters/filters.txt"),
    ("ubo-privacy", "https://ublockorigin.github.io/uAssets/filters/privacy.txt"),
    ("ubo-badware", "https://ublockorigin.github.io/uAssets/filters/badware.txt"),
    ("ubo-quick-fixes", "https://ublockorigin.github.io/uAssets/filters/quick-fixes.txt"),
    ("ubo-unbreak", "https://ublockorigin.github.io/uAssets/filters/unbreak.txt"),
    ("easylist", "https://easylist.to/easylist/easylist.txt"),
    ("easyprivacy", "https://easylist.to/easylist/easyprivacy.txt"),
];

const MAX_AGE: Duration = Duration::from_secs(4 * 86_400);
const MAX_LIST_BYTES: u64 = 16 * 1024 * 1024;

#[derive(Debug, thiserror::Error)]
enum FetchError {
    #[error("{0}")]
    Http(#[from] ureq::Error),
    #[error("{0}")]
    Io(#[from] std::io::Error),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Verdict {
    Allow,
    Block,
    /// load this address instead (a `removeparam` rule took parameters off)
    Rewrite(String),
}

pub struct Shields {
    engine: RwLock<Option<Engine>>,
    off: RwLock<HashSet<String>>,
    enabled: AtomicBool,
}

impl Shields {
    pub fn new(off: Vec<String>, enabled: bool) -> Arc<Shields> {
        Arc::new(Shields { engine: RwLock::new(None), off: RwLock::new(off.into_iter().collect()), enabled: AtomicBool::new(enabled) })
    }

    pub fn enabled(&self) -> bool {
        self.enabled.load(Ordering::Relaxed)
    }

    pub fn set_enabled(&self, on: bool) {
        self.enabled.store(on, Ordering::Relaxed);
    }

    /// whether Shields work on pages of `host` (`www.` already taken off)
    pub fn site_on(&self, host: &str) -> bool {
        self.enabled() && self.off.read().is_ok_and(|off| !off.contains(host))
    }

    pub fn set_site(&self, host: &str, on: bool) {
        if let Ok(mut off) = self.off.write() {
            if on {
                off.remove(host);
            } else {
                off.insert(host.to_owned());
            }
        }
    }

    /// `first_party` is the page's own address; `kind` is adblock-rust's name
    /// for the request ("script", "image", "xhr"...)
    pub fn check(&self, url: &str, first_party: &str, kind: &str) -> Verdict {
        let Ok(guard) = self.engine.read() else { return Verdict::Allow };
        let Some(engine) = guard.as_ref() else { return Verdict::Allow };
        let Ok(req) = Request::new(url, first_party, kind) else { return Verdict::Allow };
        let r = engine.check_network_request(&req);
        if r.matched && (r.important || r.exception.is_none()) {
            Verdict::Block
        } else if let Some(u) = r.rewritten_url {
            Verdict::Rewrite(u)
        } else {
            Verdict::Allow
        }
    }

    /// builds the engine from the cached lists now, then fetches those that
    /// are missing or old and builds it again
    pub fn start(self: &Arc<Self>, dir: PathBuf) {
        let shields = Arc::clone(self);
        let spawned = std::thread::Builder::new().name("iris-shields".into()).spawn(move || {
            if let Err(e) = std::fs::create_dir_all(&dir) {
                eprintln!("iris: shields: {}: {e}", dir.display());
                return;
            }
            let cached = shields.rebuild(&dir);
            let mut fetched = 0;
            for (name, url) in LISTS {
                let path = dir.join(format!("{name}.txt"));
                if is_fresh(&path) {
                    continue;
                }
                match fetch(url, &path) {
                    Ok(()) => fetched += 1,
                    Err(e) => eprintln!("iris: shields: {url}: {e}"),
                }
            }
            if fetched > 0 || cached == 0 {
                shields.rebuild(&dir);
            }
        });
        if let Err(e) = spawned {
            eprintln!("iris: shields: no thread: {e}");
        }
    }

    fn rebuild(&self, dir: &Path) -> usize {
        let mut set = FilterSet::new(false);
        let mut lists = 0;
        for (name, _) in LISTS {
            if let Ok(text) = std::fs::read_to_string(dir.join(format!("{name}.txt"))) {
                set.add_filter_list(&text, ParseOptions::default());
                lists += 1;
            }
        }
        if lists > 0 {
            let engine = Engine::from_filter_set(set, true);
            if let Ok(mut slot) = self.engine.write() {
                *slot = Some(engine);
            }
        }
        lists
    }
}

fn is_fresh(path: &Path) -> bool {
    std::fs::metadata(path).and_then(|m| m.modified()).is_ok_and(|t| SystemTime::now().duration_since(t).is_ok_and(|age| age < MAX_AGE))
}

fn fetch(url: &str, path: &Path) -> Result<(), FetchError> {
    let mut resp = ureq::get(url).call()?;
    let text = resp.body_mut().with_config().limit(MAX_LIST_BYTES).read_to_string()?;
    let tmp = path.with_extension("txt.new");
    std::fs::write(&tmp, text)?;
    std::fs::rename(&tmp, path)?;
    Ok(())
}

/// adblock-rust's request kinds, from CEF's resource types
pub fn kind(resource_type: cef::sys::cef_resource_type_t) -> &'static str {
    use cef::sys::cef_resource_type_t as T;
    match resource_type {
        T::RT_MAIN_FRAME | T::RT_NAVIGATION_PRELOAD_MAIN_FRAME => "document",
        T::RT_SUB_FRAME | T::RT_NAVIGATION_PRELOAD_SUB_FRAME => "subdocument",
        T::RT_STYLESHEET => "stylesheet",
        T::RT_SCRIPT | T::RT_WORKER | T::RT_SHARED_WORKER | T::RT_SERVICE_WORKER => "script",
        T::RT_IMAGE | T::RT_FAVICON => "image",
        T::RT_FONT_RESOURCE => "font",
        T::RT_MEDIA => "media",
        T::RT_OBJECT | T::RT_PLUGIN_RESOURCE => "object",
        T::RT_XHR => "xhr",
        T::RT_PING | T::RT_CSP_REPORT => "ping",
        _ => "other",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn with_rules(rules: &str) -> Arc<Shields> {
        let s = Shields::new(vec!["news.example".into()], true);
        let mut set = FilterSet::new(false);
        set.add_filter_list(rules, ParseOptions::default());
        *s.engine.write().unwrap() = Some(Engine::from_filter_set(set, true));
        s
    }

    #[test]
    fn blocks_and_exceptions() {
        let s = with_rules("||ads.example^\n@@||ads.example/ok.js\n||track.example^$important\n@@||track.example^");
        let page = "https://site.example/";
        assert_eq!(s.check("https://ads.example/a.js", page, "script"), Verdict::Block);
        assert_eq!(s.check("https://ads.example/ok.js", page, "script"), Verdict::Allow);
        assert_eq!(s.check("https://track.example/p.gif", page, "image"), Verdict::Block);
        assert_eq!(s.check("https://cdn.example/lib.js", page, "script"), Verdict::Allow);
    }

    #[test]
    fn sites_and_the_switch() {
        let s = with_rules("||ads.example^");
        assert!(!s.site_on("news.example"));
        assert!(s.site_on("other.example"));
        s.set_site("news.example", true);
        assert!(s.site_on("news.example"));
        s.set_enabled(false);
        assert!(!s.site_on("other.example"));
    }

    #[test]
    fn rewrites_parameters() {
        let s = with_rules("$removeparam=utm_source");
        assert_eq!(
            s.check("https://a.example/p?utm_source=x&id=1", "https://a.example/", "xhr"),
            Verdict::Rewrite("https://a.example/p?id=1".into())
        );
    }
}
