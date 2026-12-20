//! What the smart bar understands.
//!
//! A line mixes three things: `#tags` (what saved pages are about, many per
//! page), one `@container` (which isolated session a tab lives in, one per
//! tab), and the rest, which is an address or words to search for.
//!
//! - `@default`: the ordinary session
//! - `@work`, `@dev`, any `@name`: a persistent container, made on first use
//! - `@private`, `@anon:<name>`: kept in memory only, gone with its last tab

use std::fmt;

#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum Space {
    Default,
    Named(String),
    /// `""` is `@private`; anything else is `@anon:<name>`
    Private(String),
}

impl Space {
    /// a key for maps and CEF contexts: never collides between kinds
    pub fn key(&self) -> String {
        match self {
            Space::Default => "default".into(),
            Space::Named(s) => format!("c:{s}"),
            Space::Private(s) => format!("p:{s}"),
        }
    }

    pub fn is_private(&self) -> bool {
        matches!(self, Space::Private(_))
    }

    /// the persistent slug, for stores and profile directories
    pub fn slug(&self) -> Option<&str> {
        match self {
            Space::Named(s) => Some(s),
            _ => None,
        }
    }

    /// `name` is what follows the `@`
    pub fn parse(name: &str) -> Option<Space> {
        let lower = name.to_lowercase();
        if lower == "default" {
            return Some(Space::Default);
        }
        if lower == "private" {
            return Some(Space::Private(String::new()));
        }
        if let Some(rest) = lower.strip_prefix("anon:") {
            return slug(rest).map(Space::Private);
        }
        slug(&lower).map(Space::Named)
    }
}

impl fmt::Display for Space {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Space::Default => f.write_str("@default"),
            Space::Named(s) => write!(f, "@{s}"),
            Space::Private(s) if s.is_empty() => f.write_str("@private"),
            Space::Private(s) => write!(f, "@anon:{s}"),
        }
    }
}

/// lowercase letters, digits, `-` and `_`, 1 to 32 of them
pub fn slug(s: &str) -> Option<String> {
    let s = s.trim().to_lowercase();
    let ok = !s.is_empty() && s.chars().count() <= 32 && s.chars().all(|c| c.is_alphanumeric() || c == '-' || c == '_');
    ok.then_some(s)
}

/// a tag as stored: lowercase, letters, digits, `-`, `_`, `/`, up to 48
pub fn tag(s: &str) -> Option<String> {
    let s = s.trim().trim_start_matches('#').to_lowercase();
    let ok = !s.is_empty() && s.chars().count() <= 48 && s.chars().all(|c| c.is_alphanumeric() || matches!(c, '-' | '_' | '/'));
    ok.then_some(s)
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Query {
    pub tags: Vec<String>,
    pub space: Option<Space>,
    pub text: String,
}

impl Query {
    pub fn parse(line: &str) -> Query {
        let mut q = Query::default();
        let mut words = Vec::new();
        for word in line.split_whitespace() {
            if let Some(t) = word.strip_prefix('#').filter(|t| !t.is_empty()).and_then(tag) {
                if !q.tags.contains(&t) {
                    q.tags.push(t);
                }
            } else if let Some(space) = word.strip_prefix('@').filter(|s| !s.is_empty()).and_then(Space::parse) {
                q.space = Some(space);
            } else {
                words.push(word);
            }
        }
        q.text = words.join(" ");
        q
    }

    pub fn is_filter(&self) -> bool {
        !self.tags.is_empty() || (self.space.is_some() && self.text.is_empty())
    }
}

/// the word being typed when it starts with `@` or `#`, for completion
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Partial<'a> {
    Space(&'a str),
    Tag(&'a str),
}

pub fn partial(line: &str) -> Option<Partial<'_>> {
    if line.ends_with(char::is_whitespace) {
        return None;
    }
    let last = line.split_whitespace().next_back()?;
    if let Some(s) = last.strip_prefix('@') { Some(Partial::Space(s)) } else { last.strip_prefix('#').map(Partial::Tag) }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    Url(String),
    Search(String),
}

const SCHEMES: [&str; 7] = ["http://", "https://", "file://", "about:", "chrome://", "data:", "view-source:"];

fn is_ipv4(host: &str) -> bool {
    let parts: Vec<&str> = host.split('.').collect();
    parts.len() == 4 && parts.iter().all(|p| !p.is_empty() && p.len() <= 3 && p.parse::<u8>().is_ok())
}

fn is_domain(host: &str) -> bool {
    let labels: Vec<&str> = host.split('.').collect();
    let tld = labels.last().copied().unwrap_or_default();
    labels.len() >= 2
        && tld.len() >= 2
        && tld.chars().all(char::is_alphabetic)
        && labels
            .iter()
            .all(|l| !l.is_empty() && !l.starts_with('-') && !l.ends_with('-') && l.chars().all(|c| c.is_alphanumeric() || c == '-'))
}

/// an address to open as it is, or words to search for
pub fn resolve(text: &str) -> Option<Target> {
    let t = text.trim();
    if t.is_empty() {
        return None;
    }
    let lower = t.to_lowercase();
    if SCHEMES.iter().any(|s| lower.starts_with(s)) {
        return Some(Target::Url(t.to_owned()));
    }
    if t.contains(char::is_whitespace) {
        return Some(Target::Search(t.to_owned()));
    }
    let authority = lower.split(['/', '?', '#']).next().unwrap_or_default();
    let host = if authority.starts_with('[') {
        authority.split(']').next().map(|h| format!("{h}]")).unwrap_or_default()
    } else {
        let (h, port) = authority.rsplit_once(':').unwrap_or((authority, ""));
        if !port.is_empty() && port.parse::<u16>().is_err() {
            return Some(Target::Search(t.to_owned()));
        }
        h.to_owned()
    };
    if host == "localhost" || is_ipv4(&host) || host.starts_with('[') {
        return Some(Target::Url(format!("http://{t}")));
    }
    if is_domain(&host) {
        return Some(Target::Url(format!("https://{t}")));
    }
    Some(Target::Search(t.to_owned()))
}

/// the host of an address, without `www.`; what the bar shows while reading
pub fn host(address: &str) -> Option<String> {
    let u = url::Url::parse(address).ok()?;
    let h = u.host_str()?;
    Some(h.strip_prefix("www.").unwrap_or(h).to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tags_containers_and_text() {
        let q = Query::parse("@work #Docs #rust budget 2027 #docs");
        assert_eq!(q.space, Some(Space::Named("work".into())));
        assert_eq!(q.tags, vec!["docs", "rust"]);
        assert_eq!(q.text, "budget 2027");
        assert!(q.is_filter());
        assert!(!Query::parse("rust cef").is_filter());
        assert!(Query::parse("@dev").is_filter());
    }

    #[test]
    fn private_spaces() {
        assert_eq!(Space::parse("private"), Some(Space::Private(String::new())));
        assert_eq!(Space::parse("anon:Bank"), Some(Space::Private("bank".into())));
        assert_eq!(Space::parse("anon:"), None);
        assert_eq!(Space::parse("Default"), Some(Space::Default));
        assert_eq!(Space::Private("bank".into()).to_string(), "@anon:bank");
        assert_ne!(Space::Named("x".into()).key(), Space::Private("x".into()).key());
    }

    #[test]
    fn bad_names_are_text() {
        let q = Query::parse("@ # mail@example.com");
        assert_eq!(q.space, None);
        assert_eq!(q.text, "@ # mail@example.com");
    }

    #[test]
    fn partial_words() {
        assert_eq!(partial("rust @wo"), Some(Partial::Space("wo")));
        assert_eq!(partial("#"), Some(Partial::Tag("")));
        assert_eq!(partial("#rust "), None);
        assert_eq!(partial("rust"), None);
    }

    #[test]
    fn addresses_and_searches() {
        let url = |s: &str| Some(Target::Url(s.to_owned()));
        assert_eq!(resolve("example.com"), url("https://example.com"));
        assert_eq!(resolve("docs.rs/cef/latest"), url("https://docs.rs/cef/latest"));
        assert_eq!(resolve("localhost:8080/x"), url("http://localhost:8080/x"));
        assert_eq!(resolve("127.0.0.1"), url("http://127.0.0.1"));
        assert_eq!(resolve("[::1]:3000"), url("http://[::1]:3000"));
        assert_eq!(resolve("HTTPS://Example.com"), url("HTTPS://Example.com"));
        assert_eq!(resolve("about:blank"), url("about:blank"));
        assert_eq!(resolve("rust cef osr"), Some(Target::Search("rust cef osr".into())));
        assert_eq!(resolve("v1.2"), Some(Target::Search("v1.2".into())));
        assert_eq!(resolve("hello"), Some(Target::Search("hello".into())));
        assert_eq!(resolve("a.b:notaport"), Some(Target::Search("a.b:notaport".into())));
        assert_eq!(resolve("   "), None);
    }

    #[test]
    fn hosts() {
        assert_eq!(host("https://www.example.com/a?b").as_deref(), Some("example.com"));
        assert_eq!(host("about:blank"), None);
    }
}
