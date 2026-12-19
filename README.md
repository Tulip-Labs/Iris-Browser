<p align="center">
  <img src="linux/resources/icons/hicolor/scalable/apps/io.github.tulip_labs.Iris.svg" width="112" alt="Iris">
</p>

<h1 align="center">Iris</h1>

<p align="center">
  <b>A quiet browser. Falkon underneath.</b><br>
  Light and monochrome, with containers, two ad blockers and split view.<br>
  Linux and Wayland. Odin, Rust, Nim and Falkon's engine.
</p>

<p align="center">
  <img alt="Falkon engine" src="https://img.shields.io/badge/engine-Falkon%20%2F%20Qt%20WebEngine-7c3aed?style=flat-square">
  <img alt="Odin" src="https://img.shields.io/badge/Odin-dev--2026--11-3f3f46?style=flat-square">
  <img alt="Wayland" src="https://img.shields.io/badge/Wayland-native-3f3f46?style=flat-square">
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
  <img src="site/assets/screens/split.png" width="880" alt="Iris with two pages side by side, one in the Work container">
</p>

## What it is

Iris is used like Falkon: tabs, an address bar, back and forward. Its pages run in **iris-engine**, a fork of KDE's Falkon kept as an engine only (Qt WebEngine, Chromium); its interface is its own, drawn in Odin.

- **Containers.** Personal, Work, Social and School to start with, as in Brave. Each keeps its own cookies, storage and sign-ins, and shows its colour on the tab and in the address bar. Make your own, move a tab to another, open a link in one.
- **Temporary containers.** A fresh container in one click (<kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>E</kbd>). It goes, with everything it kept, when its last tab closes.
- **Private is a container.** There are no private windows: a private tab (<kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>P</kbd>) sits among the others and keeps nothing on disk, not even history.
- **Shields, two engines.** Falkon's AdBlock (EasyList, EasyPrivacy) and Brave's adblock-rust (uBlock Origin's lists) block together. The shield in the address bar counts what each blocked and turns them off for the sites you choose; Standard, Aggressive or Off for the rest.
- **Split view.** Two tabs side by side, from different containers too (<kbd>Ctrl</kbd> <kbd>\\</kbd>). Drag the line between them.
- **Tabs on top or at the side.**
- **Searches in Google's AI Mode** by default; Google, DuckDuckGo, Brave Search or Startpage in the menu.
- **The look.** Monochrome and light, frosted menus, mica where the desktop blurs behind windows, small animations in one accent: purple, or blue, teal, green, amber, rose or graphite. Space Grotesk.

<p align="center">
  <img src="site/assets/screens/containers.png" width="430" alt="The new-tab menu: containers, a temporary container, a private tab">
  <img src="site/assets/screens/shields.png" width="430" alt="Shields: what was blocked on this page, by which engine">
</p>
<p align="center">
  <img src="site/assets/screens/side.png" width="430" alt="Tabs at the side">
  <img src="site/assets/screens/settings.png" width="430" alt="The menu: accent, tabs, search engine, containers">
</p>

No account, no telemetry. Iris asks GitHub for its newest release once after it starts; that is all it sends on its own. See [PRIVACY.md](PRIVACY.md).

## Install

Download `Iris-Cef-x86_64.flatpak` from the newest release on the [releases](https://github.com/Tulip-Labs/Iris-Browser/releases) page:

    flatpak install --user Iris-Cef-x86_64.flatpak
    flatpak run io.github.tulip_labs.Iris.Cef

It needs a Wayland session and the KDE 6.10 runtime with the Qt WebEngine BaseApp (Flathub installs them). Chromium's sandbox stays on inside the Flatpak: the BaseApp starts its render processes as sandboxed Flatpak subprocesses, so no zypak is needed. On niri and other compositors with background blur, the window is translucent.

The file name, the app id and the `cef-v` release tags keep their first names so that copies already installed find their updates.

## Keys

| | |
|---|---|
| New tab, reopen closed | <kbd>Ctrl</kbd> <kbd>T</kbd>, <kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>T</kbd> |
| Private tab, temporary container | <kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>P</kbd>, <kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>E</kbd> |
| Close tab | <kbd>Ctrl</kbd> <kbd>W</kbd> |
| Address bar, find | <kbd>Ctrl</kbd> <kbd>L</kbd>, <kbd>Ctrl</kbd> <kbd>F</kbd> |
| Split view | <kbd>Ctrl</kbd> <kbd>\\</kbd> |
| Back, forward | <kbd>Alt</kbd> <kbd>←</kbd> <kbd>→</kbd> |
| Next tab, tab 1 to 8 | <kbd>Ctrl</kbd> <kbd>Tab</kbd>, <kbd>Ctrl</kbd> <kbd>1</kbd>..<kbd>8</kbd> |
| Zoom | <kbd>Ctrl</kbd> <kbd>+</kbd> <kbd>-</kbd> <kbd>0</kbd> |

## Build

You need Odin (dev-2026-11 or newer), Nim 2, Rust, CMake and Ninja, extra-cmake-modules 6, Qt 6.4 or newer with WebEngine and Wayland, and the development files of Wayland, xkbcommon, EGL, GLES, HarfBuzz and fontconfig. At run time, sway.

    nim r linux/build.nim              # the core, the engine and the interface
    nim r linux/build.nim test         # the Odin and Rust tests
    nim r linux/build.nim check        # every C binding, and the core's ABI, against the real headers
    nim r linux/build.nim tokens       # design/tokens.edn into Odin and CSS (Babashka)
    IRIS_ENGINE_BIN=falkon/build/bin/iris-engine linux/iris

Or the Flatpak, as CI builds it:

    flatpak-builder --user --install --force-clean build packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml

## How it is made

```
 Iris (Odin)                                     iris-engine (C++, Falkon)
 ┌──────────────────────────────┐   one socket   ┌──────────────────────────────┐
 │ tabs, toolbar, menus, start  │ ◀── JSON ────▶ │ Falkon's library, no window  │
 │ page, dialogs; its own       │                │ of its own: profiles per     │
 │ Wayland client and renderer  │                │ container, AdBlock, Brave's  │
 │                              │   pixels       │ engine, downloads, passwords │
 │ shows the page area  ◀───────┼── private ─────┤ draws its pages into a       │
 │ sends keys and pointer ──────┼── sway ───────▶│ full-screen stage            │
 └──────────────┬───────────────┘                └──────────────┬───────────────┘
                └──────────── Rust core (adblock-rust, the store) ┘
```

| Folder | Language | What |
|---|---|---|
| `linux/` | Odin | the interface: `src/ui*.odin` (drawing and input), `app.odin` (tabs, containers, split view), `engine.odin` (the engine, the private sway, the socket), `nested.odin` (the page's pixels and input), `render.odin` and `text.odin` (OpenGL ES, HarfBuzz) |
| `falkon/` | C++ | Falkon's library with Iris's changes (`lib/app/enginehooks.h`), and the host process in `falkon/iris/` ([its protocol](falkon/iris/protocol.md)) |
| `core/` | Rust | adblock-rust behind a flat C interface, and the store (containers, Shields, history in SQLite with FTS5) |
| `tools/`, `linux/build.nim`, `site/` | Nim | the build, the checks between the languages, the website |
| `design/` | Clojure | `tokens.edn`, every colour and size; `tokens.clj` writes `linux/src/tokens_gen.odin` and `site/tokens.css` |
| `packaging/` | | the Flatpak manifest, desktop file, metainfo, release notes |

## License

GPL 3.0. See [LICENSE](LICENSE), [NOTICE](NOTICE), [PRIVACY.md](PRIVACY.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Falkon is GPL-3.0-or-later; Space Grotesk and Inter are OFL 1.1.
