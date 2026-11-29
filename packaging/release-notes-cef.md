Iris (Chromium) 3.6.0: chats that last, and a library you can search.

- **Chats are kept in a real database.** Chats, pages you visited and bookmarks now live in one SQLite file (`iris.db`), written by the Rust core (`core/src/store.rs`). Your chats survive restarts, are saved as you go, and the rail still lists the last 40; older ones stay in the file. A `chats.json` from an earlier version is moved in the first time and set aside as `chats.json.migrated`.
- **/find** searches your chats, your history and your bookmarks together (every word is a prefix, so `rust bor` finds "rust borrow checker"). A page that is both visited and saved shows once, as saved.
- **/history** lists the pages you visited, **/bookmarks** the ones you saved, and **/bookmark** saves the page open in this tab (or the last one you visited), or removes it if it is already saved.
- History keeps its rules: private and sandboxed tabs leave nothing, and "forget everything on close" clears the library's copy too. The address bar's suggestions still read `history.json`, capped as before; the library keeps the full list for search.
- Includes 3.5.0 (the whole artwork in ASCII, the ASCII eye icon, the p5.js lab at /lab) and 2.6.1 (GPU ladder, less CPU, safer downloads, crash.log) if they were not released yet. WPE is gone from the source, as in 2.6.1.
- 12 new Rust tests for the store (30 in all), an Odin round trip through the bindings, and render checks for the move from `chats.json` and for the new commands. Run on your computer first: the CEF window itself, and the Flatpak build compiling SQLite (it needs a C compiler, which the SDK has).
- Not yet in this release: a screen of its own for history and bookmarks (they are chat commands for now), and nothing deletes a single chat yet.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.5.0: the whole artwork in ASCII in both themes, her eye with the brow as the icon, and a p5.js lab at /lab.

- **The entire artwork, in characters.** The empty chat now carries the full engraving, not just the face: 230 by 124 cells, coloured from the artwork itself (red on cream by day, the black, crimson and gold one by night). It is right-aligned and scales with the window, and drops out when the window is too narrow to show it well. It is an impression made of characters, not a likeness.
- **The icon is an ASCII eye.** Cropped to show the brow and the skin around the eye, drawn in characters, red on cream, at every size (512 to 48 px); the same eye is the mark in the rail.
- **/lab, the moving portrait.** The one place that uses JavaScript: p5.js 1.11.2 (unmodified, LGPL-2.1) animates the same ASCII artwork. A colour band sweeps across it, the pointer pushes the characters away and turns them gold, a click sends out a ring. The page is built into Iris and opened by typing /lab; it respects reduced motion. Everything else stays Odin. Sources in `linux/lab/`.
- As before: light Sanguine by default, Sanguine Night one press away, ASCII Swiss grid, responsive, spaces in the palette's colours.
- Not run on a real screen here: checked with the Odin tests (63), the offscreen render check and the lab page in headless Chromium; the CEF window itself, and /lab opened from inside Iris, are first run on your computer.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.4.0: the whole interface in ASCII, on a Swiss grid, and responsive.

- **Everything is characters.** The window is a grid of cells in DejaVu Sans Mono (built in, replacing Inter in the UI). Rules are ─ and │, boxes are ┌ ┐ └ ┘ (double ╔ ╗ when the composer has focus), buttons are filled or boxed cells, the banner "WHERE TO?" is made of █, and the Greek key under it is drawn with box characters. The same applies to the rail, the tabs, the chat, the page header, the page frame and the toasts.
- **ASCII Iris.** Her face is drawn in characters on the right of the empty chat (red on cream by day, light on dark by night, 90 by 55 cells at full size), and her eye is the mark in the rail. The ASCII is made from the supplied engraving; it is an impression, not a likeness.
- **Swiss grid in cells.** A 4 cell margin, a 2 cell gutter, twelve columns, a label column (YOU, IRIS, ACTION, FOUND) beside a content column, flush left, hairline rules. Sections and steps are lettered Α Β Γ Δ in gold.
- **Responsive.** The grid is computed from the window: below 820 px the rail folds away; the portrait scales down and drops out on small windows; below about 100 cells the labels sit above their text, the buttons stack and the margins shrink; short windows drop the banner's extras. Checked at 1600, 1280, 1100, 700 and 420 px wide.
- Light Sanguine is still the default (Sanguine Night is one press of the palette button), the icon is her eye, and spaces use the palette's colours.
- Not run on a real screen here: checked with the Odin tests (63) and the offscreen render check; the CEF window itself is the first run on your computer. The page itself (the web) is of course not ASCII.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.3.1: her eye as the icon, an ASCII portrait on "Where to?", spaces in the palette's own colours.

- **The icon is her eye**, cropped from the red engraving, the same in light and dark (app icon and the mark in the rail).
- **ASCII Iris.** The empty chat now carries her face drawn in characters (80 by 40, DejaVu Sans Mono, built in) under "Where to?", ink on light, salmon on dark. At this size it is a sketch more than a likeness.
- **Space colours come from the palette.** A space (and its dot in the rail, tabs and menus) is one of eight steps made from the current palette (accent, gold, quiet ink, rose, ember, ink, coral, quietest ink), so it changes with the palette and is never a colour the palette does not have. Spaces you made keep their slot.
- As in 3.3.0: light Sanguine is the default, Sanguine Night is one press of the palette button away; Swiss grid; Greek details.
- Not run on a real screen here: checked with the Odin tests (63) and the offscreen render check; the CEF window itself is the first run on your computer.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.3.0: a Swiss grid, Greek details, and Sanguine in light by default.

- **Light is the default, in Sanguine.** Cream paper, red ink and one crimson for what you can press, taken from the new red engraving, which is now the portrait on the empty chat and the mark in the rail. Sanguine Night (black, crimson, gold, with the first engraving) is one press of the palette button away, then Mulberry, Velvet Night and the others. The theme no longer follows the desktop unless you set `"theme": "system"` in settings (or `"dark"`).
- **Swiss grid.** Twelve columns with a 40 px margin and a 16 px gutter on an 8 px unit. One grotesque (Inter, flush left and ragged right), hairline rules instead of boxes and bubbles, a label column (YOU, IRIS, ACTION, FOUND) beside a content column, a poster for the empty chat. Everything is square and flat.
- **Greek, in small amounts.** Rail sections and agent steps are lettered Α Β Γ Δ in gold, the empty chat is captioned ΙΡΙΣ ΑΓΓΕΛΟΣ, and a Greek key rule runs under the name and the headline.
- **The icon is the supplied artwork**, cropped to the face, halo and earring. The generated art code (tools/art) is gone; the pictures are PNGs built into the app and decoded at start.
- As in 3.1.0: `/agent` plans and runs open, search, YouTube and read steps; summaries need the local model, which is not installed.
- Not run on a real screen here: checked with the Odin tests (63) and the offscreen render check; the CEF window itself is the first run on your computer.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.2.0: a plum, brick and cream interface, square and flat, with a lit portrait of Iris.

- **A new default palette, Mulberry.** The colours are sampled from the reference: a plum ground that falls to near-black (#4A272D to #1D1115), brick red (#B03C37) for every action, cream text, and a copper edge taken from skin tones. Crimson & Velvet Night, Verdigris, Cyanotype, Madder, Ochre and Graphite remain in the palette button at the foot of the rail.
- **Square and flat.** No rounded corners on any component (only dots and the eye mark stay round), no shadows or outlines on cards, no paper grain or dot grid. Buttons are solid brick with small uppercase labels, the rest is hairlines. The wordmark is a brush script in the red.
- **The empty chat is a poster.** Iris's portrait fills the right of the window to its edge (her ground is the interface's ground, so there is no frame), with "Where to?" and one line of words on the left.
- **A new icon.** The same portrait, lit and bevelled like an object: soft depth, a rim light, a plum vignette. It is an original character; the colours and the mood come from the reference, not any person's likeness.
- **Art made by code.** `tools/art/iris_dark.py` draws the portrait (curves, soft light, ink strokes) and the icon; the generated pixels are built into the app.
- As in 3.1.0: `/agent` plans and runs open, search, YouTube and read steps; summaries need the local model, which is not installed.
- Not run on a real screen here: checked with the Odin tests (63) and the offscreen render check; the CEF window itself is the first run on your computer.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.1.0: Crimson & Velvet Night, a drawn Iris, and the first part of the agent.

- **Crimson & Velvet Night is the default palette.** Deep charcoal ground (#1A1A1A), maroon depth (#800020), crimson accent (#DC143C) and a gold edge (#FFD700) for the catch of light, the focus ring and work in progress. It is a night palette, so the window is dark with it; Verdigris, Cyanotype, Madder, Ochre and Graphite are still one click away (the button at the foot of the rail).
- **Iris, drawn.** A new portrait of the goddess: profile, wind-blown hair, a rainbow halo and small messengers running and reading along it. It is made entirely by code (`tools/art/iris.py`: curves, ink hatching, tinted blocks) and built into the app as pixels. It is the app icon (a medallion) and the plate on the empty chat.
- **Loading, drawn.** A step that is running shows three arcs of the rainbow drawing and rubbing themselves out, instead of a spinner.
- **The agent, part one.** `/agent <sentence>` turns plain English into steps (open a page, search the web, search YouTube, read the page), shows them as cards (pending, running, done, failed) and runs them. "open odin-lang.org and then read it", "find lofi beats on youtube and search lofi history". It is rules in code, written so the small local model can take its place later and return the same steps. **Summaries need that model, which is not installed yet**: the step says so and fails openly.
- **Not in this release.** The local model (FunctionGemma), voice in and out, playlists, history and bookmarks panels.
- Not run on a real screen here: checked with the Odin tests (63, including the planner) and Iris's offscreen render check; the CEF window itself is the first run on your computer.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.0.1: the window has no tab strip and no address bar any more. Everything is in the chat.

- **No bars at the top.** The tab strip, the address bar and the back, forward, reload and Shields buttons are gone from the top of the window. Tabs are listed on the left rail (with Spaces and Chats). A page opens in a bubble of its own: a small header with back, forward, reload, the Shields panel, the reader, the tab's name and address, "back to the chat" and close. The one input is the composer at the bottom; type an address or a command there (Ctrl+L goes to it). The highlighted line under a container's tabs is gone.
- **A new design.** Paper still, but no longer periwinkle: the default is Verdigris (a deep green-blue), with Cyanotype, Madder, Ochre and Graphite. Cards have an ink outline and a hard offset shadow, the ground has paper grain, and the decoration that carried no meaning (sparkles, the assistant card) is removed. Type is Newsreader, Instrument Sans and Caveat (one handwritten line on the empty chat), all SIL OFL and built in. The palette button is at the foot of the rail.
- **A new icon.** A winged messenger whose face is an iris, flat shapes in four colours. It is an interpretation: the Hermes Agent logo could not be viewed here.
- **Fixed.** A results card in a saved chat could show another piece of text (a string kept past its frame).
- **Not in this release.** As in 3.0.0: `/agent` and the local model, voice input and output, playlists, history and bookmarks panels are not built. Split view's two pages still show; the compact-mode bars are gone.
- Not run on a real screen here: the window was checked with Iris's offscreen render check (page bubble, chat, empty chat, dark theme, a narrow window) and the Odin tests; the CEF window itself is the first run on your computer.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.0.0: Iris is a chat now. A new tab opens a conversation, and the whole browser is redrawn in a paper design.

- **A chat as your new tab.** Type a command, an address or plain words. `/search`, `/searchyoutube` and `/open` run at once (code, no model); a bare address opens; other words are a Google search. What Iris does appears as a chain of small node cards, and what it found as a card you can open in a **peek** over the chat or in the tab. Chats are kept on this computer (`chats.json`, the last 40) and listed on the left.
- **Spaces are your containers.** The left rail lists Home and every container, with its open tabs; a click opens a new tab in it, and `+` or "New space" makes one. The scroll wheel scrolls the conversation.
- **The paper design, everywhere.** Glass is gone: a parchment ground, navy ink and one accent in pastel steps, in light and dark. Iris, Rose, Moss, Sky and Clay are the palettes; the dot at the top right of the chat cycles them and the choice is kept. Type is Newsreader (serif) and Instrument Sans, both SIL OFL and built into Iris (no install step). Anthropic's own fonts are proprietary and are not used.
- **Not in this release.** `/agent` says the assistant is not installed (the tiny local model, voice input and voice output are specified in the plan, not built). Playlists, and a small page inside a chat bubble, are not built; the peek is what opens a result.
- Classic browsing is as before: Ctrl+L, the tab strip, the bar, Shields, containers, split view and the peek.
- Not run on a real screen here: the build was checked with Iris's offscreen render check (it draws the chat from a typed line, reads the chats back, and draws the dark theme and a palette) and the Odin tests; the CEF window itself is the first run on your computer.
Iris (Chromium) 2.6.1: cooler and smoother pages, a safer download, and a log for what went wrong.

- **One GPU path, with a ladder down.** Chromium now runs on one GPU stack only (ANGLE on OpenGL ES through EGL, no Vulkan, no Dawn), which removes the "`--ozone-platform=wayland` is not compatible with Vulkan" and Dawn warnings and their start-up work. Frames go GPU (shared DMA-BUF), then GPU compositing with CPU frames, then software; when a step fails, Iris says so in the terminal, remembers it in `<data>/cef/gpu-level` for the next start (delete it, or start with `IRIS_CEF_GPU=1`, to try the GPU again), and goes on. `IRIS_CEF_GPU=readback` picks the middle step.
- **No more SwiftShader.** Iris 2.6.0 and earlier, after one failed GPU frame, left a mark that made Chromium run on SwiftShader (software GL on every core) from then on; the mark is deleted at start. Chromium now ignores its own GPU blocklist and never falls back to SwiftShader behind the GPU's back; Iris says in the terminal when its own drawing or Chromium's is in software.
- **Containers show their colour.** A container's tab is filled with its colour in the tab strip (it was drawn under the glass and could not be seen), and the address bar takes it too.
- **Add-ons are visible.** A grid button in the toolbar opens the add-ons panel: installed add-ons with a remove button, "Add this page's add-on" on an addons.mozilla.org page, "Add from a file (.xpi)", and a link to Mozilla's add-on site (the "Add to Iris" notice on Mozilla's pages is on by default too; `IRIS_EXTENSIONS=0` hides all of it). What works: installing (Mozilla's SHA-256 checked for downloads, a safe unpack for files), reading the manifest (Manifest V2 and V3), listing and removing. What does not: **add-ons are not run** - no background pages, no content scripts, no `browser.*`/`chrome.*` APIs, no toolbar buttons of their own, no updates. An installed add-on therefore has no effect on a page yet.
- **Less CPU.** A tab out of sight draws one frame a second; CPU frames (the fallback) run at 30 a second, not 60; pages are laid out and drawn on whole device pixels (no blur on 1.25x or 1.5x screens). The Shields engine's cache is read on a thread, not before the first page.
- **Brave's engine alone.** Once adblock-rust is built, it is the only filter on requests and cosmetic rules; Iris's own matcher only answers until it is there.
- **Downloads.** A download's callbacks are checked and released as CEF requires, and Iris no longer ends on a stray `SIGPIPE`.
- **`crash.log`.** `<data>/crash.log` notes every way Iris ends (a signal with its backtrace, the window closing, the engine not starting) and each download start. `iris --perf` (or `IRIS_PERF=1`) prints, every 5 s, frames per second, the GPU or CPU path, Iris's CPU use and Chromium's processes with the busiest one.
- Not verified on real hardware here: the effect of the GPU step on a given laptop. Please send the terminal output of `iris --perf` and `crash.log` if it still runs hot.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 2.6.0: Brave's ad-block engine, Mozilla add-on installer (preview), stricter privacy.

- **Brave's engine.** Ad and tracker blocking now runs on adblock-rust, the engine Brave's Shields use, from Iris's own Rust library (`core/`). On top of what blocked before it handles redirect stand-ins (a harmless replacement for a tracker's script), `$removeparam`, uBlock's cosmetic filters and scriptlets (resources refreshed every four days, lists as before). Until it is built after a list update, the previous matcher answers.
- **Privacy defaults.** Third-party cookies are blocked, WebRTC sends no UDP outside a proxy (`IRIS_WEBRTC=relaxed` lets calls use UDP, showing only your public address), and Chromium's ad APIs stay off.
- **Mozilla add-ons (preview, `IRIS_EXTENSIONS=1`).** On an add-on page of addons.mozilla.org, "Add to Iris" downloads the latest `.xpi` from Mozilla's API, checks it against Mozilla's SHA-256, unpacks it safely (no path outside its folder, no links, size limits) and reads its manifest (Manifest V2 and V3). On a Chrome Web Store page, a notice offers the same extension on Mozilla's site. **Add-ons are installed but not run yet**: background pages, content scripts and the `browser.*` bridge come in a later release, which is why this is off by default.
- **Chromium only.** The WebKit (WPE) build of Iris for Linux is gone: Iris (Chromium) is the one Iris for Linux. Android keeps its own releases.
- Install needs Rust to build from source: the Flatpak does it.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 2.5.0: DRM, Brave-style link cleaning and less tracking.

- **DRM (Widevine).** Iris never carries Google's CDM (its licence does not allow it): it copies the one an installed Chrome, Chromium, Brave, Edge, Vivaldi, Opera or Firefox already has into its own folder, and Chromium uses it from the next start. `IRIS_WIDEVINE_DIR` names a folder by hand, `IRIS_WIDEVINE=0` turns it off. In the Flatpak, only the browsers' CDM folders are readable (read-only), nothing else of theirs. Not tested against a live service here: tell me which site fails.
- **Debouncing and De-AMP.** Links through Facebook's, Instagram's, YouTube's, Slack's, LinkedIn's, Steam's, DuckDuckGo's and Bing's click redirectors, and Google AMP viewers, open the real page directly, on top of the Google results and tracking-parameter cleaning that were already there.
- **Less tracking, as Brave's Shields.** Chromium's advertising APIs are off (Topics, Protected Audience, attribution reporting, shared storage, private state tokens, related website sets), and WebRTC shows pages only the public address of your connection, never your local one.
- **Codecs.** Unchanged in this release: this Chromium plays VP8, VP9, AV1, Opus and Vorbis, not H.264, H.265 or AAC. Those are compiled into Chromium itself and cannot be added afterwards. `packaging/codecs.md` and the `cef-codecs` workflow build a CEF that has them (you run it once, on a large runner).

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 2.4.3: starts again after Iris closed on its own.

- A lock Chromium left in the profile when Iris closed or crashed is cleared when no Iris is running, so the next start works. If starting fails, the reason is printed in the terminal.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 2.4.2: one Iris at a time, and no more blank pages.

- YouTube plays again: a script meant for the other engine hid the video formats this Chromium plays, and the ad blocker was not the cause.
- Links opened in a normal tab no longer show garbage characters: normal tabs now live in their own profile, made the way a container's is. You sign in again once.
- No made-up containers: none exist at the start; the docs said otherwise.

**Linux (Flatpak, `io.github.tulip_labs.Iris.Cef`)**
- **Opening Iris again works.** Starting it while it's already open (the launcher clicked again, `flatpak run` again, a link opened from another app) now opens a tab in the Iris you already have. Before, the second start failed with "Iris could not start its page engine".
- **No more blank pages on GPUs where Chromium sends no frames.** If a page has loaded and nothing has appeared 3 seconds later, Iris shows that tab with CPU frames and uses them from then on. `IRIS_CEF_GPU=1` tries the GPU again.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 2.4.1: the page scripts work again.

**Linux (Flatpak, `io.github.tulip_labs.Iris.Cef`)**
- **Copy, paste, reader, the audio indicator, page shortcuts and tab freezing work.** In 2.4.0, every script Iris runs inside a page failed before it started. Odin's text formatting reads `{` as a placeholder, so each script came out with "%!(MISSING CLOSE BRACE)" in it. Separately, the marker on every answer was being dropped. Both are fixed, and CI now refuses a format string like that.
- **Background tabs really freeze now.** The message that freezes them was built the same broken way.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 2.4.0: the Chromium build of Iris, now with releases of its own.

**Linux (Flatpak, `io.github.tulip_labs.Iris.Cef`)**
- **Its own releases.** Iris (Chromium) now ships on its own tags (`cef-v2.4.0`), apart from Android: a release here carries only `Iris-Cef-x86_64.flatpak` and its `SHA256SUMS`.
- **Updates**: Iris (Chromium) checks these releases once a day and links to the new bundle when there is one: `flatpak install --user Iris-Cef-x86_64.flatpak` installs it over the old one.
- **Installing this one by hand (from 2.3.0).** Iris (Chromium) 2.3.0 looked for updates among the latest releases and never saw these `cef-v` releases: download `Iris-Cef-x86_64.flatpak` once and run `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`. From 2.4.0 on it tells you itself.
- **On the GPU by default.** Chromium now draws pages on your graphics card (ANGLE on OpenGL, GPU rasterization, VA-API video) and hands each frame to Iris without a copy through the CPU: far less CPU while browsing and scrolling. If your GPU or driver gives trouble, start Iris with `IRIS_CEF_GPU=0` to go back to software drawing (`flatpak run --env=IRIS_CEF_GPU=0 io.github.tulip_labs.Iris.Cef`); Iris also falls back by itself, and remembers it, if your system cannot share frames with it.
- **Tabs you leave are frozen.** A tab out of sight stops its timers, animations and network work at once and costs next to no CPU; it is exactly as you left it when you come back (nothing reloads). Tabs playing sound or video, with a live connection (chats, calls), downloading, asking before you leave, or a sign-in pop-up open are never frozen (`IRIS_CEF_FREEZE=0` turns freezing off).
- **Light tabs sleep after 10 minutes.** An article or documentation page you have not looked at for 10 minutes gives its memory back; Iris keeps its picture, address and scroll position and loads it again when you return (its back/forward history starts over). Anything with typed text, a session, media, a web app or a pop-up stays awake (`IRIS_CEF_SLEEP=0` turns sleeping off).
- Still experimental: CEF 156 (Chromium 156), no H.264/AAC, no input methods yet, and Chromium's own sandbox is off inside the Flatpak (pages run in Flatpak's sandbox).
