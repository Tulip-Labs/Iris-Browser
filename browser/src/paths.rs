//! Where Iris keeps things, by the XDG base directories.
//!
//! - data   `~/.local/share/iris`: the SQLite store, saved favicons, and the
//!   Chromium profile of every persistent container under `containers/<slug>`
//! - config `~/.config/iris`: `settings.toml`, `containers.toml`
//! - cache  `~/.cache/iris`: Shields' filter lists
//!
//! `IRIS_PROFILE=<dir>` puts all three under one directory (tests, a second
//! profile).

use std::path::{Path, PathBuf};

#[derive(Debug, thiserror::Error)]
pub enum PathsError {
    #[error("neither XDG_{0}_HOME nor HOME is set")]
    NoHome(&'static str),
    #[error("cannot create {path}: {source}")]
    Create { path: PathBuf, source: std::io::Error },
}

#[derive(Debug, Clone)]
pub struct Paths {
    pub data: PathBuf,
    pub config: PathBuf,
    pub cache: PathBuf,
}

const APP: &str = "iris";

fn xdg(var: &'static str, fallback: &str) -> Result<PathBuf, PathsError> {
    let key = format!("XDG_{var}_HOME");
    match std::env::var_os(&key) {
        Some(v) if Path::new(&v).is_absolute() => Ok(PathBuf::from(v).join(APP)),
        _ => std::env::var_os("HOME").map(|h| PathBuf::from(h).join(fallback).join(APP)).ok_or(PathsError::NoHome(var)),
    }
}

fn private_dir(path: &Path) -> Result<(), PathsError> {
    use std::os::unix::fs::DirBuilderExt;
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(path)
        .map_err(|source| PathsError::Create { path: path.to_owned(), source })
}

impl Paths {
    pub fn from_env() -> Result<Self, PathsError> {
        let paths = match std::env::var_os("IRIS_PROFILE") {
            Some(root) => {
                let root = PathBuf::from(root);
                Paths { data: root.join("data"), config: root.join("config"), cache: root.join("cache") }
            }
            None => Paths { data: xdg("DATA", ".local/share")?, config: xdg("CONFIG", ".config")?, cache: xdg("CACHE", ".cache")? },
        };
        for dir in [&paths.data, &paths.config, &paths.cache, &paths.containers(), &paths.favicons()] {
            private_dir(dir)?;
        }
        Ok(paths)
    }

    pub fn containers(&self) -> PathBuf {
        self.data.join("containers")
    }

    /// the Chromium profile of a persistent container; `default` is the one
    /// tabs without a container use
    pub fn container(&self, slug: &str) -> PathBuf {
        self.containers().join(slug)
    }

    pub fn favicons(&self) -> PathBuf {
        self.data.join("favicons")
    }

    pub fn store(&self) -> PathBuf {
        self.data.join("iris.db")
    }

    pub fn shields(&self) -> PathBuf {
        self.cache.join("shields")
    }
}
