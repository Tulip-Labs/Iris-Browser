//! `settings.toml` and `containers.toml`, read at start and written when they
//! change. A file that does not parse is left alone and the defaults are used,
//! so a typo never loses the other file or the profile.

use crate::query::Space;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Debug, thiserror::Error)]
pub enum ConfigError {
    #[error("{path}: {source}")]
    Write { path: PathBuf, source: std::io::Error },
    #[error("{0}")]
    Encode(#[from] toml::ser::Error),
}

/// the accents of the menu; any solid colour also works as `accent = "#rrggbb"`
pub const ACCENTS: [(&str, &str); 7] = [
    ("Purple", "#7c3aed"),
    ("Blue", "#2563eb"),
    ("Teal", "#0d9488"),
    ("Green", "#16a34a"),
    ("Amber", "#d97706"),
    ("Rose", "#e11d48"),
    ("Graphite", "#3f3f46"),
];

/// soft pastels for containers: a new `@name` takes the next one
pub const CONTAINER_COLORS: [&str; 8] = ["#6b9cf5", "#f2b25c", "#e98bbd", "#5cc5a0", "#a48af0", "#ee8a7c", "#5cc0d6", "#a3c96a"];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "kebab-case")]
pub enum TabLayout {
    #[default]
    Horizontal,
    Vertical,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "kebab-case")]
pub enum SearchEngine {
    /// Google's AI Mode (`udm=50`): answers with their sources
    #[default]
    GoogleAi,
    Google,
    DuckDuckGo,
    BraveSearch,
    Startpage,
}

impl SearchEngine {
    pub const ALL: [SearchEngine; 5] = [Self::GoogleAi, Self::Google, Self::DuckDuckGo, Self::BraveSearch, Self::Startpage];

    pub fn url(self, terms: &str) -> String {
        let base = match self {
            Self::GoogleAi => "https://www.google.com/search?udm=50&q=",
            Self::Google => "https://www.google.com/search?q=",
            Self::DuckDuckGo => "https://duckduckgo.com/?q=",
            Self::BraveSearch => "https://search.brave.com/search?q=",
            Self::Startpage => "https://www.startpage.com/do/search?q=",
        };
        let q: String = url::form_urlencoded::byte_serialize(terms.as_bytes()).collect();
        format!("{base}{q}")
    }
}

impl std::fmt::Display for SearchEngine {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::GoogleAi => "Google AI Mode",
            Self::Google => "Google",
            Self::DuckDuckGo => "DuckDuckGo",
            Self::BraveSearch => "Brave Search",
            Self::Startpage => "Startpage",
        })
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub accent: String,
    pub tabs: TabLayout,
    pub search: SearchEngine,
    /// Shields for every site but those switched off one by one
    pub shields: bool,
    /// tags pinned to the Tableau
    pub pinned: Vec<String>,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            accent: ACCENTS[0].1.into(),
            tabs: TabLayout::Horizontal,
            search: SearchEngine::GoogleAi,
            shields: true,
            pinned: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ContainerDef {
    pub slug: String,
    pub name: String,
    pub color: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Containers {
    #[serde(rename = "container", default)]
    pub list: Vec<ContainerDef>,
}

impl Default for Containers {
    fn default() -> Self {
        let seed = [("personal", "Personal"), ("work", "Work"), ("shopping", "Shopping"), ("dev", "Dev")];
        Containers {
            list: seed
                .iter()
                .zip(CONTAINER_COLORS)
                .map(|((slug, name), color)| ContainerDef { slug: (*slug).into(), name: (*name).into(), color: color.into() })
                .collect(),
        }
    }
}

impl Containers {
    pub fn get(&self, slug: &str) -> Option<&ContainerDef> {
        self.list.iter().find(|c| c.slug == slug)
    }

    /// the container `@slug` names, made (and given the next colour) if new
    pub fn ensure(&mut self, slug: &str) -> (&ContainerDef, bool) {
        if let Some(i) = self.list.iter().position(|c| c.slug == slug) {
            return (&self.list[i], false);
        }
        let color = CONTAINER_COLORS[self.list.len() % CONTAINER_COLORS.len()];
        let mut name: Vec<char> = slug.replace(['-', '_'], " ").chars().collect();
        if let Some(c) = name.first_mut() {
            *c = c.to_ascii_uppercase();
        }
        self.list.push(ContainerDef { slug: slug.into(), name: name.into_iter().collect(), color: color.into() });
        (self.list.last().expect("just pushed"), true)
    }

    pub fn remove(&mut self, slug: &str) -> bool {
        let before = self.list.len();
        self.list.retain(|c| c.slug != slug);
        before != self.list.len()
    }

    pub fn spaces(&self) -> impl Iterator<Item = Space> + '_ {
        self.list.iter().map(|c| Space::Named(c.slug.clone()))
    }
}

fn read<T: for<'de> Deserialize<'de> + Default>(path: &Path) -> T {
    match std::fs::read_to_string(path) {
        Ok(text) => toml::from_str(&text).unwrap_or_else(|e| {
            eprintln!("iris: {} does not parse, using the defaults: {e}", path.display());
            T::default()
        }),
        Err(_) => T::default(),
    }
}

fn write<T: Serialize>(path: &Path, value: &T) -> Result<(), ConfigError> {
    let text = toml::to_string_pretty(value)?;
    let tmp = path.with_extension("toml.new");
    std::fs::write(&tmp, text)
        .and_then(|()| std::fs::rename(&tmp, path))
        .map_err(|source| ConfigError::Write { path: path.to_owned(), source })
}

pub struct Config {
    dir: PathBuf,
}

impl Config {
    pub fn new(dir: &Path) -> Self {
        Config { dir: dir.to_owned() }
    }

    pub fn settings(&self) -> Settings {
        read(&self.dir.join("settings.toml"))
    }

    pub fn containers(&self) -> Containers {
        let path = self.dir.join("containers.toml");
        if !path.exists() {
            let seed = Containers::default();
            if let Err(e) = write(&path, &seed) {
                eprintln!("iris: {e}");
            }
            return seed;
        }
        read(&path)
    }

    pub fn save_settings(&self, s: &Settings) -> Result<(), ConfigError> {
        write(&self.dir.join("settings.toml"), s)
    }

    pub fn save_containers(&self, c: &Containers) -> Result<(), ConfigError> {
        write(&self.dir.join("containers.toml"), c)
    }
}

/// `#rrggbb` to sRGB components; None for anything else
pub fn parse_hex(s: &str) -> Option<[u8; 3]> {
    let h = s.strip_prefix('#')?;
    if h.len() != 6 || !h.is_ascii() {
        return None;
    }
    let byte = |i: usize| u8::from_str_radix(&h[i..i + 2], 16).ok();
    Some([byte(0)?, byte(2)?, byte(4)?])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_round_trip_and_defaults() {
        let s = Settings { accent: "#0d9488".into(), tabs: TabLayout::Vertical, ..Settings::default() };
        let text = toml::to_string_pretty(&s).unwrap();
        assert_eq!(toml::from_str::<Settings>(&text).unwrap(), s);
        let partial: Settings = toml::from_str("tabs = \"vertical\"").unwrap();
        assert_eq!(partial.search, SearchEngine::GoogleAi);
        assert_eq!(partial.accent, "#7c3aed");
    }

    #[test]
    fn new_containers_get_the_next_colour_and_a_name() {
        let mut c = Containers::default();
        let (made, new) = c.ensure("side-project");
        assert!(new);
        assert_eq!(made.name, "Side project");
        assert_eq!(made.color, CONTAINER_COLORS[4]);
        assert!(!c.ensure("work").1);
        let text = toml::to_string_pretty(&c).unwrap();
        assert_eq!(toml::from_str::<Containers>(&text).unwrap(), c);
    }

    #[test]
    fn google_ai_mode_is_the_default_search() {
        assert_eq!(SearchEngine::default().url("rust cef"), "https://www.google.com/search?udm=50&q=rust+cef");
    }

    #[test]
    fn hex() {
        assert_eq!(parse_hex("#7c3aed"), Some([0x7c, 0x3a, 0xed]));
        assert_eq!(parse_hex("7c3aed"), None);
        assert_eq!(parse_hex("#7c3ae"), None);
    }
}
