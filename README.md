<p align="center">
  <img src="linux/resources/icons/hicolor/scalable/apps/io.github.tulip_labs.Iris.svg" width="128" alt="Iris: her eye, in characters">
</p>

<h1 align="center">Iris</h1>

<p align="center"><i>ΙΡΙΣ ΑΓΓΕΛΟΣ: Iris, the messenger of the gods, who carries words between worlds.</i></p>

<p align="center">
  <b>A browser you talk to.</b><br>
  Say what you want, and Iris carries it to the web.<br>
  Linux. Odin, Wayland and Chromium. No GTK, no X11. Drawn in characters.
</p>

<p align="center">
  <img alt="Odin" src="https://img.shields.io/badge/Odin-dev--2026--11-3882D2?style=flat-square">
  <img alt="Chromium" src="https://img.shields.io/badge/Chromium-fetched%20at%20first%20start-4285F4?style=flat-square">
  <img alt="Wayland" src="https://img.shields.io/badge/Wayland-native-FFBC00?style=flat-square&logo=wayland&logoColor=black">
  <img alt="License: GPL 3.0" src="https://img.shields.io/badge/license-GPL%203.0-6B7280?style=flat-square">
</p>

<p align="center">
  <a href="https://tulip-labs.github.io/Iris-Browser/">Website</a> ·
  <a href="#what-it-is">What it is</a> ·
  <a href="#how-a-sentence-becomes-things-done">The harness</a> ·
  <a href="#install">Install</a> ·
  <a href="#build">Build</a> ·
  <a href="#how-it-is-made">How it is made</a>
</p>

```
┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐┌──┐
│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘│ ┌┘
```

## What it is

Iris is one window and one conversation. Your spaces sit in a strip above the input; open one and its tabs and chats drop down as a list. Type below what you want, and Iris answers with a short chain of steps. There is no tab strip and no address bar. When a page is in front, your tabs are a list at its left (a Zen-style sidebar: pinned first, one row per tab); it folds to a strip in a narrow window. Beside the input are four buttons: the mic and the speaker (voice, off until you use it), the palette and the downloads.

- **Spaces are dropdowns.** Each space holds its tabs and its chats, with no limit on how many spaces you make. Each has its own cookies, storage, cache and sign-ins. Private keeps nothing.
- **Tabs stay until you finish them.** A tab you leave is not closed, and every tab stays awake (resting tabs is not done yet).
- **Models do the work, not slash commands.** What you type is turned into calls of a small tool table (open a page, search, resume or finish a tab, make or switch a space, recall, show downloads, change the palette). See [How a sentence becomes things done](#how-a-sentence-becomes-things-done).
- **A library on your computer.** Chats are kept in one local SQLite file and searched with FTS5. Nothing leaves your machine.
- **Shields built in.** Ads and trackers are blocked (Brave's adblock-rust and uBlock Origin's lists, applied to the page engine), cookie banners are hidden, tracking parameters are stripped and http is tried over https first.
- **In characters.** The whole interface is a grid of characters on a Swiss layout, in cream, crimson and gold by day and black, crimson and gold by night. Her eye, in few characters, is the icon. It scales from a wide screen to a phone-sized window.
- **No account, no telemetry.** Once a day Iris asks GitHub for the newest release; that is all. See [PRIVACY.md](PRIVACY.md).

Also: Reader for articles and downloads.

## How a sentence becomes things done

```
 sentence
    |
 RECALL   chats and open tabs that bear on it, by topic and by date (BM25; embeddings when installed)
    |
 PLAN     FunctionGemma, a 270M model run through llama.cpp, if its file is installed;
    |     otherwise plain rules
 CHECK    the plan runs on a copy of the world: calls must be well formed, name things that
    |     exist, and agree with the calls before them (the ontology and its rules)
 REPAIR   a plan that fails is not run; the planner is told which rule said no, and tries again
    |
  run     what reaches the browser has passed the same rules, whoever wrote it
```

Dates are first class: "yesterday", "last week" and "in March" become a span that RECALL filters on. The whole path is plain data and runs, and is tested, with no window.

What is not done yet: the FunctionGemma weights are not shipped (put the `.gguf` in `models/` in the data folder, or set `IRIS_MODEL`), so without them the rules plan. Measured on 36 sentences (`.github/workflows/fgemma.yml`), the untuned 270M model gets the first call right 21 times and the rules 27; the check and the rules behind it catch most of the rest, not all. Embeddings (potion-base-8M, put its folder in `models/` in the data folder) are written and tested against the reference library, but not shipped; without the files recall is BM25 only. Voice (Moonshine in, Kokoro out) is written and tested, off until you use it, and its models are not shipped (see Voice).

## Voice

Optional, local, and off until you use it. Hold the mic beside the input and speak; let go, and what Moonshine (tiny, streaming, English) heard goes into the input, for you to read and send (it never runs by itself). A quick tap keeps it listening until the next tap; Esc drops it. The speaker button reads Iris's reply aloud with Kokoro (82M, the voice af_heart) while it is on; Esc stops a reply.

Nothing is shipped or fetched by Iris. Without the models, the buttons only say how to install them; with them, the mic and speakers are opened through the sound server's `libpulse-simple` (PulseAudio or PipeWire; the Flatpak's `--socket=pulseaudio` is all it needs), and both models run on your computer through Moonshine Voice's library, loaded with `dlopen` the first time you press a button. Nothing about it touches the network.

    nim r tools/voice_models.nim      # about 180 MB, into models/voice in the data folder (needs curl and tar)

What is true: CI (`.github/workflows/voice.yml`) downloads the models, hears a real recording and a sentence Kokoro says, checks the speech is sound and of a sensible length, plays it through a PulseAudio null sink and hears it come back through the sink's monitor, and does the same with the network cut off. What is not: nobody has yet spoken into a real microphone or heard the speakers answer; accents, noise and latency on real hardware are untested. Voice is English only.

## Install

Download `Iris-Cef-x86_64.flatpak` from the newest release on the [releases](https://github.com/Tulip-Labs/Iris-Browser/releases) page:

    flatpak install --user Iris-Cef-x86_64.flatpak
    flatpak run io.github.tulip_labs.Iris.Cef

The file name, the app id and the `cef-v` release tags keep the name of the first engine so that copies already installed find their updates; they will change only when the owner decides. The Flatpak carries a private copy of sway and Iris, and **not** the web engine: it needs the GNOME 50 runtime and a Wayland session.

**Desktops.** Iris works on any Wayland desktop (KDE Plasma, GNOME, niri, sway); X11 sessions are not supported. It uses the desktop only through Wayland and the freedesktop portals (file chooser, appearance, open with). On niri 26.04 and newer the blur behind the window comes on by itself. Iris Shell and Iris Terminal (below) are separate, optional programs for niri; Iris for Linux does not need them.

**The engine is Chromium, downloaded when you first start Iris.** Iris fetches the latest Stable of [Chrome for Testing](https://googlechromelabs.github.io/chrome-for-testing/) (about 150 MB, needs network once), unpacks it into its own data folder, tries it with `--version`, and runs it from there, apart from everything else. About once a day it checks whether a newer Stable is out, downloads it in the background and switches at the next start, never under a running browser; the previous version is kept to go back to and older ones are deleted. Iris never redistributes Chromium: nothing of it is in the Flatpak, the releases or this repository. Chrome for Testing publishes no checksums or signatures, so what protects the download is HTTPS to `storage.googleapis.com`, and no more than that is claimed. `iris --chromium-fetch`, `--chromium-update` and `--chromium-status` do the first start, the manual check and a listing from a terminal; `IRIS_CHROMIUM_BIN=/path/to/chrome` uses a Chromium of your own and downloads nothing.

Iris runs Chromium as a hidden Wayland client of a private compositor (a headless sway that Iris starts and ends with itself), shows what that draws inside its own window, sends it your keys and mouse, and drives it over the DevTools protocol on a pipe (`--remote-debugging-pipe`). Without the Flatpak, Iris needs `sway` on the path and fetches Chromium itself.

## Build

You need Odin (dev-2026-11 or newer), a C compiler to link with (clang, or gcc through `ODIN_CLANG_PATH`), Rust (cargo, for Iris's core in `core/`), the development files of libsoup 3, HarfBuzz, fontconfig, Wayland, xkbcommon, EGL and GLES, and sway to run it against (Iris fetches its own Chromium).

You also need Nim 2 (every script in the repository is Nim; Mojo checks the brace style). Odin, Rust, Nim and Mojo are the only languages here.

    nim r linux/build.nim check-types   # type-check, no libraries needed
    nim r linux/build.nim test          # the tests
    nim r linux/build.nim check         # every C binding and the Rust/Odin ABI against the real headers
    nim r linux/build.nim               # a quick build to work on
    nim r linux/build.nim release       # the optimised build, as the Flatpak ships it
    linux/iris

Or the Flatpak, as CI builds it:

    flatpak-builder --user --install --force-clean build packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml

`iris --render-check frame.ppm` draws the interface off screen into image files, with no window, and checks that it answers clicks and keys. `iris --perf` prints frames per second and processor use every five seconds; `crash.log` in the data folder says how every run ended.

## How it is made

```
linux/                      Iris for Linux (Odin; no GTK, no X11)
  build.nim                 builds, tests and checks (also: tools, gen, bind, shield, install)
  voice/                    voice, with no window in it: the ring, WAV, the mic's state,
                            Moonshine Voice and the sound server through dlopen; voice/check
                            is what CI runs
  plat/, wl/                the window: its own Wayland client (xdg-shell, fractional scale,
                            cursor shapes, background blur), keys, EGL; the protocols as tables
  src/
    shell.odin, chat.odin   the interface as a grid of characters; the conversation
    harness.odin            RECALL, PLAN, CHECK, REPAIR
    world.odin, tools.odin  the ontology and rules; the tool table and symbolic execution
    rag.odin, dates.odin    recall by topic and by date
    fgemma.odin             the local planner (llama.cpp), with the rules as fallback
    voice.odin              the mic and speaker buttons, the line above the input
    spaces.odin, tab.odin   spaces and their tabs
    library.odin            chats and search, through the Rust core
    tokens.odin, theme.odin the palettes, light and night
    text.odin, raster.odin  fontconfig, HarfBuzz, DejaVu Sans Mono, one glyph atlas
    render.odin             the OpenGL ES renderer
    chrome.odin             menus, dialogs; clicks and keys
    gecko_*.odin, sidebar.odin
                            the engine's private sway and the capture of its
                            output into the page, input; the tab sidebar
    chromium_fetch.odin     fetching and updating the web engine (Chrome for Testing), over libsoup
    shields.odin, rules.odin, shield_match.odin   the lists, turned into rules
    core_ffi.odin           bindings to the Rust core
  gecko/                    the browser's preferences, the shared-memory ring, its tests
  cft/                      the engine's supply with no window or library in it: the list of
                            versions, a streaming unzip, the install folders, links, updates; its tests
  resources/                fonts, the icon, the portrait as data
core/                       the Rust core behind a flat C interface:
                            adblock-rust, the chat store (SQLite + FTS5), and ipc_bridge,
                            which carries Firefox's add-on events and filters to Iris
tools/                      Nim: bindings generators, ABI checks (Rust to Odin, C headers, Wayland)
packaging/                  the Flatpak manifest, desktop file, metainfo, release notes
site/                       the website, written in Nim and built in CI
shell/                      Iris Shell, a Wayland shell, built apart from Iris for Linux
terminal/                   Iris Terminal, a clear-glass terminal for niri, built apart from Iris
```

## License

GPL 3.0. See [LICENSE](LICENSE), [NOTICE](NOTICE), [PRIVACY.md](PRIVACY.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Inter is OFL 1.1; DejaVu Sans Mono and SQLite are free to embed.
