Iris (Chromium) 3.6.2: Chromium 158.0.8127.89 (a new Chromium major, 158).

- Chromium updated from 156.0.8078.109 to 158.0.8127.89 (CEF 158.0.6), with the fixes Chromium shipped in it: see the Chrome Releases blog (chromereleases.googleblog.com). Checked and published automatically.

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
