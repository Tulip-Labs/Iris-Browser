//! The page engine: CEF, off-screen, on its own UI thread.
//!
//! CEF runs its message loop on a thread of its own
//! (`multi_threaded_message_loop`), so the interface never waits on a page
//! and a page never waits on the interface. Every CEF object lives on CEF's
//! UI thread; the interface talks to it with [`Cmd`]s and hears back through
//! [`Event`]s. Frames go straight from `on_paint` to a GPU texture (see
//! [`crate::gpu`]), copying only what changed.
//!
//! Each `@container` is a `RequestContext`: persistent ones keep their
//! profile under `containers/<slug>`, private ones keep nothing on disk and
//! are dropped with their last tab, which takes their cookies and storage
//! out of memory.

use crate::gpu::{self, Popup, Surface};
use crate::shields::{self, Shields, Verdict};
use cef::*;
use std::cell::RefCell;
use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU32, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::Duration;
use tokio::sync::mpsc;

pub type TabId = u64;

/// lean, quiet Chromium: no sync, no phoning home, no component updates
pub const FLAGS: [&str; 10] = [
    "disable-sync",
    "disable-background-networking",
    "disable-component-update",
    "disable-default-apps",
    "enable-gpu-rasterization",
    "enable-zero-copy",
    "process-per-site",
    "disable-domain-reliability",
    "disable-client-side-phishing-detection",
    "no-pings",
];

/// Google services a browser without a Google account has no use for
const DISABLED_FEATURES: &str = "AutofillServerCommunication,OptimizationHints,MediaRouter,DialMediaRouteProvider";

// ---------------------------------------------------------------- shared

/// What the interface, CEF's UI thread, its IO thread and the GPU share
/// about one tab.
pub struct TabShared {
    pub id: TabId,
    pub surface: Mutex<Option<Surface>>,
    pub popup: Mutex<Popup>,
    size: Mutex<(i32, i32)>,
    scale: AtomicU32,
    cursor: AtomicU8,
    frame_pending: AtomicBool,
    blocked: AtomicU32,
    blocked_pending: AtomicBool,
    first_party: Mutex<String>,
}

impl std::fmt::Debug for TabShared {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TabShared").field("id", &self.id).finish_non_exhaustive()
    }
}

impl TabShared {
    pub fn new(id: TabId, scale: f32) -> Arc<TabShared> {
        Arc::new(TabShared {
            id,
            surface: Mutex::new(None),
            popup: Mutex::new(Popup::default()),
            size: Mutex::new((800, 600)),
            scale: AtomicU32::new(scale.to_bits()),
            cursor: AtomicU8::new(0),
            frame_pending: AtomicBool::new(false),
            blocked: AtomicU32::new(0),
            blocked_pending: AtomicBool::new(false),
            first_party: Mutex::new(String::new()),
        })
    }

    /// the view's size in logical pixels; true if it changed
    pub fn set_size(&self, w: i32, h: i32) -> bool {
        let mut s = self.size.lock().unwrap_or_else(|p| p.into_inner());
        let new = (w.max(1), h.max(1));
        std::mem::replace(&mut *s, new) != new
    }

    pub fn size(&self) -> (i32, i32) {
        *self.size.lock().unwrap_or_else(|p| p.into_inner())
    }

    pub fn scale(&self) -> f32 {
        f32::from_bits(self.scale.load(Ordering::Relaxed))
    }

    pub fn set_scale(&self, s: f32) {
        self.scale.store(s.to_bits(), Ordering::Relaxed);
    }

    pub fn cursor(&self) -> Cursor {
        Cursor::from_u8(self.cursor.load(Ordering::Relaxed))
    }

    /// the interface has drawn the last frame it was told of
    pub fn frame_seen(&self) {
        self.frame_pending.store(false, Ordering::Release);
    }

    pub fn blocked(&self) -> u32 {
        self.blocked.load(Ordering::Relaxed)
    }

    pub fn blocked_seen(&self) {
        self.blocked_pending.store(false, Ordering::Release);
    }

    fn reset_blocked(&self) {
        self.blocked.store(0, Ordering::Relaxed);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Cursor {
    #[default]
    Pointer,
    Hand,
    Text,
    Wait,
    Progress,
    Crosshair,
    Grab,
    Grabbing,
    NotAllowed,
    ResizeH,
    ResizeV,
    Move,
    Help,
    None,
}

impl Cursor {
    const ALL: [Cursor; 14] = [
        Cursor::Pointer,
        Cursor::Hand,
        Cursor::Text,
        Cursor::Wait,
        Cursor::Progress,
        Cursor::Crosshair,
        Cursor::Grab,
        Cursor::Grabbing,
        Cursor::NotAllowed,
        Cursor::ResizeH,
        Cursor::ResizeV,
        Cursor::Move,
        Cursor::Help,
        Cursor::None,
    ];

    fn from_u8(v: u8) -> Cursor {
        Self::ALL.get(v as usize).copied().unwrap_or_default()
    }

    fn from_cef(t: sys::cef_cursor_type_t) -> Cursor {
        use sys::cef_cursor_type_t as C;
        match t {
            C::CT_HAND => Cursor::Hand,
            C::CT_IBEAM | C::CT_VERTICALTEXT => Cursor::Text,
            C::CT_WAIT => Cursor::Wait,
            C::CT_PROGRESS => Cursor::Progress,
            C::CT_CROSS | C::CT_CELL => Cursor::Crosshair,
            C::CT_GRAB => Cursor::Grab,
            C::CT_GRABBING => Cursor::Grabbing,
            C::CT_NOTALLOWED | C::CT_NODROP => Cursor::NotAllowed,
            C::CT_EASTRESIZE | C::CT_WESTRESIZE | C::CT_EASTWESTRESIZE | C::CT_COLUMNRESIZE => Cursor::ResizeH,
            C::CT_NORTHRESIZE | C::CT_SOUTHRESIZE | C::CT_NORTHSOUTHRESIZE | C::CT_ROWRESIZE => Cursor::ResizeV,
            C::CT_MOVE => Cursor::Move,
            C::CT_HELP => Cursor::Help,
            C::CT_NONE => Cursor::None,
            _ => Cursor::Pointer,
        }
    }
}

// ---------------------------------------------------------------- protocol

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Button {
    Left,
    Middle,
    Right,
}

#[derive(Debug, Clone, Copy)]
pub enum MouseInput {
    Move { x: i32, y: i32, mods: u32 },
    Leave { x: i32, y: i32, mods: u32 },
    Button { x: i32, y: i32, mods: u32, button: Button, up: bool, clicks: i32 },
    Wheel { x: i32, y: i32, mods: u32, dx: i32, dy: i32 },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyKind {
    RawDown,
    Up,
    Char,
}

#[derive(Debug, Clone, Copy)]
pub struct KeyInput {
    pub kind: KeyKind,
    pub mods: u32,
    pub windows_code: i32,
    pub native_code: i32,
    pub character: u16,
    pub unmodified: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Edit {
    Undo,
    Redo,
    Cut,
    Copy,
    Paste,
    SelectAll,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DialogKind {
    Alert,
    Confirm,
    Prompt,
}

#[derive(Debug, Clone)]
pub struct Dialog {
    pub id: u64,
    pub kind: DialogKind,
    pub origin: String,
    pub message: String,
    pub default_text: String,
}

#[derive(Debug, Clone, Default)]
pub struct ContextMenu {
    pub link: Option<String>,
    pub selection: Option<String>,
    pub image: Option<String>,
    pub editable: bool,
}

#[derive(Debug, Clone)]
pub enum Event {
    Address {
        tab: TabId,
        url: String,
    },
    Title {
        tab: TabId,
        title: String,
    },
    Loading {
        tab: TabId,
        loading: bool,
        back: bool,
        forward: bool,
    },
    Progress {
        tab: TabId,
        value: f32,
    },
    Favicon {
        tab: TabId,
        png: Vec<u8>,
    },
    Frame {
        tab: TabId,
    },
    Blocked {
        tab: TabId,
    },
    /// a page asked for a new tab (a link with a target, window.open)
    OpenTab {
        opener: TabId,
        url: String,
        foreground: bool,
    },
    Fullscreen {
        tab: TabId,
        on: bool,
    },
    ContextMenu {
        tab: TabId,
        menu: ContextMenu,
    },
    Dialog {
        tab: TabId,
        dialog: Dialog,
    },
    Download {
        name: String,
        path: PathBuf,
        done: bool,
    },
    LoadFailed {
        tab: TabId,
        url: String,
        reason: String,
    },
    Crashed {
        tab: TabId,
    },
    Closed {
        tab: TabId,
    },
}

/// where a tab's cookies and storage live
#[derive(Debug, Clone)]
pub enum Profile {
    /// the default session (`Settings::cache_path`)
    Default,
    /// a persistent container's own directory
    Disk { key: String, path: PathBuf },
    /// memory only, shared by the tabs of one private container
    Memory { key: String },
}

impl Profile {
    fn key(&self) -> &str {
        match self {
            Profile::Default => "default",
            Profile::Disk { key, .. } | Profile::Memory { key } => key,
        }
    }
}

#[derive(Debug)]
pub enum Cmd {
    Open {
        shared: Arc<TabShared>,
        profile: Profile,
        url: String,
        visible: bool,
    },
    Load {
        tab: TabId,
        url: String,
    },
    Back(TabId),
    Forward(TabId),
    Reload(TabId),
    Stop(TabId),
    Resized(TabId),
    Visible {
        tab: TabId,
        visible: bool,
    },
    Focus {
        tab: TabId,
        focused: bool,
    },
    Mouse {
        tab: TabId,
        input: MouseInput,
    },
    Key {
        tab: TabId,
        key: KeyInput,
    },
    /// +1 in, -1 out, 0 back to 100%
    Zoom {
        tab: TabId,
        step: i32,
    },
    Edit {
        tab: TabId,
        edit: Edit,
    },
    Find {
        tab: TabId,
        text: String,
        forward: bool,
        next: bool,
    },
    StopFind(TabId),
    ExitFullscreen(TabId),
    DevTools(TabId),
    DialogReply {
        id: u64,
        ok: bool,
        text: String,
    },
    Close(TabId),
    Scale(f32),
    RepaintAll,
}

// ---------------------------------------------------------------- the queue

struct Globals {
    events: mpsc::UnboundedSender<Event>,
    shields: Arc<Shields>,
    downloads: PathBuf,
}

static GLOBALS: OnceLock<Globals> = OnceLock::new();
static RECEIVER: Mutex<Option<mpsc::UnboundedReceiver<Event>>> = Mutex::new(None);
static QUEUE: Mutex<VecDeque<Cmd>> = Mutex::new(VecDeque::new());
static SCHEDULED: AtomicBool = AtomicBool::new(false);
static READY: AtomicBool = AtomicBool::new(false);
/// browsers alive, to wait for them all to close before CEF shuts down
static LIVE: (Mutex<usize>, Condvar) = (Mutex::new(0), Condvar::new());

fn emit(e: Event) {
    if let Some(g) = GLOBALS.get() {
        let _ = g.events.send(e);
    }
}

/// the interface's end of the events; taken once
pub fn take_events() -> Option<mpsc::UnboundedReceiver<Event>> {
    RECEIVER.lock().ok()?.take()
}

/// the interface's handle on the engine
#[derive(Debug, Clone, Copy)]
pub struct Engine;

impl Engine {
    pub fn send(self, cmd: Cmd) {
        QUEUE.lock().unwrap_or_else(|p| p.into_inner()).push_back(cmd);
        schedule();
    }
}

fn schedule() {
    if READY.load(Ordering::Acquire) && !SCHEDULED.swap(true, Ordering::AcqRel) {
        let mut task = DrainTask::new();
        post_task(ThreadId::from(sys::cef_thread_id_t::TID_UI), Some(&mut task));
    }
}

wrap_task! {
    struct DrainTask;
    impl Task {
        fn execute(&self) {
            SCHEDULED.store(false, Ordering::Release);
            loop {
                let next = QUEUE.lock().unwrap_or_else(|p| p.into_inner()).pop_front();
                match next {
                    Some(cmd) => run(cmd),
                    None => break,
                }
            }
        }
    }
}

// ---------------------------------------------------------------- UI-thread state

struct Tab {
    browser: Option<Browser>,
    shared: Arc<TabShared>,
    profile: String,
}

struct Context {
    ctx: RequestContext,
    tabs: usize,
    memory: bool,
}

#[derive(Default)]
struct Runtime {
    tabs: HashMap<TabId, Tab>,
    contexts: HashMap<String, Context>,
    dialogs: HashMap<u64, JsdialogCallback>,
    next_dialog: u64,
    scale: f32,
}

thread_local! {
    static STATE: RefCell<Runtime> = RefCell::new(Runtime { scale: 1.0, ..Runtime::default() });
}

/// short borrows only: never call into CEF while holding one, CEF may call
/// back into a handler that borrows again
fn with<T>(f: impl FnOnce(&mut Runtime) -> T) -> T {
    STATE.with(|s| f(&mut s.borrow_mut()))
}

fn host(tab: TabId) -> Option<BrowserHost> {
    with(|s| s.tabs.get(&tab).and_then(|t| t.browser.clone())).and_then(|b| b.host())
}

fn browser(tab: TabId) -> Option<Browser> {
    with(|s| s.tabs.get(&tab).and_then(|t| t.browser.clone()))
}

fn context_for(profile: &Profile) -> Option<RequestContext> {
    let key = profile.key().to_owned();
    if let Some(ctx) = with(|s| s.contexts.get(&key).map(|c| c.ctx.clone())) {
        return Some(ctx);
    }
    let (ctx, memory) = match profile {
        Profile::Default => (request_context_get_global_context()?, false),
        Profile::Disk { path, .. } => {
            let settings = RequestContextSettings {
                cache_path: CefString::from(path.to_string_lossy().as_ref()),
                persist_session_cookies: 1,
                ..Default::default()
            };
            (request_context_create_context(Some(&settings), None)?, false)
        }
        // an empty cache_path: an in-memory ("incognito") context
        Profile::Memory { .. } => (request_context_create_context(Some(&RequestContextSettings::default()), None)?, true),
    };
    with(|s| s.contexts.insert(key, Context { ctx: ctx.clone(), tabs: 0, memory }));
    Some(ctx)
}

fn run(cmd: Cmd) {
    match cmd {
        Cmd::Open { shared, profile, url, visible } => open(shared, profile, url, visible),
        Cmd::Load { tab, url } => {
            if let Some(frame) = browser(tab).and_then(|b| b.main_frame()) {
                frame.load_url(Some(&CefString::from(url.as_str())));
            }
        }
        Cmd::Back(tab) => {
            if let Some(b) = browser(tab) {
                b.go_back();
            }
        }
        Cmd::Forward(tab) => {
            if let Some(b) = browser(tab) {
                b.go_forward();
            }
        }
        Cmd::Reload(tab) => {
            if let Some(b) = browser(tab) {
                b.reload();
            }
        }
        Cmd::Stop(tab) => {
            if let Some(b) = browser(tab) {
                b.stop_load();
            }
        }
        Cmd::Resized(tab) => {
            if let Some(h) = host(tab) {
                h.was_resized();
            }
        }
        Cmd::Visible { tab, visible } => {
            if let Some(h) = host(tab) {
                h.was_hidden(i32::from(!visible));
                if visible {
                    h.invalidate(PaintElementType::from(sys::cef_paint_element_type_t::PET_VIEW));
                }
            }
        }
        Cmd::Focus { tab, focused } => {
            if let Some(h) = host(tab) {
                h.set_focus(i32::from(focused));
            }
        }
        Cmd::Mouse { tab, input } => {
            if let Some(h) = host(tab) {
                mouse(&h, input);
            }
        }
        Cmd::Key { tab, key } => {
            if let Some(h) = host(tab) {
                let kind = match key.kind {
                    KeyKind::RawDown => sys::cef_key_event_type_t::CEF_KEY_EVENT_RAWKEYDOWN,
                    KeyKind::Up => sys::cef_key_event_type_t::CEF_KEY_EVENT_KEYUP,
                    KeyKind::Char => sys::cef_key_event_type_t::CEF_KEY_EVENT_CHAR,
                };
                let event = KeyEvent {
                    type_: KeyEventType::from(kind),
                    modifiers: key.mods,
                    windows_key_code: key.windows_code,
                    native_key_code: key.native_code,
                    character: key.character,
                    unmodified_character: key.unmodified,
                    ..Default::default()
                };
                h.send_key_event(Some(&event));
            }
        }
        Cmd::Zoom { tab, step } => {
            if let Some(h) = host(tab) {
                let level = if step == 0 { 0.0 } else { (h.zoom_level() + 0.5 * f64::from(step)).clamp(-4.0, 6.0) };
                h.set_zoom_level(level);
            }
        }
        Cmd::Edit { tab, edit } => {
            if let Some(f) = browser(tab).and_then(|b| b.focused_frame().or_else(|| b.main_frame())) {
                match edit {
                    Edit::Undo => f.undo(),
                    Edit::Redo => f.redo(),
                    Edit::Cut => f.cut(),
                    Edit::Copy => f.copy(),
                    Edit::Paste => f.paste(),
                    Edit::SelectAll => f.select_all(),
                }
            }
        }
        Cmd::Find { tab, text, forward, next } => {
            if let Some(h) = host(tab) {
                h.find(Some(&CefString::from(text.as_str())), i32::from(forward), 0, i32::from(next));
            }
        }
        Cmd::StopFind(tab) => {
            if let Some(h) = host(tab) {
                h.stop_finding(1);
            }
        }
        Cmd::ExitFullscreen(tab) => {
            if let Some(h) = host(tab) {
                h.exit_fullscreen(1);
            }
        }
        Cmd::DevTools(tab) => {
            if let Some(h) = host(tab) {
                let info = WindowInfo::default();
                h.show_dev_tools(Some(&info), None, None, None);
            }
        }
        Cmd::DialogReply { id, ok, text } => {
            if let Some(cb) = with(|s| s.dialogs.remove(&id)) {
                cb.cont(i32::from(ok), Some(&CefString::from(text.as_str())));
            }
        }
        Cmd::Close(tab) => {
            if let Some(h) = host(tab) {
                h.close_browser(1);
            } else {
                with(|s| s.tabs.remove(&tab));
            }
        }
        Cmd::Scale(scale) => {
            let hosts: Vec<(Arc<TabShared>, Option<BrowserHost>)> = with(|s| {
                s.scale = scale;
                s.tabs.values().map(|t| (t.shared.clone(), t.browser.as_ref().and_then(|b| b.host()))).collect()
            });
            for (shared, host) in hosts {
                shared.set_scale(scale);
                if let Some(h) = host {
                    h.notify_screen_info_changed();
                    h.was_resized();
                }
            }
        }
        Cmd::RepaintAll => {
            let hosts: Vec<BrowserHost> = with(|s| s.tabs.values().filter_map(|t| t.browser.as_ref().and_then(|b| b.host())).collect());
            for h in hosts {
                h.invalidate(PaintElementType::from(sys::cef_paint_element_type_t::PET_VIEW));
            }
        }
    }
}

fn mouse(h: &BrowserHost, input: MouseInput) {
    use sys::cef_mouse_button_type_t as B;
    match input {
        MouseInput::Move { x, y, mods } => h.send_mouse_move_event(Some(&MouseEvent { x, y, modifiers: mods }), 0),
        MouseInput::Leave { x, y, mods } => h.send_mouse_move_event(Some(&MouseEvent { x, y, modifiers: mods }), 1),
        MouseInput::Button { x, y, mods, button, up, clicks } => {
            let b = match button {
                Button::Left => B::CEF_MOUSE_BUTTON_LEFT,
                Button::Middle => B::CEF_MOUSE_BUTTON_MIDDLE,
                Button::Right => B::CEF_MOUSE_BUTTON_RIGHT,
            };
            h.send_mouse_click_event(Some(&MouseEvent { x, y, modifiers: mods }), MouseButtonType::from(b), i32::from(up), clicks);
        }
        MouseInput::Wheel { x, y, mods, dx, dy } => h.send_mouse_wheel_event(Some(&MouseEvent { x, y, modifiers: mods }), dx, dy),
    }
}

fn open(shared: Arc<TabShared>, profile: Profile, url: String, visible: bool) {
    let tab = shared.id;
    let Some(mut ctx) = context_for(&profile) else {
        emit(Event::LoadFailed { tab, url, reason: "no request context".into() });
        return;
    };
    let scale = with(|s| s.scale);
    shared.set_scale(scale);
    let key = profile.key().to_owned();
    with(|s| {
        if let Some(c) = s.contexts.get_mut(&key) {
            c.tabs += 1;
        }
        s.tabs.insert(tab, Tab { browser: None, shared: shared.clone(), profile: key.clone() });
    });

    let window_info = WindowInfo { windowless_rendering_enabled: 1, ..Default::default() };
    let settings = BrowserSettings { windowless_frame_rate: 60, background_color: 0xFFFF_FFFF, ..Default::default() };
    let mut client = client(shared);
    let browser = browser_host_create_browser_sync(
        Some(&window_info),
        Some(&mut client),
        Some(&CefString::from(url.as_str())),
        Some(&settings),
        None,
        Some(&mut ctx),
    );
    match browser {
        Some(b) => {
            if let Some(h) = b.host() {
                h.was_hidden(i32::from(!visible));
            }
            with(|s| {
                if let Some(t) = s.tabs.get_mut(&tab) {
                    t.browser = Some(b);
                }
            });
            *LIVE.0.lock().unwrap_or_else(|p| p.into_inner()) += 1;
        }
        None => {
            forget(tab);
            emit(Event::LoadFailed { tab, url, reason: "the browser could not be made".into() });
        }
    }
}

/// a tab is gone: its private context goes with the last of its tabs
fn forget(tab: TabId) {
    let dropped = with(|s| {
        let t = s.tabs.remove(&tab)?;
        let c = s.contexts.get_mut(&t.profile)?;
        c.tabs = c.tabs.saturating_sub(1);
        if c.tabs == 0 && c.memory { s.contexts.remove(&t.profile).map(|c| c.ctx) } else { None }
    });
    drop(dropped);
}

// ---------------------------------------------------------------- start and stop

pub struct Start {
    pub root: PathBuf,
    pub default_profile: PathBuf,
    pub downloads: PathBuf,
    pub shields: Arc<Shields>,
}

/// call first in `main`: runs CEF's helper processes (renderer, GPU...) and
/// returns their exit code; None in the browser process
pub fn subprocess(args: &args::Args) -> Option<i32> {
    let _ = api_hash(sys::CEF_API_VERSION_LAST, 0);
    let mut app = IrisApp::new();
    let code = execute_process(Some(args.as_main_args()), Some(&mut app), std::ptr::null_mut());
    (code >= 0).then_some(code)
}

#[derive(Debug, thiserror::Error)]
pub enum StartError {
    #[error("CEF did not initialize (another Iris on the same profile? see the log above)")]
    Initialize,
    #[error("CEF's files (icudtl.dat, *.pak, locales/) are not in {0}; set IRIS_CEF_DIR to where they are")]
    Runtime(PathBuf),
    #[error("the engine was started twice")]
    Twice,
}

/// where libcef.so's files are: beside the program (as cef-dll-sys and the
/// Nix package put them), or IRIS_CEF_DIR
fn runtime_dir() -> Result<(PathBuf, PathBuf), StartError> {
    let exe = std::env::current_exe().and_then(|e| e.canonicalize()).map_err(|_| StartError::Runtime(PathBuf::from("/proc/self/exe")))?;
    let dir = match std::env::var_os("IRIS_CEF_DIR") {
        Some(d) => PathBuf::from(d),
        None => exe.parent().map(PathBuf::from).unwrap_or_default(),
    };
    if dir.join("icudtl.dat").is_file() { Ok((exe, dir)) } else { Err(StartError::Runtime(dir)) }
}

pub fn start(args: &args::Args, start: Start) -> Result<Engine, StartError> {
    let (exe, runtime) = runtime_dir()?;
    let path = |p: &std::path::Path| CefString::from(p.to_string_lossy().as_ref());
    let (tx, rx) = mpsc::unbounded_channel();
    GLOBALS.set(Globals { events: tx, shields: start.shields, downloads: start.downloads }).map_err(|_| StartError::Twice)?;
    *RECEIVER.lock().unwrap_or_else(|p| p.into_inner()) = Some(rx);

    let settings = Settings {
        windowless_rendering_enabled: 1,
        multi_threaded_message_loop: 1,
        // named outright, not found by CEF from where libcef.so was loaded
        browser_subprocess_path: path(&exe),
        resources_dir_path: path(&runtime),
        locales_dir_path: path(&runtime.join("locales")),
        root_cache_path: CefString::from(start.root.to_string_lossy().as_ref()),
        cache_path: CefString::from(start.default_profile.to_string_lossy().as_ref()),
        persist_session_cookies: 1,
        background_color: 0xFFFF_FFFF,
        log_severity: LogSeverity::from(sys::cef_log_severity_t::LOGSEVERITY_WARNING),
        ..Default::default()
    };
    let mut app = IrisApp::new();
    if initialize(Some(args.as_main_args()), Some(&settings), Some(&mut app), std::ptr::null_mut()) != 1 {
        return Err(StartError::Initialize);
    }
    Ok(Engine)
}

/// closes every browser, waits for them (a few seconds at most), then shuts
/// CEF down; on the main thread, after the interface has gone
pub fn shutdown() {
    QUEUE.lock().unwrap_or_else(|p| p.into_inner()).clear();
    if READY.load(Ordering::Acquire) {
        let mut task = CloseAllTask::new();
        post_task(ThreadId::from(sys::cef_thread_id_t::TID_UI), Some(&mut task));
        let (lock, cv) = &LIVE;
        let _ = cv.wait_timeout_while(lock.lock().unwrap_or_else(|p| p.into_inner()), Duration::from_secs(4), |n| *n > 0);
    }
    cef::shutdown();
}

wrap_task! {
    struct CloseAllTask;
    impl Task {
        fn execute(&self) {
            let hosts: Vec<BrowserHost> =
                with(|s| s.tabs.values().filter_map(|t| t.browser.as_ref().and_then(|b| b.host())).collect());
            for h in hosts {
                h.close_browser(1);
            }
        }
    }
}

// ---------------------------------------------------------------- the app

wrap_app! {
    struct IrisApp;
    impl App {
        fn on_before_command_line_processing(&self, process_type: Option<&CefString>, command_line: Option<&mut CommandLine>) {
            let browser_process = process_type.is_none_or(|t| t.to_string().is_empty());
            let Some(cl) = command_line else { return };
            if browser_process {
                for flag in FLAGS {
                    cl.append_switch(Some(&CefString::from(flag)));
                }
                cl.append_switch_with_value(Some(&CefString::from("disable-features")), Some(&CefString::from(DISABLED_FEATURES)));
            }
        }

        fn browser_process_handler(&self) -> Option<BrowserProcessHandler> {
            Some(IrisProcess::new())
        }
    }
}

wrap_browser_process_handler! {
    struct IrisProcess;
    impl BrowserProcessHandler {
        fn on_context_initialized(&self) {
            READY.store(true, Ordering::Release);
            schedule();
        }
    }
}

// ---------------------------------------------------------------- per-tab handlers

/// a tab's handlers, made once (CEF asks for them often)
#[derive(Clone)]
struct Handlers {
    render: RenderHandler,
    display: DisplayHandler,
    load: LoadHandler,
    life_span: LifeSpanHandler,
    request: RequestHandler,
    menu: ContextMenuHandler,
    dialogs: JsdialogHandler,
    downloads: DownloadHandler,
}

fn client(shared: Arc<TabShared>) -> Client {
    let tab = shared.id;
    IrisClient::new(Handlers {
        render: IrisRender::new(shared.clone()),
        display: IrisDisplay::new(shared.clone()),
        load: IrisLoad::new(shared.clone()),
        life_span: IrisLifeSpan::new(tab),
        request: IrisRequest::new(IrisResources::new(shared), tab),
        menu: IrisMenu::new(tab),
        dialogs: IrisDialogs::new(tab),
        downloads: IrisDownloads::new(),
    })
}

wrap_client! {
    struct IrisClient {
        h: Handlers,
    }
    impl Client {
        fn render_handler(&self) -> Option<RenderHandler> {
            Some(self.h.render.clone())
        }
        fn display_handler(&self) -> Option<DisplayHandler> {
            Some(self.h.display.clone())
        }
        fn load_handler(&self) -> Option<LoadHandler> {
            Some(self.h.load.clone())
        }
        fn life_span_handler(&self) -> Option<LifeSpanHandler> {
            Some(self.h.life_span.clone())
        }
        fn request_handler(&self) -> Option<RequestHandler> {
            Some(self.h.request.clone())
        }
        fn context_menu_handler(&self) -> Option<ContextMenuHandler> {
            Some(self.h.menu.clone())
        }
        fn jsdialog_handler(&self) -> Option<JsdialogHandler> {
            Some(self.h.dialogs.clone())
        }
        fn download_handler(&self) -> Option<DownloadHandler> {
            Some(self.h.downloads.clone())
        }
    }
}

wrap_render_handler! {
    struct IrisRender {
        shared: Arc<TabShared>,
    }
    impl RenderHandler {
        fn view_rect(&self, _browser: Option<&mut Browser>, rect: Option<&mut Rect>) {
            if let Some(rect) = rect {
                let (w, h) = self.shared.size();
                *rect = Rect { x: 0, y: 0, width: w, height: h };
            }
        }

        fn screen_info(&self, _browser: Option<&mut Browser>, screen_info: Option<&mut ScreenInfo>) -> ::std::os::raw::c_int {
            match screen_info {
                Some(info) => {
                    info.device_scale_factor = self.shared.scale();
                    1
                }
                None => 0,
            }
        }

        fn on_popup_show(&self, _browser: Option<&mut Browser>, show: ::std::os::raw::c_int) {
            let mut p = self.shared.popup.lock().unwrap_or_else(|p| p.into_inner());
            if show == 0 {
                p.rect = None;
                p.surface = None;
            }
        }

        fn on_popup_size(&self, _browser: Option<&mut Browser>, rect: Option<&Rect>) {
            if let Some(r) = rect {
                self.shared.popup.lock().unwrap_or_else(|p| p.into_inner()).rect = Some([r.x, r.y, r.width, r.height]);
            }
        }

        fn on_paint(
            &self,
            _browser: Option<&mut Browser>,
            type_: PaintElementType,
            dirty_rects: Option<&[Rect]>,
            buffer: *const u8,
            width: ::std::os::raw::c_int,
            height: ::std::os::raw::c_int,
        ) {
            if buffer.is_null() || width <= 0 || height <= 0 {
                return;
            }
            let (w, h) = (width as u32, height as u32);
            // SAFETY: CEF hands a BGRA buffer of width * height pixels, valid
            // for the length of this call
            let pixels = unsafe { std::slice::from_raw_parts(buffer, w as usize * h as usize * 4) };
            let dirty: Vec<[u32; 4]> = dirty_rects
                .unwrap_or_default()
                .iter()
                .map(|r| [r.x.max(0) as u32, r.y.max(0) as u32, r.width.max(0) as u32, r.height.max(0) as u32])
                .collect();
            let painted = if type_ == PaintElementType::from(sys::cef_paint_element_type_t::PET_POPUP) {
                let mut p = self.shared.popup.lock().unwrap_or_else(|p| p.into_inner());
                gpu::paint(&mut p.surface, w, h, pixels, &dirty)
            } else {
                let mut s = self.shared.surface.lock().unwrap_or_else(|p| p.into_inner());
                gpu::paint(&mut s, w, h, pixels, &dirty)
            };
            if painted && !self.shared.frame_pending.swap(true, Ordering::AcqRel) {
                emit(Event::Frame { tab: self.shared.id });
            }
        }
    }
}

wrap_display_handler! {
    struct IrisDisplay {
        shared: Arc<TabShared>,
    }
    impl DisplayHandler {
        fn on_address_change(&self, _browser: Option<&mut Browser>, frame: Option<&mut Frame>, url: Option<&CefString>) {
            let main = frame.is_some_and(|f| f.is_main() == 1);
            if let (true, Some(url)) = (main, url) {
                let url = url.to_string();
                let mut fp = self.shared.first_party.lock().unwrap_or_else(|p| p.into_inner());
                if crate::query::host(&fp) != crate::query::host(&url) {
                    self.shared.reset_blocked();
                }
                fp.clone_from(&url);
                drop(fp);
                emit(Event::Address { tab: self.shared.id, url });
            }
        }

        fn on_title_change(&self, _browser: Option<&mut Browser>, title: Option<&CefString>) {
            emit(Event::Title { tab: self.shared.id, title: title.map(|t| t.to_string()).unwrap_or_default() });
        }

        fn on_favicon_urlchange(&self, browser: Option<&mut Browser>, icon_urls: Option<&mut CefStringList>) {
            let first = icon_urls.and_then(|l| std::mem::take(l).into_iter().next()).map(|u| u.to_string());
            let (Some(url), Some(host)) = (first, browser.and_then(|b| b.host())) else { return };
            let size = (32.0 * self.shared.scale()).round() as u32;
            let mut cb = IrisFavicon::new(self.shared.id, self.shared.scale());
            host.download_image(Some(&CefString::from(url.as_str())), 1, size, 0, Some(&mut cb));
        }

        fn on_fullscreen_mode_change(&self, _browser: Option<&mut Browser>, fullscreen: ::std::os::raw::c_int) {
            emit(Event::Fullscreen { tab: self.shared.id, on: fullscreen != 0 });
        }

        fn on_loading_progress_change(&self, _browser: Option<&mut Browser>, progress: f64) {
            emit(Event::Progress { tab: self.shared.id, value: progress as f32 });
        }

        fn on_cursor_change(
            &self,
            _browser: Option<&mut Browser>,
            _cursor: ::std::os::raw::c_ulong,
            type_: CursorType,
            _custom_cursor_info: Option<&CursorInfo>,
        ) -> ::std::os::raw::c_int {
            let c = Cursor::from_cef(*type_.as_ref());
            let idx = Cursor::ALL.iter().position(|k| *k == c).unwrap_or(0) as u8;
            self.shared.cursor.store(idx, Ordering::Relaxed);
            1
        }
    }
}

wrap_download_image_callback! {
    struct IrisFavicon {
        tab: TabId,
        scale: f32,
    }
    impl DownloadImageCallback {
        fn on_download_image_finished(&self, _image_url: Option<&CefString>, _http_status_code: ::std::os::raw::c_int, image: Option<&mut Image>) {
            let Some(image) = image else { return };
            if let Some(png) = image.as_png(self.scale, 1, None, None) {
                let mut bytes = vec![0u8; png.size()];
                let n = png.data(Some(&mut bytes), 0);
                bytes.truncate(n);
                if !bytes.is_empty() {
                    emit(Event::Favicon { tab: self.tab, png: bytes });
                }
            }
        }
    }
}

wrap_load_handler! {
    struct IrisLoad {
        shared: Arc<TabShared>,
    }
    impl LoadHandler {
        fn on_loading_state_change(
            &self,
            _browser: Option<&mut Browser>,
            is_loading: ::std::os::raw::c_int,
            can_go_back: ::std::os::raw::c_int,
            can_go_forward: ::std::os::raw::c_int,
        ) {
            emit(Event::Loading { tab: self.shared.id, loading: is_loading != 0, back: can_go_back != 0, forward: can_go_forward != 0 });
        }

        fn on_load_error(
            &self,
            _browser: Option<&mut Browser>,
            frame: Option<&mut Frame>,
            error_code: Errorcode,
            error_text: Option<&CefString>,
            failed_url: Option<&CefString>,
        ) {
            // ERR_ABORTED: a navigation replaced by another, not a failure
            let aborted = *error_code.as_ref() == sys::cef_errorcode_t::ERR_ABORTED;
            if aborted || !frame.is_some_and(|f| f.is_main() == 1) {
                return;
            }
            emit(Event::LoadFailed {
                tab: self.shared.id,
                url: failed_url.map(|u| u.to_string()).unwrap_or_default(),
                reason: error_text.map(|t| t.to_string()).unwrap_or_default(),
            });
        }
    }
}

wrap_life_span_handler! {
    struct IrisLifeSpan {
        tab: TabId,
    }
    impl LifeSpanHandler {
        fn on_before_popup(
            &self,
            _browser: Option<&mut Browser>,
            _frame: Option<&mut Frame>,
            _popup_id: ::std::os::raw::c_int,
            target_url: Option<&CefString>,
            _target_frame_name: Option<&CefString>,
            target_disposition: WindowOpenDisposition,
            _user_gesture: ::std::os::raw::c_int,
            _popup_features: Option<&PopupFeatures>,
            _window_info: Option<&mut WindowInfo>,
            _client: Option<&mut Option<Client>>,
            _settings: Option<&mut BrowserSettings>,
            _extra_info: Option<&mut Option<DictionaryValue>>,
            _no_javascript_access: Option<&mut ::std::os::raw::c_int>,
        ) -> ::std::os::raw::c_int {
            // every new window is a tab in the same container
            if let Some(url) = target_url.map(|u| u.to_string()).filter(|u| !u.is_empty()) {
                let background = *target_disposition.as_ref() == sys::cef_window_open_disposition_t::CEF_WOD_NEW_BACKGROUND_TAB;
                emit(Event::OpenTab { opener: self.tab, url, foreground: !background });
            }
            1
        }

        fn on_before_close(&self, _browser: Option<&mut Browser>) {
            forget(self.tab);
            let (lock, cv) = &LIVE;
            let mut n = lock.lock().unwrap_or_else(|p| p.into_inner());
            *n = n.saturating_sub(1);
            cv.notify_all();
            drop(n);
            emit(Event::Closed { tab: self.tab });
        }
    }
}

wrap_request_handler! {
    struct IrisRequest {
        resources: ResourceRequestHandler,
        tab: TabId,
    }
    impl RequestHandler {
        fn resource_request_handler(
            &self,
            _browser: Option<&mut Browser>,
            _frame: Option<&mut Frame>,
            _request: Option<&mut Request>,
            _is_navigation: ::std::os::raw::c_int,
            _is_download: ::std::os::raw::c_int,
            _request_initiator: Option<&CefString>,
            _disable_default_handling: Option<&mut ::std::os::raw::c_int>,
        ) -> Option<ResourceRequestHandler> {
            Some(self.resources.clone())
        }

        fn on_render_process_terminated(
            &self,
            _browser: Option<&mut Browser>,
            _status: TerminationStatus,
            _error_code: ::std::os::raw::c_int,
            _error_string: Option<&CefString>,
        ) {
            emit(Event::Crashed { tab: self.tab });
        }
    }
}

wrap_resource_request_handler! {
    struct IrisResources {
        shared: Arc<TabShared>,
    }
    impl ResourceRequestHandler {
        // CEF's IO thread
        fn on_before_resource_load(
            &self,
            _browser: Option<&mut Browser>,
            _frame: Option<&mut Frame>,
            request: Option<&mut Request>,
            _callback: Option<&mut Callback>,
        ) -> ReturnValue {
            let go = ReturnValue::from(sys::cef_return_value_t::RV_CONTINUE);
            let (Some(g), Some(request)) = (GLOBALS.get(), request) else { return go };
            let kind = shields::kind(*request.resource_type().as_ref());
            if kind == "document" {
                return go;
            }
            let url = CefString::from(&request.url()).to_string();
            if !(url.starts_with("https://") || url.starts_with("http://") || url.starts_with("wss://") || url.starts_with("ws://")) {
                return go;
            }
            let first_party = self.shared.first_party.lock().unwrap_or_else(|p| p.into_inner()).clone();
            let Some(site) = crate::query::host(&first_party) else { return go };
            if !g.shields.site_on(&site) {
                return go;
            }
            match g.shields.check(&url, &first_party, kind) {
                Verdict::Allow => go,
                Verdict::Rewrite(to) => {
                    request.set_url(Some(&CefString::from(to.as_str())));
                    go
                }
                Verdict::Block => {
                    self.shared.blocked.fetch_add(1, Ordering::Relaxed);
                    if !self.shared.blocked_pending.swap(true, Ordering::AcqRel) {
                        emit(Event::Blocked { tab: self.shared.id });
                    }
                    ReturnValue::from(sys::cef_return_value_t::RV_CANCEL)
                }
            }
        }
    }
}

wrap_context_menu_handler! {
    struct IrisMenu {
        tab: TabId,
    }
    impl ContextMenuHandler {
        fn run_context_menu(
            &self,
            _browser: Option<&mut Browser>,
            _frame: Option<&mut Frame>,
            params: Option<&mut ContextMenuParams>,
            _model: Option<&mut MenuModel>,
            callback: Option<&mut RunContextMenuCallback>,
        ) -> ::std::os::raw::c_int {
            // Iris draws its own menu; Chromium's is dismissed at once
            if let Some(cb) = callback {
                cb.cancel();
            }
            let Some(p) = params else { return 1 };
            let some = |s: CefStringUserfree| Some(CefString::from(&s).to_string()).filter(|s| !s.is_empty());
            let image = (*p.media_type().as_ref() == sys::cef_context_menu_media_type_t::CM_MEDIATYPE_IMAGE)
                .then(|| some(p.source_url()))
                .flatten();
            emit(Event::ContextMenu {
                tab: self.tab,
                menu: ContextMenu {
                    link: some(p.link_url()),
                    selection: some(p.selection_text()),
                    image,
                    editable: p.is_editable() != 0,
                },
            });
            1
        }
    }
}

wrap_jsdialog_handler! {
    struct IrisDialogs {
        tab: TabId,
    }
    impl JsdialogHandler {
        fn on_jsdialog(
            &self,
            _browser: Option<&mut Browser>,
            origin_url: Option<&CefString>,
            dialog_type: JsdialogType,
            message_text: Option<&CefString>,
            default_prompt_text: Option<&CefString>,
            callback: Option<&mut JsdialogCallback>,
            _suppress_message: Option<&mut ::std::os::raw::c_int>,
        ) -> ::std::os::raw::c_int {
            use sys::cef_jsdialog_type_t as J;
            let Some(cb) = callback else { return 0 };
            let kind = match *dialog_type.as_ref() {
                J::JSDIALOGTYPE_CONFIRM => DialogKind::Confirm,
                J::JSDIALOGTYPE_PROMPT => DialogKind::Prompt,
                _ => DialogKind::Alert,
            };
            let id = with(|s| {
                s.next_dialog += 1;
                s.dialogs.insert(s.next_dialog, cb.clone());
                s.next_dialog
            });
            let text = |s: Option<&CefString>| s.map(|s| s.to_string()).unwrap_or_default();
            emit(Event::Dialog {
                tab: self.tab,
                dialog: Dialog {
                    id,
                    kind,
                    origin: text(origin_url),
                    message: text(message_text),
                    default_text: text(default_prompt_text),
                },
            });
            1
        }

        fn on_before_unload_dialog(
            &self,
            _browser: Option<&mut Browser>,
            _message_text: Option<&CefString>,
            _is_reload: ::std::os::raw::c_int,
            callback: Option<&mut JsdialogCallback>,
        ) -> ::std::os::raw::c_int {
            // leaving a page is the user's call, already made
            if let Some(cb) = callback {
                cb.cont(1, None);
            }
            1
        }

        fn on_reset_dialog_state(&self, _browser: Option<&mut Browser>) {
            with(|s| s.dialogs.clear());
        }
    }
}

wrap_download_handler! {
    struct IrisDownloads;
    impl DownloadHandler {
        fn on_before_download(
            &self,
            _browser: Option<&mut Browser>,
            _download_item: Option<&mut DownloadItem>,
            suggested_name: Option<&CefString>,
            callback: Option<&mut BeforeDownloadCallback>,
        ) -> ::std::os::raw::c_int {
            let (Some(g), Some(cb)) = (GLOBALS.get(), callback) else { return 0 };
            let name = suggested_name.map(|s| s.to_string()).unwrap_or_default();
            let name = std::path::Path::new(&name).file_name().map_or_else(|| "download".into(), |n| n.to_string_lossy().into_owned());
            let _ = std::fs::create_dir_all(&g.downloads);
            let path = unique(&g.downloads, &name);
            cb.cont(Some(&CefString::from(path.to_string_lossy().as_ref())), 0);
            emit(Event::Download { name, path, done: false });
            1
        }

        fn on_download_updated(&self, _browser: Option<&mut Browser>, download_item: Option<&mut DownloadItem>, _callback: Option<&mut DownloadItemCallback>) {
            let Some(item) = download_item else { return };
            if item.is_complete() != 0 {
                let path = PathBuf::from(CefString::from(&item.full_path()).to_string());
                let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                emit(Event::Download { name, path, done: true });
            }
        }
    }
}

/// `name`, or `name (2)`, ... : a download never overwrites a file
fn unique(dir: &std::path::Path, name: &str) -> PathBuf {
    let first = dir.join(name);
    if !first.exists() {
        return first;
    }
    let (stem, ext) = match name.rsplit_once('.') {
        Some((s, e)) if !s.is_empty() => (s.to_owned(), format!(".{e}")),
        _ => (name.to_owned(), String::new()),
    };
    (2..10_000).map(|i| dir.join(format!("{stem} ({i}){ext}"))).find(|p| !p.exists()).unwrap_or(first)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn downloads_never_overwrite() {
        let dir = std::env::temp_dir().join(format!("iris-dl-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(unique(&dir, "a.tar.gz"), dir.join("a.tar.gz"));
        std::fs::write(dir.join("a.tar.gz"), b"x").unwrap();
        assert_eq!(unique(&dir, "a.tar.gz"), dir.join("a.tar (2).gz"));
        std::fs::write(dir.join("README"), b"x").unwrap();
        assert_eq!(unique(&dir, "README"), dir.join("README (2)"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn cursors_round_trip() {
        for (i, c) in Cursor::ALL.iter().enumerate() {
            assert_eq!(Cursor::from_u8(i as u8), *c);
        }
    }
}
