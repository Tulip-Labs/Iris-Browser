Iris (Chromium) 3.7.0: spaces you open, models that do the work.

- **Spaces are dropdowns.** Your spaces sit in a strip above the input, as many as you like. Open one and its tabs and chats drop down as a list. The left bar is gone, and so are the search box (Ctrl+K), Peek, history and bookmarks. The palette and the downloads are buttons beside the input.
- **Tabs rest and resume.** A tab you leave stays. Video sites stop where you were; other pages rest after a short grace and wake where they were. A tab goes only when you finish it.
- **Models do the work, not slash commands.** A sentence is recalled against your chats and tabs (with dates: "yesterday", "last week"), planned into calls of a small tool table, checked against rules on a copy of the world, repaired if a rule says no, and only then run. The local planner is FunctionGemma through llama.cpp when its file is installed; without it, plain rules plan. Embeddings and voice are not in this release.
- **A new eye**, drawn in fewer characters, is the icon.
- **Add-ons and p5.js are gone**, and the Android app is no longer in the repository (its last release is 3.6.1). Your history and bookmarks tables are dropped from the local file the first time this version opens it; chats are kept.
- **Only Odin, Rust, Nim and Mojo** are left in the repository. Every script is Nim now; Mojo checks the brace style. The website is built in CI.
- Checked with the Odin and Rust tests, the ABI checks and the off-screen render check. The window has not been run on a real screen with this build, and the model weights were not available to test the model path itself; `crash.log` in the data folder and `iris --perf` say what happened if something breaks.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.6.1: safer downloads and a working Chromium updater.

- **Downloads cannot disguise their type.** A site could name a file with invisible direction marks so that, for example, a program ending in ".exe" looked like a ".pdf" in your file manager. Iris now replaces those marks when it saves a download, so the name you see is the name the file really has.
- **Chromium updates reach Iris again.** The check that keeps Iris on the newest Chromium had been stopping on its own tests twice a day since it was set up; it now runs through, so new Chromium builds and their security fixes are picked up and proposed as they appear.
- Add-on links from the Chrome Web Store are read more strictly when Iris looks for the matching Firefox add-on.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.6.0: Iris, a browser you talk to.

- **A chat is the window.** A new tab opens a conversation: type an address, a command or what you want to find, and Iris answers with steps and cards you open in a peek or in the tab. No tab strip, no address bar.
- **In characters.** The whole interface is a grid of characters on a Swiss layout, in cream and crimson by day (the default) and black, crimson and gold by night, and it scales down to a phone-sized window. Iris herself is drawn in characters on the empty chat, and her eye is the icon.
- **A library on your computer.** Chats, the pages you visited and the pages you saved are kept in one SQLite file. `/find` searches all three, `/history` and `/bookmarks` list them, `/bookmark` saves a page.
- **Spaces** with their own cookies and storage, a Private space, Shields (adblock-rust and uBlock Origin's lists, cookie banners hidden, tracking parameters stripped, https first, an automatic sandbox), Reader, Peek, downloads, DRM video through a Widevine module you already have.
- **Add-ons**: Mozilla add-ons can be installed, listed and removed; Iris does not run them yet.
- **/lab**: the moving portrait, drawn with p5.js. The website has it too.
- Checked with the Odin and Rust tests and the off-screen render check. Not every part has run on every machine: if something breaks, `crash.log` in the data folder and `iris --perf` say what happened.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`
