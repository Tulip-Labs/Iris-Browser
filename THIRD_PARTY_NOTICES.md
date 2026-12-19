# Third-party notices

Iris bundles or uses the following. Each keeps its own license.

| Component | Used for | License |
|---|---|---|
| Falkon (KDE, https://invent.kde.org/network/falkon), its library (`falkon/lib`) with Iris's changes | iris-engine: the page engine, its network layer, AdBlock, passwords and form filling, downloads | GPL-3.0-or-later (each file keeps its own header; Iris's changes are marked by `MainApplication::setEngineMode`, `EngineHooks` and `falkon/iris/`) |
| Qt 6 and Qt WebEngine (The Qt Company), which includes Chromium; from io.qt.qtwebengine.BaseApp in the Flatpak | The web engine | LGPL-3.0 (Qt), BSD and the licenses of Chromium's components (Qt WebEngine) |
| sway (Drew DeVault and contributors) and wlroots, built from source in the Flatpak | The private compositor the engine draws into | MIT |
| json-c, libinput (Red Hat and contributors) and mtdev (Henrik Rydberg), built in the Flatpak | sway's dependencies; Iris opens no real input device through them | MIT |
| GLib, HarfBuzz, fontconfig, libwayland, xkbcommon; from the runtime | Iris's main loop, text shaping and font lookup, the window | LGPL 2.1 or later (GLib), MIT (the others) |
| adblock-rust (Brave Software), with its Rust crates (`core/Cargo.lock`) | Shields (Brave's engine), in iris-engine | MPL-2.0 (adblock-rust, source at github.com/brave/adblock-rust), MIT or Apache License 2.0 (the others) |
| SQLite (compiled in by the `rusqlite` crate with `bundled`) and rusqlite | Iris's store | SQLite is in the public domain; rusqlite is MIT |
| Filter lists fetched at run time: uBlock Origin's filters, privacy, badware, quick-fixes, unbreak, annoyances (Aggressive); EasyList, EasyPrivacy, Fanboy's Annoyance List (Falkon's AdBlock) | Shields | GPL-3.0 / CC BY-SA 3.0 |
| ext-background-effect-v1 and wlr-screencopy-unstable-v1 protocol code | Blur behind the window; capture from an older sway | MIT |

The Iris interface and the Iris icon are Iris's own.

## Fonts (built into Iris)

- Space Grotesk, copyright The Space Grotesk Project Authors (https://github.com/floriankarsten/space-grotesk), SIL Open Font License 1.1 (`linux/resources/fonts/OFL-SpaceGrotesk.txt`). It draws the interface and the website.
- Inter, copyright The Inter Project Authors (https://github.com/rsms/inter), SIL Open Font License 1.1 (`linux/resources/fonts/OFL-Inter.txt`), for the characters Space Grotesk does not have.

## Build tools (nothing of them is in the app)

Odin, Nim, Rust, CMake and extra-cmake-modules (KDE, BSD-3-Clause), and Babashka (Clojure, EPL-1.0) for the design tokens.
