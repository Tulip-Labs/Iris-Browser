# Third-party notices

Iris bundles or uses the following. Each keeps its own license.

| Component | Used for | License |
|---|---|---|
| Chromium Embedded Framework 158 (chromiumembedded/cef) and Chromium 158, built with the proprietary codecs by anomalyco/cef-builds | The web engine | BSD-3-Clause (CEF, Chromium) and the licenses of Chromium's components, listed in `CREDITS.html` beside `libcef.so` |
| FFmpeg, as Chromium builds it (`ffmpeg_branding=Chrome`) | H.264, AAC and HEVC | LGPL-2.1-or-later; its source is Chromium's, at the version the archive's name gives |
| cef (tauri-apps/cef-rs) and cef-dll-sys | Rust bindings for CEF | Apache-2.0 or MIT |
| iced (iced-rs), with wgpu, winit, cosmic-text, resvg and their crates (`browser/Cargo.lock`) | The interface | MIT (iced), MIT or Apache-2.0 (the others) |
| adblock-rust (Brave Software) | Shields | MPL-2.0 (source at github.com/brave/adblock-rust) |
| SQLite (compiled in by `rusqlite` with `bundled`) and rusqlite | The store | SQLite is in the public domain; rusqlite is MIT |
| ureq, rustls, serde, toml, url, tokio, thiserror, bytemuck | Fetching the lists, settings files, plumbing | MIT or Apache-2.0 (rustls also ISC) |
| Filter lists fetched at run time: uBlock Origin's filters, privacy, badware, quick-fixes, unbreak; EasyList, EasyPrivacy | Shields | GPL-3.0 / CC BY-SA 3.0 |

H.264, AAC and HEVC are covered by patents in many countries. Whoever distributes Iris with
these codecs answers for the patent licences that apply.

The Iris interface and the Iris icon are Iris's own.

## Fonts (built into Iris)

- Space Grotesk, copyright The Space Grotesk Project Authors (https://github.com/floriankarsten/space-grotesk), SIL Open Font License 1.1 (`browser/assets/OFL-SpaceGrotesk.txt`). Regular and SemiBold instances of the variable font draw the interface and the website.

## Build tools (nothing of them is in the app)

Rust, CMake and Ninja (for CEF's C++ wrapper), Nix; Nim for the website and the repository's checks.
