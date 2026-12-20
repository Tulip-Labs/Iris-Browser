//! The interface: iced, light and airy. One window; tabs live in
//! `@containers`; saved pages are found by `#tags`.

mod dashed;
mod icons;
mod page;
pub mod style;
mod view;

use crate::engine::{self, Cmd, ContextMenu, Dialog, DialogKind, Edit, Engine, Event as Web, MouseInput, Profile, TabId, TabShared};
use crate::keys;
use crate::paths::Paths;
use crate::query::{self, Partial, Query, Space, Target};
use crate::settings::{Config, Containers, SearchEngine, Settings, TabLayout};
use crate::shields::Shields;
use crate::store::{SavedPage, Store, Visit};
use iced::animation::{Animation, Easing};
use iced::keyboard::{self, Key, Modifiers, key::Named};
use iced::widget::{Id, image, operation};
use iced::{Point, Size, Subscription, Task, window};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub const BAR: &str = "iris-bar";
pub const SAVE: &str = "iris-save";
pub const FIND: &str = "iris-find";
pub const DIALOG: &str = "iris-dialog";
pub const ACCENT_FIELD: &str = "iris-accent";

const SUGGESTIONS: usize = 8;

pub struct Boot {
    pub engine: Engine,
    pub paths: Paths,
    pub config: Config,
    pub settings: Settings,
    pub containers: Containers,
    pub store: Store,
    pub shields: Arc<Shields>,
    pub open: Vec<String>,
    /// `--private`: the first tab is in `@private`
    pub private: bool,
}

pub struct Tab {
    pub id: TabId,
    pub space: Space,
    pub url: String,
    pub title: String,
    pub loading: bool,
    pub progress: f32,
    pub back: bool,
    pub forward: bool,
    pub favicon: Option<image::Handle>,
    favicon_png: Option<Vec<u8>>,
    pub shared: Arc<TabShared>,
    /// a browser exists (a new tab shows the Tableau and makes none)
    pub opened: bool,
    pub error: Option<String>,
    pub crashed: bool,
}

impl Tab {
    pub fn label(&self) -> String {
        if !self.title.is_empty() {
            self.title.clone()
        } else if self.opened {
            query::host(&self.url).unwrap_or_else(|| self.url.clone())
        } else {
            "New tab".into()
        }
    }
}

#[derive(Debug, Clone)]
pub enum Suggestion {
    Go(Target, Option<Space>),
    Space { space: Space, new: bool },
    Tag(String),
    Reopen(Space),
    Tab { id: TabId, title: String, url: String },
    Saved(SavedPage),
    Visit(Visit),
}

pub struct Bar {
    pub editing: bool,
    pub text: String,
    pub items: Vec<Suggestion>,
    pub selected: Option<usize>,
    pub open: Animation<bool>,
}

pub enum Overlay {
    Settings,
    Save { input: String, existing: bool },
    Menu { tab: TabId, menu: ContextMenu, at: Point },
    Dialog { dialog: Dialog, input: String },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Shortcut {
    NewTab,
    NewPrivate,
    Reopen,
    Close,
    Bar,
    Reload,
    NextTab,
    PrevTab,
    Nth(usize),
    Save,
    Find,
    Split,
    ZoomIn,
    ZoomOut,
    ZoomReset,
    Back,
    Forward,
    Settings,
    DevTools,
    Fullscreen,
}

#[derive(Debug, Clone)]
pub enum MenuAction {
    OpenLink { url: String, space: Option<Space>, foreground: bool },
    Copy(String),
    Edit(Edit),
    Search(String),
    Back,
    Forward,
    Reload,
    SavePage,
    ReopenIn(Space),
}

#[derive(Debug, Clone)]
pub enum Message {
    Web(Web),
    Scale(f32),
    WindowId(Option<window::Id>),
    Tick(Instant),
    Key(keyboard::Event),
    Escape(keyboard::Event),
    Shortcut(Shortcut),
    Page { tab: TabId, input: MouseInput, at: Point },
    ViewSize(TabId, Size),
    // tabs
    NewTab(Option<Space>),
    Select(TabId),
    Close(TabId),
    Back,
    Forward,
    Reload,
    Stop,
    Zoom(i32),
    // the smart bar
    BarFocus,
    BarInput(String),
    BarSubmit,
    BarBlur,
    BarPick(usize),
    // the Tableau
    TagToggle(String),
    TagPin(String),
    ClearFilter,
    UseSpace(Space),
    OpenSaved(SavedPage),
    // saving with tags
    SaveOpen,
    SaveInput(String),
    SaveSubmit,
    SaveRemove,
    // Shields
    ShieldsSite,
    // settings
    SettingsOpen,
    Accent(String),
    AccentInput(String),
    Layout(TabLayout),
    Search(SearchEngine),
    ShieldsAll(bool),
    RemoveSpace(String),
    ClearHistory,
    // split view
    Split,
    FocusPane(TabId),
    // overlays
    Menu(MenuAction),
    CloseOverlay,
    DialogInput(String),
    DialogReply(bool),
    FindInput(String),
    FindNext(bool),
    FindClose,
    DismissToast,
}

pub struct Iris {
    pub engine: Engine,
    pub paths: Paths,
    config: Config,
    pub settings: Settings,
    pub containers: Containers,
    pub store: Store,
    pub shields: Arc<Shields>,
    pub look: style::Look,
    pub tabs: Vec<Tab>,
    pub active: TabId,
    pub split: Option<TabId>,
    next_id: TabId,
    pub scale: f32,
    window: Option<window::Id>,
    pub bar: Bar,
    pub overlay: Option<Overlay>,
    pub filter: Vec<String>,
    pub find: Option<String>,
    pub toast: Option<String>,
    pub now: Instant,
    pub fullscreen: bool,
    page_focus: bool,
    pointer: Point,
    closed: Vec<(Space, String)>,
    pub accent_input: String,
}

fn unix_now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}

fn tags_of(line: &str) -> Vec<String> {
    let mut out = Vec::new();
    for t in line.split(|c: char| c.is_whitespace() || c == ',').filter_map(query::tag) {
        if !out.contains(&t) {
            out.push(t);
        }
    }
    out
}

/// a short, stable file name for a favicon
fn favicon_name(url: &str) -> String {
    let key = query::host(url).unwrap_or_else(|| url.to_owned());
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in key.bytes() {
        h = (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3);
    }
    format!("{h:016x}.png")
}

impl Iris {
    pub fn new(boot: Boot) -> (Iris, Task<Message>) {
        let look = style::Look::new(&boot.settings.accent);
        let accent_input = boot.settings.accent.clone();
        let open = boot.open;
        let first = if boot.private { Space::Private(String::new()) } else { Space::Default };
        let iris = Iris {
            engine: boot.engine,
            paths: boot.paths,
            config: boot.config,
            settings: boot.settings,
            containers: boot.containers,
            store: boot.store,
            shields: boot.shields,
            look,
            tabs: Vec::new(),
            active: 0,
            split: None,
            next_id: 1,
            scale: 1.0,
            window: None,
            bar: Bar {
                editing: false,
                text: String::new(),
                items: Vec::new(),
                selected: None,
                open: Animation::new(false).duration(Duration::from_millis(220)).easing(Easing::EaseOutCubic),
            },
            overlay: None,
            filter: Vec::new(),
            find: None,
            toast: None,
            now: Instant::now(),
            fullscreen: false,
            page_focus: false,
            pointer: Point::ORIGIN,
            closed: Vec::new(),
            accent_input,
        };
        let mut iris = iris;
        iris.new_tab(first.clone(), None, true);
        iris.open_args(open, &first);
        (iris, window::latest().map(Message::WindowId))
    }

    fn open_args(&mut self, urls: Vec<String>, space: &Space) {
        for (i, u) in urls.into_iter().enumerate() {
            let Some(target) = query::resolve(&u) else { continue };
            let url = self.target_url(target);
            if i == 0 && !self.active_tab().is_some_and(|t| t.opened) {
                let id = self.active;
                self.navigate(id, url);
            } else {
                self.new_tab(space.clone(), Some(url), i == 0);
            }
        }
    }

    pub fn title(&self) -> String {
        match self.active_tab() {
            Some(t) if !t.title.is_empty() => format!("{} · Iris", t.title),
            _ => "Iris".into(),
        }
    }

    pub fn subscription(&self) -> Subscription<Message> {
        let mut subs = vec![Subscription::run(web_events), iced::event::listen_with(events)];
        if self.bar.open.is_animating(self.now) {
            subs.push(window::frames().map(Message::Tick));
        }
        if self.toast.is_some() {
            subs.push(iced::time::every(Duration::from_secs(4)).map(|_| Message::DismissToast));
        }
        Subscription::batch(subs)
    }

    // ---------------------------------------------------------------- lookups

    pub fn active_tab(&self) -> Option<&Tab> {
        self.tab(self.active)
    }

    pub fn tab(&self, id: TabId) -> Option<&Tab> {
        self.tabs.iter().find(|t| t.id == id)
    }

    fn tab_mut(&mut self, id: TabId) -> Option<&mut Tab> {
        self.tabs.iter_mut().find(|t| t.id == id)
    }

    fn index(&self, id: TabId) -> Option<usize> {
        self.tabs.iter().position(|t| t.id == id)
    }

    pub fn visible(&self, id: TabId) -> bool {
        id == self.active || self.split == Some(id)
    }

    fn profile(&self, space: &Space) -> Profile {
        match space {
            Space::Default => Profile::Default,
            Space::Named(slug) => Profile::Disk { key: space.key(), path: self.paths.container(slug) },
            Space::Private(_) => Profile::Memory { key: space.key() },
        }
    }

    fn target_url(&self, target: Target) -> String {
        match target {
            Target::Url(u) => u,
            Target::Search(words) => self.settings.search.url(&words),
        }
    }

    pub fn saved(&self, url: &str) -> Option<SavedPage> {
        self.store.page(url).ok().flatten()
    }

    fn note(&mut self, text: impl Into<String>) {
        self.toast = Some(text.into());
    }

    // ---------------------------------------------------------------- tabs

    fn new_tab(&mut self, space: Space, url: Option<String>, foreground: bool) -> TabId {
        let id = self.next_id;
        self.next_id += 1;
        let tab = Tab {
            id,
            space,
            url: String::new(),
            title: String::new(),
            loading: false,
            progress: 0.0,
            back: false,
            forward: false,
            favicon: None,
            favicon_png: None,
            shared: TabShared::new(id, self.scale),
            opened: false,
            error: None,
            crashed: false,
        };
        let at = self.index(self.active).map_or(self.tabs.len(), |i| i + 1);
        self.tabs.insert(at.min(self.tabs.len()), tab);
        if let Some(url) = url {
            self.navigate_hidden(id, url, foreground);
        }
        if foreground {
            self.select(id);
        }
        id
    }

    fn navigate(&mut self, id: TabId, url: String) {
        let visible = self.visible(id);
        self.navigate_hidden(id, url, visible);
    }

    fn navigate_hidden(&mut self, id: TabId, url: String, visible: bool) {
        let profile = match self.tab(id) {
            Some(t) => self.profile(&t.space),
            None => return,
        };
        let engine = self.engine;
        let Some(tab) = self.tab_mut(id) else { return };
        tab.error = None;
        tab.crashed = false;
        if tab.opened {
            engine.send(Cmd::Load { tab: id, url: url.clone() });
        } else {
            tab.opened = true;
            engine.send(Cmd::Open { shared: tab.shared.clone(), profile, url: url.clone(), visible });
        }
        tab.url = url;
        if visible {
            self.page_focus = true;
            engine.send(Cmd::Focus { tab: id, focused: true });
        }
    }

    fn select(&mut self, id: TabId) {
        if self.tab(id).is_none() {
            return;
        }
        let before = self.active;
        if before != id && self.split != Some(before) {
            self.engine.send(Cmd::Visible { tab: before, visible: false });
        }
        if self.split == Some(id) {
            self.split = Some(before);
        }
        self.active = id;
        self.engine.send(Cmd::Visible { tab: id, visible: true });
        self.collapse_bar();
        self.find = None;
        let opened = self.tab(id).is_some_and(|t| t.opened);
        self.page_focus = opened;
        if opened {
            self.engine.send(Cmd::Focus { tab: id, focused: true });
        }
    }

    fn close(&mut self, id: TabId) {
        let Some(i) = self.index(id) else { return };
        let tab = self.tabs.remove(i);
        if tab.opened {
            self.engine.send(Cmd::Close(id));
            if !tab.space.is_private() && !tab.url.is_empty() {
                self.closed.push((tab.space.clone(), tab.url.clone()));
            }
        }
        if self.split == Some(id) {
            self.split = None;
        }
        if self.tabs.is_empty() {
            self.new_tab(Space::Default, None, true);
            return;
        }
        if self.active == id {
            let next = match self.split.take() {
                Some(other) => other,
                None => self.tabs[i.min(self.tabs.len() - 1)].id,
            };
            self.active = next;
            self.select(next);
        }
    }

    // ---------------------------------------------------------------- the bar

    fn collapse_bar(&mut self) {
        if self.bar.editing {
            self.bar.editing = false;
            self.bar.open.go_mut(false, self.now);
        }
        self.bar.items.clear();
        self.bar.selected = None;
    }

    fn focus_bar(&mut self, text: String) -> Task<Message> {
        self.overlay = None;
        self.bar.editing = true;
        self.bar.open.go_mut(true, self.now);
        self.bar.text = text;
        self.bar.selected = None;
        self.page_focus = false;
        if let Some(t) = self.active_tab().filter(|t| t.opened) {
            self.engine.send(Cmd::Focus { tab: t.id, focused: false });
        }
        self.suggest();
        Task::batch([operation::focus(Id::new(BAR)), operation::select_all(Id::new(BAR))])
    }

    fn suggest(&mut self) {
        let text = self.bar.text.clone();
        let q = Query::parse(&text);
        let mut items = Vec::new();
        let current = self.active_tab().map(|t| (t.space.clone(), t.url.clone(), t.opened));

        match query::partial(&text) {
            Some(Partial::Space(prefix)) => {
                let prefix = prefix.to_lowercase();
                let mut spaces: Vec<Space> = vec![Space::Default];
                spaces.extend(self.containers.spaces());
                spaces.push(Space::Private(String::new()));
                for s in spaces {
                    let label = s.to_string();
                    if label[1..].starts_with(&prefix) {
                        items.push(Suggestion::Space { space: s, new: false });
                    }
                }
                if let Some(space) = Space::parse(&prefix)
                    && !items.iter().any(|i| matches!(i, Suggestion::Space { space: s, .. } if *s == space))
                {
                    items.push(Suggestion::Space { space, new: true });
                }
            }
            Some(Partial::Tag(prefix)) => {
                for t in self.store.tags_like(prefix, 6).unwrap_or_default() {
                    if !q.tags.contains(&t) || t != prefix {
                        items.push(Suggestion::Tag(t));
                    }
                }
            }
            None => {}
        }

        // `@work` alone: this page in another container
        if let (Some(space), true, Some((cur, url, true))) = (&q.space, q.text.is_empty() && q.tags.is_empty(), &current)
            && space != cur
            && !url.is_empty()
        {
            items.insert(0, Suggestion::Reopen(space.clone()));
        }

        let typing_name = query::partial(&text).is_some() || matches!(q.text.as_str(), "@" | "#");
        if !q.text.is_empty()
            && !typing_name
            && let Some(target) = query::resolve(&q.text)
        {
            items.push(Suggestion::Go(target, q.space.clone()));
        }

        if q.is_filter() || !q.text.is_empty() {
            let space_filter = q.space.as_ref();
            for t in &self.tabs {
                let space_ok = space_filter.is_none_or(|s| *s == t.space);
                let words = q.text.to_lowercase();
                let text_ok = words.is_empty() || t.title.to_lowercase().contains(&words) || t.url.to_lowercase().contains(&words);
                if t.opened && t.id != self.active && space_ok && text_ok && q.tags.is_empty() {
                    items.push(Suggestion::Tab { id: t.id, title: t.label(), url: t.url.clone() });
                }
            }
            let saved = self.store.find_pages(&q.tags, space_filter, &q.text, 6).unwrap_or_default();
            items.extend(saved.into_iter().map(Suggestion::Saved));
        }

        if q.tags.is_empty() && !q.text.is_empty() {
            let visits = self.store.suggest(&q.text, 6, unix_now()).unwrap_or_default();
            items.extend(visits.into_iter().map(Suggestion::Visit));
        }

        items.truncate(SUGGESTIONS);
        self.bar.items = items;
        self.bar.selected = None;
    }

    /// replaces the word being typed with `word` and a space
    fn complete(&mut self, word: &str) -> Task<Message> {
        let mut words: Vec<&str> = self.bar.text.split_whitespace().collect();
        if query::partial(&self.bar.text).is_some() {
            words.pop();
        }
        let mut text = words.join(" ");
        if !text.is_empty() {
            text.push(' ');
        }
        text.push_str(word);
        text.push(' ');
        self.bar.text = text;
        self.suggest();
        Task::batch([operation::focus(Id::new(BAR)), operation::move_cursor_to_end(Id::new(BAR))])
    }

    fn pick(&mut self, i: usize) -> Task<Message> {
        let Some(item) = self.bar.items.get(i).cloned() else { return Task::none() };
        match item {
            Suggestion::Space { space, new } => {
                if new && let Some(slug) = space.slug() {
                    self.add_container(slug);
                }
                return self.complete(&space.to_string());
            }
            Suggestion::Tag(t) => return self.complete(&format!("#{t}")),
            Suggestion::Go(target, space) => {
                let url = self.target_url(target);
                self.go(url, space);
            }
            Suggestion::Reopen(space) => self.reopen_in(space),
            Suggestion::Tab { id, .. } => self.select(id),
            Suggestion::Saved(p) => {
                let space = p.space();
                self.go(p.url, Some(space));
            }
            Suggestion::Visit(v) => self.go(v.url, None),
        }
        self.collapse_bar();
        Task::none()
    }

    fn add_container(&mut self, slug: &str) {
        if self.containers.ensure(slug).1
            && let Err(e) = self.config.save_containers(&self.containers)
        {
            self.note(e.to_string());
        }
    }

    /// opens `url` in `space`: in this tab if it is that space (or a new tab
    /// not opened yet, which takes the space), else in a new tab
    fn go(&mut self, url: String, space: Option<Space>) {
        let Some((id, cur_space, opened)) = self.active_tab().map(|t| (t.id, t.space.clone(), t.opened)) else { return };
        let space = space.unwrap_or_else(|| cur_space.clone());
        if let Some(slug) = space.slug() {
            let slug = slug.to_owned();
            self.add_container(&slug);
        }
        if cur_space == space {
            self.navigate(id, url);
        } else if !opened {
            if let Some(t) = self.tab_mut(id) {
                t.space = space;
            }
            self.navigate(id, url);
        } else {
            self.new_tab(space, Some(url), true);
        }
    }

    fn reopen_in(&mut self, space: Space) {
        let Some(t) = self.active_tab() else { return };
        if t.url.is_empty() {
            return;
        }
        let url = t.url.clone();
        if let Some(slug) = space.slug() {
            let slug = slug.to_owned();
            self.add_container(&slug);
        }
        self.new_tab(space, Some(url), true);
    }

    fn submit(&mut self) -> Task<Message> {
        if let Some(i) = self.bar.selected {
            return self.pick(i);
        }
        let q = Query::parse(&self.bar.text);
        if let Some(Space::Named(slug)) = &q.space {
            let slug = slug.clone();
            self.add_container(&slug);
        }
        if !q.text.is_empty() {
            if let Some(target) = query::resolve(&q.text) {
                let url = self.target_url(target);
                self.go(url, q.space);
            }
        } else if !q.tags.is_empty() {
            // a tag query: the Tableau, filtered
            self.filter = q.tags;
            let fresh = self.active_tab().is_some_and(|t| !t.opened);
            let space = q.space.unwrap_or(Space::Default);
            if fresh {
                let id = self.active;
                if let Some(t) = self.tab_mut(id) {
                    t.space = space;
                }
            } else {
                self.new_tab(space, None, true);
            }
        } else if let Some(space) = q.space {
            match self.active_tab() {
                Some(t) if t.opened && t.space != space => self.reopen_in(space),
                Some(t) if !t.opened => {
                    let id = t.id;
                    if let Some(t) = self.tab_mut(id) {
                        t.space = space;
                    }
                }
                _ => {}
            }
        }
        self.collapse_bar();
        Task::none()
    }

    // ---------------------------------------------------------------- saving

    fn open_save(&mut self) -> Task<Message> {
        let Some(t) = self.active_tab().filter(|t| t.opened && !t.url.is_empty()) else { return Task::none() };
        let existing = self.saved(&t.url);
        let input =
            existing.as_ref().map(|p| p.tags.iter().map(|t| format!("#{t}")).collect::<Vec<_>>().join(" ") + " ").unwrap_or_default();
        self.overlay = Some(Overlay::Save { input, existing: existing.is_some() });
        self.collapse_bar();
        self.page_focus = false;
        Task::batch([operation::focus(Id::new(SAVE)), operation::move_cursor_to_end(Id::new(SAVE))])
    }

    fn save(&mut self) {
        let Some(Overlay::Save { input, .. }) = &self.overlay else { return };
        let tags = tags_of(input);
        let Some(t) = self.active_tab() else { return };
        let favicon_path = match (&t.favicon_png, t.space.is_private()) {
            (Some(png), false) => {
                let path = self.paths.favicons().join(favicon_name(&t.url));
                std::fs::write(&path, png).ok().map(|()| path.to_string_lossy().into_owned())
            }
            _ => None,
        };
        let page = SavedPage {
            id: 0,
            url: t.url.clone(),
            title: t.label(),
            favicon_path,
            container: t.space.slug().map(str::to_owned),
            tags: tags.clone(),
            created_at: unix_now(),
        };
        match self.store.save_page(&page) {
            Ok(_) if tags.is_empty() => self.note("Saved"),
            Ok(_) => self.note(format!("Saved with {}", tags.iter().map(|t| format!("#{t}")).collect::<Vec<_>>().join(" "))),
            Err(e) => self.note(e.to_string()),
        }
        self.overlay = None;
    }

    // ---------------------------------------------------------------- settings

    fn save_settings(&mut self) {
        self.look = style::Look::new(&self.settings.accent);
        if let Err(e) = self.config.save_settings(&self.settings) {
            self.note(e.to_string());
        }
    }

    // ---------------------------------------------------------------- events

    fn web(&mut self, event: Web) -> Task<Message> {
        match event {
            Web::Address { tab, url } => {
                let private = self.tab(tab).is_some_and(|t| t.space.is_private());
                if let Some(t) = self.tab_mut(tab) {
                    if query::host(&t.url) != query::host(&url) {
                        t.favicon = None;
                        t.favicon_png = None;
                    }
                    t.url.clone_from(&url);
                    t.error = None;
                }
                if !private {
                    let title = self.tab(tab).map(|t| t.title.clone()).unwrap_or_default();
                    if let Err(e) = self.store.visit(&url, &title, unix_now()) {
                        eprintln!("iris: {e}");
                    }
                }
            }
            Web::Title { tab, title } => {
                let private = self.tab(tab).is_some_and(|t| t.space.is_private());
                let url = self.tab(tab).map(|t| t.url.clone()).unwrap_or_default();
                if let Some(t) = self.tab_mut(tab) {
                    t.title = title.clone();
                }
                if !private {
                    let _ = self.store.set_title(&url, &title);
                }
            }
            Web::Loading { tab, loading, back, forward } => {
                if let Some(t) = self.tab_mut(tab) {
                    t.loading = loading;
                    t.back = back;
                    t.forward = forward;
                    if !loading {
                        t.progress = 1.0;
                    }
                }
            }
            Web::Progress { tab, value } => {
                if let Some(t) = self.tab_mut(tab) {
                    t.progress = value;
                }
            }
            Web::Favicon { tab, png } => {
                if let Some(t) = self.tab_mut(tab) {
                    t.favicon = Some(image::Handle::from_bytes(png.clone()));
                    t.favicon_png = Some(png);
                }
            }
            Web::Frame { tab } => {
                if let Some(t) = self.tab(tab) {
                    t.shared.frame_seen();
                }
            }
            Web::Blocked { tab } => {
                if let Some(t) = self.tab(tab) {
                    t.shared.blocked_seen();
                }
            }
            Web::OpenTab { opener, url, foreground } => {
                let space = self.tab(opener).map_or(Space::Default, |t| t.space.clone());
                let back = self.active;
                self.active = opener;
                self.new_tab(space, Some(url), foreground);
                if !foreground {
                    self.active = back;
                }
            }
            Web::Fullscreen { tab, on } => {
                if tab == self.active {
                    self.fullscreen = on;
                    if let Some(w) = self.window {
                        let mode = if on { window::Mode::Fullscreen } else { window::Mode::Windowed };
                        return window::set_mode(w, mode);
                    }
                }
            }
            Web::ContextMenu { tab, menu } => {
                self.overlay = Some(Overlay::Menu { tab, menu, at: self.pointer });
            }
            Web::Dialog { tab, dialog } => {
                // a page asking shows itself first
                if !self.visible(tab) {
                    self.select(tab);
                }
                let input = dialog.default_text.clone();
                let prompt = dialog.kind == DialogKind::Prompt;
                self.overlay = Some(Overlay::Dialog { dialog, input });
                self.page_focus = false;
                if prompt {
                    return operation::focus(Id::new(DIALOG));
                }
            }
            Web::Download { name, path, done } => {
                let folder = path.parent().map(|p| p.display().to_string()).unwrap_or_default();
                self.note(if done { format!("{name} is in {folder}") } else { format!("Downloading {name}") });
            }
            Web::LoadFailed { tab, url, reason } => {
                if let Some(t) = self.tab_mut(tab) {
                    t.error = Some(if reason.is_empty() { format!("{url} did not load") } else { reason });
                    t.loading = false;
                }
            }
            Web::Crashed { tab } => {
                if let Some(t) = self.tab_mut(tab) {
                    t.crashed = true;
                    t.loading = false;
                }
            }
            Web::Closed { tab } => {
                // a page that closed itself (window.close())
                if let Some(i) = self.index(tab)
                    && self.tabs[i].opened
                {
                    self.tabs[i].opened = false;
                    self.close(tab);
                }
            }
        }
        Task::none()
    }

    fn key(&mut self, event: keyboard::Event) -> Task<Message> {
        match &event {
            keyboard::Event::KeyPressed { key, physical_key, modifiers, text, repeat, .. } => {
                if self.bar.editing {
                    let n = self.bar.items.len();
                    match key {
                        Key::Named(Named::ArrowDown) if n > 0 => {
                            self.bar.selected = Some(self.bar.selected.map_or(0, |i| (i + 1) % n));
                        }
                        Key::Named(Named::ArrowUp) if n > 0 => {
                            self.bar.selected = Some(self.bar.selected.map_or(n - 1, |i| (i + n - 1) % n));
                        }
                        Key::Named(Named::Tab) if n > 0 => {
                            let i = self.bar.selected.unwrap_or(0);
                            if matches!(self.bar.items.get(i), Some(Suggestion::Space { .. } | Suggestion::Tag(_))) {
                                return self.pick(i);
                            }
                        }
                        _ => {}
                    }
                    return Task::none();
                }
                if self.page_focus
                    && self.overlay.is_none()
                    && let Some(t) = self.active_tab().filter(|t| t.opened)
                {
                    for k in keys::press(key, *physical_key, *modifiers, text.as_deref(), *repeat) {
                        self.engine.send(Cmd::Key { tab: t.id, key: k });
                    }
                }
            }
            keyboard::Event::KeyReleased { key, physical_key, modifiers, .. } => {
                if self.page_focus
                    && self.overlay.is_none()
                    && !self.bar.editing
                    && let Some(t) = self.active_tab().filter(|t| t.opened)
                {
                    self.engine.send(Cmd::Key { tab: t.id, key: keys::release(key, *physical_key, *modifiers) });
                }
            }
            keyboard::Event::ModifiersChanged(_) => {}
        }
        Task::none()
    }

    fn shortcut(&mut self, s: Shortcut) -> Task<Message> {
        let active = self.active;
        match s {
            Shortcut::NewTab => {
                let space = self.active_tab().map(|t| t.space.clone()).filter(|s| !s.is_private()).unwrap_or(Space::Default);
                self.new_tab(space, None, true);
                return self.focus_bar(String::new());
            }
            Shortcut::NewPrivate => {
                self.new_tab(Space::Private(String::new()), None, true);
                return self.focus_bar(String::new());
            }
            Shortcut::Reopen => {
                if let Some((space, url)) = self.closed.pop() {
                    self.new_tab(space, Some(url), true);
                }
            }
            Shortcut::Close => self.close(active),
            Shortcut::Bar => {
                let url = self.active_tab().map(|t| t.url.clone()).unwrap_or_default();
                return self.focus_bar(url);
            }
            Shortcut::Reload => return self.update(Message::Reload),
            Shortcut::NextTab | Shortcut::PrevTab => {
                if let Some(i) = self.index(active) {
                    let n = self.tabs.len();
                    let j = if s == Shortcut::NextTab { (i + 1) % n } else { (i + n - 1) % n };
                    let id = self.tabs[j].id;
                    self.select(id);
                }
            }
            Shortcut::Nth(k) => {
                let id = if k >= 9 { self.tabs.last().map(|t| t.id) } else { self.tabs.get(k - 1).map(|t| t.id) };
                if let Some(id) = id {
                    self.select(id);
                }
            }
            Shortcut::Save => return self.open_save(),
            Shortcut::Find => {
                if self.active_tab().is_some_and(|t| t.opened) {
                    self.find.get_or_insert_with(String::new);
                    self.page_focus = false;
                    return Task::batch([operation::focus(Id::new(FIND)), operation::select_all(Id::new(FIND))]);
                }
            }
            Shortcut::Split => return self.update(Message::Split),
            Shortcut::ZoomIn => return self.update(Message::Zoom(1)),
            Shortcut::ZoomOut => return self.update(Message::Zoom(-1)),
            Shortcut::ZoomReset => return self.update(Message::Zoom(0)),
            Shortcut::Back => return self.update(Message::Back),
            Shortcut::Forward => return self.update(Message::Forward),
            Shortcut::Settings => {
                self.overlay = if matches!(self.overlay, Some(Overlay::Settings)) { None } else { Some(Overlay::Settings) };
            }
            Shortcut::DevTools => self.engine.send(Cmd::DevTools(active)),
            Shortcut::Fullscreen => {
                self.fullscreen = !self.fullscreen;
                if let Some(w) = self.window {
                    let mode = if self.fullscreen { window::Mode::Fullscreen } else { window::Mode::Windowed };
                    return window::set_mode(w, mode);
                }
            }
        }
        Task::none()
    }

    fn menu(&mut self, action: MenuAction) -> Task<Message> {
        let tab = match &self.overlay {
            Some(Overlay::Menu { tab, .. }) => *tab,
            _ => self.active,
        };
        self.overlay = None;
        match action {
            MenuAction::OpenLink { url, space, foreground } => {
                let space = space.unwrap_or_else(|| self.tab(tab).map_or(Space::Default, |t| t.space.clone()));
                if let Some(slug) = space.slug() {
                    let slug = slug.to_owned();
                    self.add_container(&slug);
                }
                self.new_tab(space, Some(url), foreground);
            }
            MenuAction::Copy(text) => return iced::clipboard::write(text),
            MenuAction::Edit(edit) => self.engine.send(Cmd::Edit { tab, edit }),
            MenuAction::Search(words) => {
                let url = self.settings.search.url(&words);
                let space = self.tab(tab).map_or(Space::Default, |t| t.space.clone());
                self.new_tab(space, Some(url), true);
            }
            MenuAction::Back => self.engine.send(Cmd::Back(tab)),
            MenuAction::Forward => self.engine.send(Cmd::Forward(tab)),
            MenuAction::Reload => self.engine.send(Cmd::Reload(tab)),
            MenuAction::SavePage => return self.open_save(),
            MenuAction::ReopenIn(space) => self.reopen_in(space),
        }
        self.page_focus = true;
        Task::none()
    }

    pub fn update(&mut self, message: Message) -> Task<Message> {
        self.now = Instant::now();
        match message {
            Message::Web(e) => return self.web(e),
            Message::WindowId(id) => {
                self.window = id;
                if let Some(id) = id {
                    return window::scale_factor(id).map(Message::Scale);
                }
            }
            Message::Scale(s) => {
                if (s - self.scale).abs() > f32::EPSILON {
                    self.scale = s;
                    self.engine.send(Cmd::Scale(s));
                }
            }
            Message::Tick(now) => self.now = now,
            Message::Key(e) => return self.key(e),
            Message::Escape(e) => {
                if self.bar.editing {
                    self.collapse_bar();
                    self.page_focus = self.active_tab().is_some_and(|t| t.opened);
                } else if self.overlay.is_some() {
                    return self.update(Message::CloseOverlay);
                } else if self.find.is_some() {
                    return self.update(Message::FindClose);
                } else if self.fullscreen {
                    self.engine.send(Cmd::ExitFullscreen(self.active));
                    return self.shortcut(Shortcut::Fullscreen);
                } else {
                    return self.key(e);
                }
            }
            Message::Shortcut(s) => return self.shortcut(s),
            Message::Page { tab, input, at } => {
                self.pointer = at;
                if let MouseInput::Button { up: false, .. } = input {
                    if self.overlay.is_some() && !matches!(self.overlay, Some(Overlay::Dialog { .. })) {
                        self.overlay = None;
                    }
                    self.collapse_bar();
                    if tab != self.active && self.split == Some(tab) {
                        self.split = Some(self.active);
                        self.active = tab;
                    }
                    if !self.page_focus {
                        self.engine.send(Cmd::Focus { tab, focused: true });
                    }
                    self.page_focus = true;
                }
                self.engine.send(Cmd::Mouse { tab, input });
            }
            Message::ViewSize(tab, size) => {
                if let Some(t) = self.tab(tab)
                    && t.shared.set_size(size.width.round() as i32, size.height.round() as i32)
                {
                    self.engine.send(Cmd::Resized(tab));
                }
            }
            Message::NewTab(space) => {
                let space = space.unwrap_or(Space::Default);
                self.new_tab(space, None, true);
                return self.focus_bar(String::new());
            }
            Message::Select(id) => self.select(id),
            Message::Close(id) => self.close(id),
            Message::Back => self.engine.send(Cmd::Back(self.active)),
            Message::Forward => self.engine.send(Cmd::Forward(self.active)),
            Message::Reload => {
                let id = self.active;
                if let Some(t) = self.tab(id) {
                    if t.crashed || t.error.is_some() {
                        let url = t.url.clone();
                        self.navigate(id, url);
                    } else {
                        self.engine.send(Cmd::Reload(id));
                    }
                }
            }
            Message::Stop => self.engine.send(Cmd::Stop(self.active)),
            Message::Zoom(step) => self.engine.send(Cmd::Zoom { tab: self.active, step }),
            Message::BarFocus => {
                let url = self.active_tab().map(|t| t.url.clone()).unwrap_or_default();
                return self.focus_bar(url);
            }
            Message::BarInput(text) => {
                self.bar.text = text;
                self.suggest();
            }
            Message::BarSubmit => return self.submit(),
            Message::BarBlur => {
                self.collapse_bar();
                self.page_focus = self.active_tab().is_some_and(|t| t.opened);
            }
            Message::BarPick(i) => return self.pick(i),
            Message::TagToggle(t) => {
                if let Some(i) = self.filter.iter().position(|x| *x == t) {
                    self.filter.remove(i);
                } else {
                    self.filter.push(t);
                }
            }
            Message::TagPin(t) => {
                if let Some(i) = self.settings.pinned.iter().position(|x| *x == t) {
                    self.settings.pinned.remove(i);
                } else {
                    self.settings.pinned.push(t);
                }
                self.save_settings();
            }
            Message::ClearFilter => self.filter.clear(),
            Message::UseSpace(space) => {
                let id = self.active;
                match self.tab(id) {
                    Some(t) if !t.opened => {
                        if let Some(t) = self.tab_mut(id) {
                            t.space = space;
                        }
                    }
                    _ => {
                        self.new_tab(space, None, true);
                    }
                }
                return self.focus_bar(String::new());
            }
            Message::OpenSaved(p) => {
                let space = p.space();
                self.go(p.url, Some(space));
            }
            Message::SaveOpen => return self.open_save(),
            Message::SaveInput(s) => {
                if let Some(Overlay::Save { input, .. }) = &mut self.overlay {
                    *input = s;
                }
            }
            Message::SaveSubmit => self.save(),
            Message::SaveRemove => {
                if let Some(url) = self.active_tab().map(|t| t.url.clone()) {
                    match self.store.remove_page(&url) {
                        Ok(_) => self.note("Removed from saved pages"),
                        Err(e) => self.note(e.to_string()),
                    }
                }
                self.overlay = None;
            }
            Message::ShieldsSite => {
                if let Some(host) = self.active_tab().and_then(|t| query::host(&t.url)) {
                    let on = !self.shields.site_on(&host);
                    self.shields.set_site(&host, on);
                    if let Err(e) = self.store.set_shields(&host, on) {
                        self.note(e.to_string());
                    }
                    self.note(if on { format!("Shields up on {host}") } else { format!("Shields down on {host}") });
                    return self.update(Message::Reload);
                }
            }
            Message::SettingsOpen => {
                self.collapse_bar();
                self.overlay = Some(Overlay::Settings);
            }
            Message::Accent(hex) => {
                self.accent_input.clone_from(&hex);
                self.settings.accent = hex;
                self.save_settings();
            }
            Message::AccentInput(s) => {
                self.accent_input.clone_from(&s);
                if style::hex(&s).is_some() {
                    self.settings.accent = s;
                    self.save_settings();
                }
            }
            Message::Layout(l) => {
                self.settings.tabs = l;
                self.save_settings();
            }
            Message::Search(e) => {
                self.settings.search = e;
                self.save_settings();
            }
            Message::ShieldsAll(on) => {
                self.settings.shields = on;
                self.shields.set_enabled(on);
                self.save_settings();
            }
            Message::RemoveSpace(slug) => {
                if self.tabs.iter().any(|t| t.space.slug() == Some(slug.as_str())) {
                    self.note(format!("Close the tabs in @{slug} first"));
                } else if self.containers.remove(&slug) {
                    if let Err(e) = self.config.save_containers(&self.containers) {
                        self.note(e.to_string());
                    }
                    let dir = self.paths.container(&slug);
                    if let Err(e) = std::fs::remove_dir_all(&dir)
                        && e.kind() != std::io::ErrorKind::NotFound
                    {
                        self.note(format!("{}: {e}", dir.display()));
                    }
                }
            }
            Message::ClearHistory => match self.store.clear_history() {
                Ok(()) => self.note("History cleared"),
                Err(e) => self.note(e.to_string()),
            },
            Message::Split => {
                if let Some(other) = self.split.take() {
                    self.engine.send(Cmd::Visible { tab: other, visible: false });
                } else {
                    let other = self
                        .index(self.active)
                        .and_then(|i| self.tabs.get(i + 1).or_else(|| i.checked_sub(1).and_then(|j| self.tabs.get(j))))
                        .map(|t| t.id);
                    let other = match other {
                        Some(o) => o,
                        None => {
                            let space = self.active_tab().map_or(Space::Default, |t| t.space.clone());
                            let keep = self.active;
                            let id = self.new_tab(space, None, false);
                            self.active = keep;
                            id
                        }
                    };
                    self.split = Some(other);
                    self.engine.send(Cmd::Visible { tab: other, visible: true });
                }
            }
            Message::FocusPane(id) => {
                if self.split == Some(id) {
                    self.split = Some(self.active);
                    self.active = id;
                }
            }
            Message::Menu(a) => return self.menu(a),
            Message::CloseOverlay => {
                if let Some(Overlay::Dialog { dialog, .. }) = &self.overlay {
                    self.engine.send(Cmd::DialogReply { id: dialog.id, ok: false, text: String::new() });
                }
                self.overlay = None;
                self.page_focus = self.active_tab().is_some_and(|t| t.opened);
            }
            Message::DialogInput(s) => {
                if let Some(Overlay::Dialog { input, .. }) = &mut self.overlay {
                    *input = s;
                }
            }
            Message::DialogReply(ok) => {
                if let Some(Overlay::Dialog { dialog, input, .. }) = self.overlay.take() {
                    self.engine.send(Cmd::DialogReply { id: dialog.id, ok, text: input });
                }
                self.page_focus = true;
            }
            Message::FindInput(s) => {
                let tab = self.active;
                if s.is_empty() {
                    self.engine.send(Cmd::StopFind(tab));
                } else {
                    self.engine.send(Cmd::Find { tab, text: s.clone(), forward: true, next: false });
                }
                self.find = Some(s);
            }
            Message::FindNext(forward) => {
                if let Some(text) = self.find.clone().filter(|t| !t.is_empty()) {
                    self.engine.send(Cmd::Find { tab: self.active, text, forward, next: true });
                }
            }
            Message::FindClose => {
                self.find = None;
                self.engine.send(Cmd::StopFind(self.active));
                self.page_focus = true;
            }
            Message::DismissToast => self.toast = None,
        }
        Task::none()
    }
}

/// the engine's events, as messages
fn web_events() -> impl iced::futures::Stream<Item = Message> {
    iced::stream::channel(256, async |mut out: iced::futures::channel::mpsc::Sender<Message>| {
        use iced::futures::SinkExt;
        let Some(mut rx) = engine::take_events() else { return };
        while let Some(e) = rx.recv().await {
            if out.send(Message::Web(e)).await.is_err() {
                break;
            }
        }
    })
}

fn shortcut(key: &Key, physical: keyboard::key::Physical, m: Modifiers) -> Option<Shortcut> {
    use keyboard::key::{Code, Physical};
    let code = match physical {
        Physical::Code(c) => Some(c),
        Physical::Unidentified(_) => None,
    };
    let ctrl = m.command();
    if let Key::Named(n) = key {
        return match (n, ctrl, m.shift(), m.alt()) {
            (Named::Tab, true, false, _) => Some(Shortcut::NextTab),
            (Named::Tab, true, true, _) => Some(Shortcut::PrevTab),
            (Named::F5, false, _, _) => Some(Shortcut::Reload),
            (Named::F6, false, _, _) => Some(Shortcut::Bar),
            (Named::F11, false, _, _) => Some(Shortcut::Fullscreen),
            (Named::F12, false, _, _) => Some(Shortcut::DevTools),
            (Named::ArrowLeft, false, false, true) => Some(Shortcut::Back),
            (Named::ArrowRight, false, false, true) => Some(Shortcut::Forward),
            (Named::PageDown, true, false, _) => Some(Shortcut::NextTab),
            (Named::PageUp, true, false, _) => Some(Shortcut::PrevTab),
            _ => None,
        };
    }
    if m.alt() && !ctrl && code == Some(Code::KeyD) {
        return Some(Shortcut::Bar);
    }
    if !ctrl {
        return None;
    }
    let shift = m.shift();
    match code? {
        Code::KeyT if shift => Some(Shortcut::Reopen),
        Code::KeyT => Some(Shortcut::NewTab),
        Code::KeyP | Code::KeyN if shift => Some(Shortcut::NewPrivate),
        Code::KeyW => Some(Shortcut::Close),
        Code::KeyL => Some(Shortcut::Bar),
        Code::KeyR => Some(Shortcut::Reload),
        Code::KeyD => Some(Shortcut::Save),
        Code::KeyF => Some(Shortcut::Find),
        Code::KeyI if shift => Some(Shortcut::DevTools),
        Code::Backslash => Some(Shortcut::Split),
        Code::Equal | Code::NumpadAdd => Some(Shortcut::ZoomIn),
        Code::Minus | Code::NumpadSubtract => Some(Shortcut::ZoomOut),
        Code::Digit0 | Code::Numpad0 => Some(Shortcut::ZoomReset),
        Code::Comma => Some(Shortcut::Settings),
        Code::Digit1 => Some(Shortcut::Nth(1)),
        Code::Digit2 => Some(Shortcut::Nth(2)),
        Code::Digit3 => Some(Shortcut::Nth(3)),
        Code::Digit4 => Some(Shortcut::Nth(4)),
        Code::Digit5 => Some(Shortcut::Nth(5)),
        Code::Digit6 => Some(Shortcut::Nth(6)),
        Code::Digit7 => Some(Shortcut::Nth(7)),
        Code::Digit8 => Some(Shortcut::Nth(8)),
        Code::Digit9 => Some(Shortcut::Nth(9)),
        _ => None,
    }
}

fn events(event: iced::Event, status: iced::event::Status, _window: window::Id) -> Option<Message> {
    use iced::event::Status;
    match event {
        iced::Event::Keyboard(e) => {
            if let keyboard::Event::KeyPressed { key, physical_key, modifiers, .. } = &e {
                if let Some(s) = shortcut(key, *physical_key, *modifiers) {
                    return Some(Message::Shortcut(s));
                }
                if matches!(key, Key::Named(Named::Escape)) {
                    return Some(Message::Escape(e));
                }
            }
            (status == Status::Ignored).then_some(Message::Key(e))
        }
        iced::Event::Window(window::Event::Rescaled(s)) => Some(Message::Scale(s)),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tags_from_what_is_typed() {
        assert_eq!(tags_of("#Rust read, #rust  docs/api"), ["rust", "read", "docs/api"]);
        assert!(tags_of("  ").is_empty());
    }

    #[test]
    fn favicon_names_are_per_site() {
        assert_eq!(favicon_name("https://www.example.com/a"), favicon_name("https://example.com/b"));
        assert_ne!(favicon_name("https://a.com"), favicon_name("https://b.com"));
    }
}
