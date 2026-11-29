<p align="center">
  <img src="linux/resources/icons/hicolor/256x256/apps/io.github.tulip_labs.Iris.png" width="128" alt="Iris: her eye, in characters">
</p>

<h1 align="center">Iris</h1>

<p align="center"><i>ΙΡΙΣ ΑΓΓΕΛΟΣ: Iris, the messenger of the gods, who carries words between worlds.</i></p>

<p align="center">
  <b>A browser you talk to.</b><br>
  Type an address, a command, or what you want to find, and Iris carries it to the web.<br>
  Linux. Odin, Wayland and Chromium (CEF). No GTK, no X11. Drawn in characters.
</p>

<p align="center">
  <img alt="Odin" src="https://img.shields.io/badge/Odin-dev--2026--11-3882D2?style=flat-square">
  <img alt="Chromium (CEF)" src="https://img.shields.io/badge/Chromium_(CEF)-156-2B8DD6?style=flat-square">
  <img alt="Wayland" src="https://img.shields.io/badge/Wayland-native-FFBC00?style=flat-square&logo=wayland&logoColor=black">
  <img alt="License: GPL 3.0" src="https://img.shields.io/badge/license-GPL%203.0-6B7280?style=flat-square">
</p>

<p align="center">
  <a href="https://tulip-labs.github.io/Iris-Browser/">Website</a> ·
  <a href="#what-it-is">What it is</a> ·
  <a href="#commands">Commands</a> ·
  <a href="#install">Install</a> ·
  <a href="#build">Build</a> ·
  <a href="#how-it-is-made">How it is made</a>
</p>

```
┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐
│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘
```

## What it is

Iris is one window and one conversation. A new tab opens a chat. What you type goes on the right; what Iris does comes back as a short chain of steps, and what it found as a card you open in a peek or in the tab. There is no tab strip and no address bar at the top: your spaces, tabs and chats are in a rail on the left, and a page has a thin header of its own.

- **A library, on your computer.** Your chats, the pages you visited and the pages you saved are kept in one local SQLite file, and one search finds all three. Nothing leaves your machine.
- **Spaces.** Worlds apart, in the colours of the palette: each has its own cookies, storage, cache and sign-ins. Private keeps nothing.
- **Shields built in.** Ads and trackers are blocked inside the engine (Brave's adblock-rust and uBlock Origin's lists), cookie banners are hidden, tracking parameters are stripped, http is tried over https first, and sites Iris does not trust open in an automatic sandbox.
- **In characters.** The whole interface is a grid of characters on a Swiss layout, in cream, crimson and gold by day and black, crimson and gold by night. Iris herself is drawn in characters on the empty chat and in the icon, from the artwork made for the project. It scales from a wide screen to a phone-sized window.
- **No account, no telemetry.** Once a day Iris asks GitHub for the newest release; that is all. See [PRIVACY.md](PRIVACY.md).

Also: Reader for articles, Peek (a floating view of a link), downloads, DRM video through a Widevine module you already have, and Mozilla add-ons that can be installed and listed but are not run yet ([docs/extensions.md](docs/extensions.md)).

## Commands

Type `/` for the list. Anything that is not a command is read as an address or a search.

| Type | Iris does |
|---|---|
| `/search words` | Searches the web |
| `/searchyoutube words` | Searches YouTube |
| `/open address` | Opens a website |
| `/find words` | Searches chats, history and bookmarks together (every word is a prefix) |
| `/history` | The latest pages you visited |
| `/bookmarks` | The pages you saved |
| `/bookmark` | Saves the page that is open, or removes it |
| `/agent sentence` | Splits a sentence into steps and runs them. A small local model for this is planned; today the steps come from plain rules |
| `/lab` | The moving portrait, drawn with p5.js |

## Install

Download `Iris-Cef-x86_64.flatpak` from the newest Chromium release on the [releases](https://github.com/Tulip-Labs/Iris-Browser/releases) page:

    flatpak install --user Iris-Cef-x86_64.flatpak
    flatpak run io.github.tulip_labs.Iris

It needs the GNOME 50 runtime and a Wayland session. On niri 26.04 and newer the blur behind the window comes on by itself.

## Build

You need Odin (dev-2026-11 or newer), a C compiler to link with (clang, or gcc through `ODIN_CLANG_PATH`), Rust (cargo, for Iris's core in `core/`), the development files of libsoup 3, HarfBuzz, fontconfig, Wayland, xkbcommon, EGL and GLES, and a CEF binary distribution.

    cd linux
    export CEF_DIR=/path/to/cef_binary
    ./build.sh check-types   # type-check, no libraries needed
    ./build.sh test          # the tests
    ./build.sh check         # every C binding against the real headers
    ./build.sh               # a quick build to work on
    ./build.sh release       # the optimised build, as the Flatpak ships it
    ./iris

Or the Flatpak, as CI builds it:

    flatpak-builder --user --install --force-clean build packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml

`iris --render-check frame.ppm` draws the interface off screen into image files, with no window, and checks that it answers clicks and keys. `iris --perf` prints frames per second and processor use every five seconds; `crash.log` in the data folder says how every run ended.

## How it is made

```
linux/                      Iris for Linux (Odin; no GTK, no X11)
  build.sh                  builds, tests and checks
  plat/, wl/                the window: its own Wayland client (xdg-shell, fractional scale,
                            cursor shapes, background blur), keys, EGL; the protocols as tables
  src/
    shell.odin              the interface as a grid of characters: rail, chat, page header
    chat.odin, command.odin the conversation and the commands it understands
    agent.odin              /agent: a sentence into steps
    library.odin            chats, history, bookmarks and search, through the Rust core
    tokens.odin, theme.odin the palettes (Sanguine and the others), light and night
    text.odin, raster.odin  fontconfig, HarfBuzz, DejaVu Sans Mono built in, one glyph atlas
    render.odin             the OpenGL ES renderer
    chrome.odin             panels, menus, dialogs; clicks and keys
    lab.odin                /lab: the p5.js portrait page, written out and opened
    cef_*.odin              Chromium through CEF's C API, windowless: processes, containers,
                            pixels as DMA-BUFs, Shields in the request handler, DRM
    shields.odin, rules.odin, shield_match.odin   the lists, turned into rules
    extensions.odin         Mozilla add-ons (install, list, remove)
    core_ffi.odin           bindings to the Rust core
  resources/                fonts, the icon in characters (PNG sizes and SVG), the portrait
                            as data, the lab page
  lab/                      p5.js sketch and the script that builds the lab page
  abi/, tools/              every foreign declaration checked against the C headers
core/                       the Rust core behind a flat C interface:
                            adblock-rust, the .xpi installer, and the store (SQLite + FTS5)
packaging/                  the Flatpak manifest, desktop file, metainfo, release notes
site/                       the website (the portrait there is p5.js too)
android/, shell/            other projects of the repository, built apart from Iris for Linux
```

## License

GPL 3.0. See [LICENSE](LICENSE), [NOTICE](NOTICE), [PRIVACY.md](PRIVACY.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). p5.js is LGPL 2.1; DejaVu Sans Mono and SQLite are free to embed.
