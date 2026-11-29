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
