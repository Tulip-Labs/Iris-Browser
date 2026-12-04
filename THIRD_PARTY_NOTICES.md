# Third-party notices

Iris bundles or uses the following. Each keeps its own license.

| Component | Used for | License |
|---|---|---|
| GLib and libsoup (The GNOME Project); HarfBuzz; fontconfig; libwayland; xkbcommon | Networking for updates, text shaping and font lookup, the window; from the runtime | LGPL 2.1 or later (GLib, libsoup), MIT (the others) |
| Chromium Embedded Framework (CEF) and Chromium (The Chromium Authors) | The web engine on Linux; the CEF binary distribution, with libcef.so | BSD 3-Clause (with the licenses of the components Chromium bundles) |
| ext-background-effect-v1 protocol code (wayland-scanner output) | Asking the compositor for blur | MIT |
| Ad and tracker domain list, Linux (`linux/src/shield-domains.txt.gz`, made by `nim r linux/build.nim shield`) | Iris Shields | From hagezi/dns-blocklists Pro mini (GPL-3.0), StevenBlack/hosts (MIT) and the whole-domain rules of EasyList, EasyPrivacy and uBlock Origin's filters (GPL-3.0 / CC BY-SA 3.0) |
| Filter lists fetched at run time (EasyList, EasyPrivacy, EasyList Cookie, Fanboy's annoyance lists, uBlock Origin's filters) | Iris Shields | GPL-3.0 / CC BY-SA 3.0, from uBlock Origin's mirrors |
| adblock-rust (Brave Software), with its Rust crates (`core/Cargo.lock`) | Ad blocking engine and the Iris (Chromium) for Linux | MPL-2.0 (adblock-rust, whose source is at github.com/brave/adblock-rust), MIT or Apache License 2.0 (the others) |
| Moonshine Voice (Moonshine AI, github.com/moonshine-ai/moonshine), its Moonshine tiny streaming model, and ONNX Runtime (Microsoft) | Optional voice: speech to text. Not bundled: fetched by you with `tools/voice_models.nim` and loaded at run time | MIT (Moonshine Voice, its English models; ONNX Runtime) |
| Kokoro 82M (hexgrad) in Moonshine's ONNX form, its voices, and the pronunciation data that goes with it | Optional voice: text to speech. Not bundled: fetched by you with `tools/voice_models.nim` | Apache License 2.0 (Kokoro); the English pronunciation lexicon is derived from the CMU Pronouncing Dictionary (BSD-style) |
| SQLite (D. Richard Hipp and contributors, compiled in by the `rusqlite` crate with `bundled`) and rusqlite | Chat store, Iris (Chromium) for Linux | SQLite is in the public domain; rusqlite is MIT |

The browser itself and the Iris icon are Iris's own.

## Fonts (built into Iris)

- Inter, copyright The Inter Project Authors (https://github.com/rsms/inter), SIL Open Font License 1.1 (`linux/resources/fonts/OFL-Inter.txt`).
- DejaVu Sans Mono, Bitstream Vera and DejaVu fonts licence, free to use and embed (`linux/resources/fonts/LICENSE-DejaVu.txt`); it draws the interface.
- The app icon (`linux/resources/icons/hicolor/scalable/apps/io.github.tulip_labs.Iris.svg`, her eye drawn in characters) and the ASCII portraits (`linux/resources/ascii-*.txt`) are made from artwork supplied by the project owner for Iris. The icon's characters are outlines of DejaVu Sans Mono, in the file as vector paths.
- The website's portrait animation uses p5.js 1.11.2 (LGPL-2.1, https://p5js.org), loaded from jsDelivr and pinned by its hash; the site does not host a copy.
