# Phi-style sidebar for Iris: design report

Status: design only. Nothing here is built yet. Written for the Rust and Rattle
line (Iris 6.0.0, iced + CEF). No Odin.

## 1. What Phi Browser does (sources: phibrowser.com, its help and release notes, and the screenshot below)

![Phi reference](phi-reference.png)

Philosophy: "A crafted front door to the internet." Simple by default, power
tools put away until asked for. AI has an off switch, data is local first.

What the screenshot shows, top to bottom in the left sidebar:

1. Window buttons, sidebar toggle, back, forward, reload.
2. One address pill (here "honeystone.example") with a small options button.
3. Pinned tiles: small rounded squares with a letter or favicon, 3 per row.
4. Folders: "UK 12-19 Jun" with sub-folders "London" and "Bath", then loose
   tabs belonging to the folder.
5. A thin divider, then a "New Tab" row with a plus.
6. The open tabs list, the active one as a white rounded pill.
7. Bottom bar: profile, downloads, a settings or extras button, and a Chat button.

The page sits in one white rounded card inset from the window, so the sidebar
reads as the frame and the page as the focus.

Other Phi facts: spaces and profiles, split view, peek, new tab modes (Browser,
Memory, Chat, Agentic), a time-based greeting, address field text "Search, ask
Phi, or enter a URL", and two layouts: Performance (sidebar only, no URL bar over
the page) and Balanced (sidebar plus a URL bar). Phi 3 moves AI out of the
browser into a small hideable sidebar chat.

## 2. What Iris already has (6.0.0 tree)

- `browser/src/ui/view.rs`: a `sidebar()` for `TabLayout::Vertical`, a toolbar,
  progress bar and content, tabs on top or in a sidebar.
- `browser/src/ui/mod.rs`: `Tab` (space, url, title, favicon, loading...), no
  pinned flag and no folders.
- `browser/src/store.rs`: saved pages with `#tags` in SQLite (`page_tags`).
- @containers (one request context each), the Tableau on new tabs, Shields per site.

So Iris already has the Phi ideas of spaces (containers) and organization
(#tags). It lacks pinned tiles, folders, the compact "New Tab" row and the
bottom bar.

## 3. Adapt, do not copy: the Iris version

Keep Iris's own look: monochrome, flat, Space Grotesk, the accent colour.
Do not use Phi's name, colours, icons or assets.

| Phi | Iris |
|---|---|
| Cream sidebar, white page card | Monochrome sidebar, page in a rounded card, themes follow the Iris tokens |
| Pinned tiles | Pinned tiles per @container, kept across restarts, 3 per row |
| Folders and sub-folders | Folders that are also #tags: a folder `uk-trip` is the tag `#uk-trip`, so folders and tags are one idea (better than Phi: no duplicate system) |
| Spaces | @containers, shown as a coloured dot on the sidebar header, switch from the bottom bar |
| One address pill, "ask Phi" | One smart bar: "Search, ask Google AI, or enter a URL"; a question goes to Google AI Mode (already the default search); `#tag` and `@container` still work |
| Chat button | A button that opens Google AI Mode in a tab. No chat of our own |
| Performance / Balanced | Later: same two layouts via the existing layout setting |
| Bottom bar | Containers, downloads, settings, Shields count for the site |

## 4. Build plan (small steps, each one CI green)

1. `Tab`: add `pinned: bool` and `folder: Option<FolderId>`; store both in the
   session table. Rattle/Rust tests for ordering.
2. `store.rs`: `folders(id, parent, name, space)` table; folder name maps to a tag.
3. `view.rs::sidebar()`: header (smart bar), pinned grid, folder tree, divider,
   New Tab row, tab list, bottom bar. Active tab is a raised rounded pill.
4. Drag a tab onto a folder or the pinned grid; right click to pin, move to folder.
5. Page card: rounded content area inset from the window.
6. Smart bar hint text and "ask" routing to Google AI Mode.
7. Site: new screenshots, a "Sidebar" section in the docs, sections modelled on
   Phi's page (hero with browser mock-up, "simple until you want more",
   "your data stays with you"), in Iris's own words and look.

## 5. Rattle piece (separate request)

`iris-linkclean`: strips tracking parameters (utm_*, fbclid, gclid, msclkid...)
from URLs read on stdin. Written in Rattle with the Rust dialect, built and
tested by Bazel in CI (the Rattle build needs about 16 GB RAM, so it cannot run
on the 7 GB dev machine). Later used from the smart bar for paste-and-go and
"Copy link". Only the compile and memory-safety verdict applies; no functional
proofs yet.

## 6. Screenshots

Only the Phi reference exists. CI screenshots of Iris cannot be downloaded in
this environment, so Iris screenshots must come from you or from CI artifacts.
After each build, send a screenshot and it goes here as `iris-N.png`.
