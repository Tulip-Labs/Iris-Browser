//! Iris: a calm, light browser on Chromium (CEF, off-screen) with an iced
//! interface. `#tags` instead of bookmark folders; `@containers` instead of
//! private windows.

mod engine;
mod gpu;
mod keys;
mod paths;
mod query;
mod settings;
mod shields;
mod store;
mod ui;

use std::process::ExitCode;
use std::sync::Mutex;

#[derive(Debug, thiserror::Error)]
enum Error {
    #[error("{0}")]
    Paths(#[from] paths::PathsError),
    #[error("{0}")]
    Store(#[from] store::StoreError),
    #[error("{0}")]
    Engine(#[from] engine::StartError),
    #[error("the window: {0}")]
    Ui(#[from] iced::Error),
}

fn downloads() -> std::path::PathBuf {
    std::env::var_os("XDG_DOWNLOAD_DIR")
        .map(std::path::PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| std::path::PathBuf::from(h).join("Downloads")))
        .unwrap_or_else(std::env::temp_dir)
}

/// addresses given on the command line, not CEF's own switches
fn urls() -> Vec<String> {
    std::env::args().skip(1).filter(|a| !a.starts_with('-')).collect()
}

fn run(args: &cef::args::Args) -> Result<(), Error> {
    let paths = paths::Paths::from_env()?;
    let config = settings::Config::new(&paths.config);
    let settings = config.settings();
    let containers = config.containers();
    let store = store::Store::open(&paths.store())?;
    let shields = shields::Shields::new(store.shields_off()?, settings.shields);
    shields.start(paths.shields());

    let engine = engine::start(
        args,
        engine::Start {
            root: paths.data.clone(),
            default_profile: paths.container("default"),
            downloads: downloads(),
            shields: shields.clone(),
        },
    )?;

    let private = std::env::args().any(|a| a == "--private");
    let boot = Mutex::new(Some(ui::Boot { engine, paths, config, settings, containers, store, shields, open: urls(), private }));
    let result = iced::application(
        move || {
            let boot = boot.lock().unwrap_or_else(|p| p.into_inner()).take();
            ui::Iris::new(boot.expect("iced boots once"))
        },
        ui::Iris::update,
        ui::Iris::view,
    )
    .title(ui::Iris::title)
    .subscription(ui::Iris::subscription)
    .theme(|_: &ui::Iris| iced::Theme::Light)
    .font(include_bytes!("../assets/SpaceGrotesk-Regular.ttf").as_slice())
    .font(include_bytes!("../assets/SpaceGrotesk-SemiBold.ttf").as_slice())
    .default_font(ui::style::FONT)
    .window(iced::window::Settings {
        size: iced::Size::new(1280.0, 820.0),
        min_size: Some(iced::Size::new(640.0, 420.0)),
        platform_specific: iced::window::settings::PlatformSpecific {
            application_id: "io.github.tulip_labs.Iris".into(),
            ..Default::default()
        },
        ..Default::default()
    })
    .run();

    engine::shutdown();
    result.map_err(Error::from)
}

fn main() -> ExitCode {
    // CEF's helper processes (renderer, GPU, utility) are this same program:
    // they must branch off before anything else starts
    let args = cef::args::Args::new();
    if let Some(code) = engine::subprocess(&args) {
        return ExitCode::from(u8::try_from(code).unwrap_or(1));
    }
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("iris: {e}");
            ExitCode::FAILURE
        }
    }
}
