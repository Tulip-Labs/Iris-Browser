# Third-party notices

Iris bundles or uses the following. Each keeps its own license.

| Component | Used for | License |
|---|---|---|
| GLib and libsoup (The GNOME Project); HarfBuzz; fontconfig; libwayland; xkbcommon | Networking for updates, text shaping and font lookup, the window; from the runtime | LGPL 2.1 or later (GLib, libsoup), MIT (the others) |
| Firefox (Mozilla), the official release build, unmodified, from ftp.mozilla.org (version pinned in `packaging/firefox.lock`) | The web engine, in the Flatpak; Zen (Zen Browser, MPL-2.0, a Firefox fork) works in its place when `IRIS_GECKO_BIN` points at it, but is not shipped | MPL-2.0 (with the licenses of the components Firefox bundles; source at hg.mozilla.org / github.com/mozilla-firefox/firefox). Mozilla's trademark policy covers the name and logo. |
| sway (Drew DeVault and contributors) and wlroots, built from source in the Flatpak | The private compositor Firefox draws into | MIT |
| json-c | A dependency of sway's IPC, built in the Flatpak | MIT |
| libinput (Red Hat and contributors) and mtdev (Henrik Rydberg), built in the Flatpak | Headers that sway needs; Iris opens no real input device through them | MIT |
| ext-background-effect-v1 protocol code (wayland-scanner output) | Asking the compositor for blur | MIT |
| Ad and tracker domain list, Linux (`linux/src/shield-domains.txt.gz`, made by `nim r linux/build.nim shield`) | Iris Shields | From hagezi/dns-blocklists Pro mini (GPL-3.0), StevenBlack/hosts (MIT) and the whole-domain rules of EasyList, EasyPrivacy and uBlock Origin's filters (GPL-3.0 / CC BY-SA 3.0) |
| uBlock Origin Lite (Raymond Hill), the official `uBOLite_<version>.chromium.mv3.zip` release, fetched by Iris on first run from github.com/uBlockOrigin/uBOL-home/releases and kept current; not part of Iris and not redistributed with it | Ad and tracker blocking in Chromium, an extension Iris loads (one switch in the Extensions panel turns it off) | GPL-3.0 (source at github.com/uBlockOrigin/uBOL-home and github.com/gorhill/uBlock). Iris does not link it or copy its code. |
| Filter lists fetched at run time (EasyList, EasyPrivacy, EasyList Cookie, Fanboy's annoyance lists, uBlock Origin's filters) | Iris Shields | GPL-3.0 / CC BY-SA 3.0, from uBlock Origin's mirrors |
| adblock-rust (Brave Software), with its Rust crates (`core/Cargo.lock`) | Ad blocking engine and the chat store, Iris for Linux | MPL-2.0 (adblock-rust, whose source is at github.com/brave/adblock-rust), MIT or Apache License 2.0 (the others) |
| Moonshine Voice (Moonshine AI, github.com/moonshine-ai/moonshine), its Moonshine tiny streaming model, and ONNX Runtime (Microsoft) | Optional voice: speech to text. Not bundled: fetched by you with `tools/voice_models.nim` and loaded at run time | MIT (Moonshine Voice, its English models; ONNX Runtime) |
| Kokoro 82M (hexgrad) in Moonshine's ONNX form, its voices, and the pronunciation data that goes with it | Optional voice: text to speech. Not bundled: fetched by you with `tools/voice_models.nim` | Apache License 2.0 (Kokoro); the English pronunciation lexicon is derived from the CMU Pronouncing Dictionary (BSD-style) |
| SQLite (D. Richard Hipp and contributors, compiled in by the `rusqlite` crate with `bundled`) and rusqlite | Chat store, Iris for Linux | SQLite is in the public domain; rusqlite is MIT |

The Iris interface and the Iris icon are Iris's own.

## Fonts (built into Iris)

- Inter, copyright The Inter Project Authors (https://github.com/rsms/inter), SIL Open Font License 1.1 (`linux/resources/fonts/OFL-Inter.txt`).
- DejaVu Sans Mono, Bitstream Vera and DejaVu fonts licence, free to use and embed (`linux/resources/fonts/LICENSE-DejaVu.txt`); it draws the interface.
- The app icon (`linux/resources/icons/hicolor/scalable/apps/io.github.tulip_labs.Iris.svg`, her eye drawn in characters) and the ASCII portraits (`linux/resources/ascii-*.txt`) are made from artwork supplied by the project owner for Iris. The icon's characters are outlines of DejaVu Sans Mono, in the file as vector paths.
- The website's portrait animation uses p5.js 1.11.2 (LGPL-2.1, https://p5js.org), loaded from jsDelivr and pinned by its hash; the site does not host a copy.
