<p align="center">
  <img src="browser/assets/iris.svg" width="112" alt="Iris">
</p>

<h1 align="center">Iris</h1>

<p align="center">
  <b>A calm browser. <code>#tags</code> and <code>@containers</code>.</b><br>
  Light and airy, in Rust from end to end, on Chromium 158 with every codec.<br>
  NixOS first.
</p>

<p align="center">
  <img alt="CEF 158" src="https://img.shields.io/badge/CEF-158%20%2B%20codecs-7c3aed?style=flat-square">
  <img alt="Rust" src="https://img.shields.io/badge/Rust-iced%20%C2%B7%20cef-3f3f46?style=flat-square">
  <img alt="Nix flake" src="https://img.shields.io/badge/Nix-flake-3f3f46?style=flat-square">
  <img alt="License: GPL 3.0" src="https://img.shields.io/badge/license-GPL%203.0-3f3f46?style=flat-square">
</p>

<p align="center">
  <a href="https://tulip-labs.github.io/Iris-Browser/">Website</a> ·
  <a href="#what-it-is">What it is</a> ·
  <a href="#install">Install</a> ·
  <a href="#build">Build</a> ·
  <a href="#how-it-is-made">How it is made</a>
</p>

<p align="center">
  <img src="site/assets/screens/tableau.png" width="880" alt="The Tableau: spaces, tags and saved pages on a new tab">
</p>

## What it is

Tabs, a bar, back and forward. What Iris changes is how you keep things: in the bar, `#` means what a page is about and `@` means which session it lives in.

- **`@containers`.** Each keeps its own cookies, storage and sign-ins, in its own folder, and shows its colour on the tab and as a chip in the bar. `@personal`, `@work`, `@shopping` and `@dev` to start with; type `@anyname` and it is made.
- **`@private`, not private windows.** `@private` and `@anon:name` keep everything in memory. Their tabs sit among the others, drawn with a dashed line, and their cookies and storage go when the last one closes.
- **`#tags`, not bookmark folders.** <kbd>Ctrl</kbd> <kbd>D</kbd> saves a page with a few tags. `#rust #docs` in the bar finds it again; `@dev #rust` narrows it to a container.
- **The Tableau.** A new tab is a calm page of your spaces, your tags, pinned tags and what you saved last.
- **A smart bar.** While you read it shows the domain alone; click it and it opens into the full address, with suggestions from your tabs, saved pages, tags and history.
- **Shields.** Brave's adblock-rust with uBlock Origin's lists, EasyList and EasyPrivacy, before every request a page makes. Off for the sites you choose.
- **Split view**, **tabs on top or in a sidebar**, and **an accent of your choice**: purple, or any solid colour.
- **Every video plays.** CEF built from source with `proprietary_codecs=true` and `ffmpeg_branding=Chrome`: H.264, AAC and HEVC.
- **Lean Chromium.** No sync, no background networking, no component updates, no default apps.

<p align="center">
  <img src="site/assets/screens/bar.png" width="430" alt="The @ switcher in the bar">
  <img src="site/assets/screens/private.png" width="430" alt="A @private tab beside a @work tab">
</p>

## Install

```sh
nix run github:Tulip-Labs/Iris-Browser
```

In a NixOS configuration (flake):

```nix
inputs.iris.url = "github:Tulip-Labs/Iris-Browser";
# ...
environment.systemPackages = [ inputs.iris.packages.${pkgs.system}.default ];
```

The flake builds for `x86_64-linux` and `aarch64-linux`. Chromium's sandbox uses user namespaces, which NixOS allows by default.

## Keys

| | |
|---|---|
| New tab, new `@private` tab | <kbd>Ctrl</kbd> <kbd>T</kbd>, <kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>P</kbd> |
| Reopen closed tab, close tab | <kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>T</kbd>, <kbd>Ctrl</kbd> <kbd>W</kbd> |
| The bar | <kbd>Ctrl</kbd> <kbd>L</kbd>, <kbd>F6</kbd>, <kbd>Alt</kbd> <kbd>D</kbd> |
| Save with tags | <kbd>Ctrl</kbd> <kbd>D</kbd> |
| Find in page | <kbd>Ctrl</kbd> <kbd>F</kbd> |
| Split view | <kbd>Ctrl</kbd> <kbd>\\</kbd> |
| Next, previous tab; tab 1 to 8, last | <kbd>Ctrl</kbd> <kbd>Tab</kbd>; <kbd>Ctrl</kbd> <kbd>1</kbd> to <kbd>9</kbd> |
| Zoom | <kbd>Ctrl</kbd> <kbd>+</kbd> <kbd>-</kbd> <kbd>0</kbd>, or <kbd>Ctrl</kbd> and the wheel |
| Settings, full screen, developer tools | <kbd>Ctrl</kbd> <kbd>,</kbd>, <kbd>F11</kbd>, <kbd>F12</kbd> |

## Build

```sh
nix build                 # result/bin/iris
nix develop               # cargo, cmake, ninja; CEF_PATH points at CEF with the codecs
cd browser
cargo run -- https://example.com
cargo test
```

Without Nix: put CEF 158 from [anomalyco/cef-builds](https://github.com/anomalyco/cef-builds/releases) in a folder laid out as the `cef` crate expects (what `.github/workflows/browser.yml` does in its "CEF with the codecs" step), set `CEF_PATH` to it, and `cargo build --release`. `libcef.so` and its resources are copied next to the binary, which finds them through its `$ORIGIN` rpath.

## How it is made

```
 iris (one process for the interface, Rust)          CEF 158 (Chromium)
 ┌────────────────────────────────────────────┐      ┌──────────────────────────┐
 │ iced on wgpu: tabs, the bar, the Tableau,   │ Cmd  │ its own UI thread         │
 │ menus, dialogs                              │ ───▶ │ (multi-threaded loop)     │
 │                                             │      │ one RequestContext per    │
 │ each page: a wgpu texture drawn in a        │ ◀─── │ @container; in memory for │
 │ shader widget, with rounded corners         │ Event│ @private                  │
 │                       ▲                     │      │                           │
 │                       └── on_paint writes only the rectangles that changed,   │
 │                           straight from CEF's buffer to the GPU queue          │
 └────────────────────────────────────────────┘      └──────────────────────────┘
  SQLite: saved pages, #tags, history     adblock-rust on CEF's IO thread: Shields
```

| File | What |
|---|---|
| `browser/src/main.rs` | CEF's helper processes branch off first; then the store, Shields, the engine, the window |
| `browser/src/engine.rs` | CEF: the app and its flags, the per-tab handlers, the `RequestContext` of each container and when a private one is dropped |
| `browser/src/gpu.rs`, `page.wgsl` | frames from CEF into wgpu textures; the shader that draws a page |
| `browser/src/ui/` | the interface: `mod.rs` (state and updates), `view.rs` (layout), `page.rs` (mouse into CEF), `style.rs` (the look) |
| `browser/src/query.rs` | what the bar understands: `#tags`, `@containers`, addresses and searches |
| `browser/src/store.rs` | saved pages and their tags, history (FTS5), Shields per site |
| `browser/src/shields.rs` | adblock-rust and its lists |
| `browser/src/keys.rs` | keys into Chromium's key codes |
| `flake.nix` | CEF with the codecs, patched for NixOS; the browser; a development shell; an FHS environment |

The rest of this repository holds Iris Shell (`shell/`), Iris Terminal (`terminal/`), the automation engine (`engine/`) and the website (`site/`).

## License

GPL 3.0. See [LICENSE](LICENSE), [NOTICE](NOTICE), [PRIVACY.md](PRIVACY.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). H.264, AAC and HEVC are covered by patents in many countries; whoever distributes a build with them answers for the licences that apply.
