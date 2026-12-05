Iris 5.0.0: Chromium again, downloaded fresh and kept apart.

- **The page engine is Chromium, as in 3.x, and it works as 4.0 did.** It runs hidden, as a Wayland client of the private compositor Iris owns, and Iris shows what it draws, takes your keys and mouse to it, and drives it over the DevTools protocol (a pipe, `--remote-debugging-pipe`). Firefox is no longer in Iris.
- **Chromium is not in the app.** The first time Iris starts it needs network once: it downloads the latest Stable of Chrome for Testing (about 200 MB), unpacks it into its own folder (`~/.var/app/io.github.tulip_labs.Iris.Cef/data/iris/chromium/` in the Flatpak), tries it with `--version` and only then uses it. Iris never redistributes Chromium. If the network is down it says so and goes on from where it stopped the next time.
- **It keeps itself current, quietly.** At most once a day (and when you ask) Iris looks at Chrome for Testing's Stable. A newer one is downloaded in the background and takes over the next time Iris starts, never under a running browser. The version before it is kept to go back to; older ones are deleted. A build that does not start on your machine is never switched to.
- **What protects the download, plainly.** Chrome for Testing publishes no checksums or signatures. The download is HTTPS to `storage.googleapis.com` (the list of versions comes from `googlechromelabs.github.io`), and the zip's own CRC-32s catch damage. That is all: Iris does not claim more.
- **Lighter than it sounds.** No extra background service and no polling: one look a day, one timer, and the list of versions is asked for with its ETag, so an unchanged answer costs a few hundred bytes. Nothing is unpacked into memory; the 410 MB it unpacks to is written straight to disk.
- **Any Wayland desktop.** KDE Plasma, GNOME, niri and sway. X11 sessions are not supported: Iris needs a Wayland session.
- **Chromium's own sandbox:** see "The sandbox" below.
- **Cookies and sign-ins of Firefox (4.x) are not carried over.** Chromium keeps its own profile.

**The sandbox**
- In the Flatpak, Chromium's own sandbox cannot run with an engine downloaded to your data folder: the Flatpak filter blocks user namespaces, and zypak (which emulates the sandbox through the portal) cannot start a Chrome that lives outside `/app` (measured on Chrome 158.0.8127.107).
- Iris does not start Chromium with `--no-sandbox` by itself. The engine asks you first, and while it runs unsandboxed the window shows an "Unsandboxed engine" mark.
- Outside the Flatpak (built from source), the engine uses Chromium's sandbox when the kernel allows user namespaces, and says so when it does not.
- Details and the CI evidence: `packaging/flatpak/README.md`.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris 4.0.1: spaces and private tabs really keep apart, Firefox's sandbox is back on, and safer links.

- **Spaces keep their own sign-ins again.** In 4.0.0 every space, and private tabs, shared one set of cookies and sign-ins: the step that gives each space its own Firefox container never worked. Each space now has its own. If you signed in to a site in a space other than Home with 4.0.0, you may need to sign in there once more.
- **Private tabs keep nothing.** An address typed with a private tab in front opened in a normal tab, and the line was kept in your chats and your saved tabs. It now opens privately, the private chat is never written to disk, a pop-up from a private page stays private, and Firefox's history never records private pages. When the last private tab closes, or Iris quits with private tabs open, their cookies, storage and anything Firefox kept are wiped.
- **Firefox's own sandbox is on in the Flatpak.** It had been switched off. Pages now run inside Firefox's content sandbox as well as Flatpak's.
- **Only addresses Iris means to open.** Iris now opens web addresses, your files and links for other apps (mail, phone, magnet) and nothing else, whoever asks: a page, the planner, a saved tab or another program. Links that run code (javascript:, data:) and Firefox's internal pages are refused.
- **Lighter on a modest machine.** The check Iris makes of your tabs several times a second no longer carries each tab's whole icon image, only a short fingerprint of it. Firefox's own copy of your open tabs, which Iris never uses, is written every 10 minutes instead of every 15 seconds and removed when Iris ends.
- **Steadier.** The helper that cleans up after Iris can only end Iris's own processes and remove its own folder, whatever it is told. A broken answer from the browser can no longer make Iris hold an ever-growing buffer.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris 4.0.0: one engine, Firefox, in a window Iris draws.

- **Iris no longer has Chromium.** The page engine is Firefox (Zen works too: set `IRIS_GECKO_BIN`). It runs hidden, as a client of a private compositor that Iris owns and ends with itself, and Iris shows what it draws, takes your keys and mouse to it, and controls it over Marionette. The chrome, the chats and the spaces are Iris's own as before.
- **A tab sidebar.** From a window 100 characters wide (about 930 px) the open tabs of your space are a list on the left: the pinned ones first, one row each with the site's letter, a pin and a close. Narrower windows fold it to a strip; the button at its top flips that for the window.
- **Frames.** On a machine with no GPU a page reaches Iris at up to 60 frames a second (it was 15), and Iris's window no longer waits on the private compositor.
- **Your places stay.** The Flatpak keeps its app id (`io.github.tulip_labs.Iris.Cef`) and the release tags keep the `cef-v` prefix, so the copy you have finds this update. Cookies and sign-ins of the Chromium build are not carried over: Firefox keeps its own profile.
- **Tabs no longer rest.** Every tab stays awake until you finish it.
- **Gone with Chromium:** drag and drop into pages is not in this build, and the Widevine module Iris borrowed from other browsers is not borrowed any more (Firefox's own DRM switch is on only on a machine with a GPU, and is untested here).

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.8.1: the planner can no longer freeze the window, uses less memory, and copy and paste is steadier.

- **The window cannot be held by the planner.** When FunctionGemma is installed, Iris waits for its plan. A run that takes longer than 15 seconds, or writes on without end, is now stopped, and the rules plan your sentence instead. Before, a stuck run froze the window until Iris was closed.
- **Less memory for the planner.** The model now runs with room for 2048 tokens, enough for any command, instead of the 32,000 it would otherwise set aside memory for. Plans are as accurate as before (21 of 36 test sentences right on the first call) and a little quicker (about 0.8 s on a CI machine). A very long pasted text is planned by the rules, not given to the model.
- **The planner's cache stays small and sound.** Its cache file in `~/.cache/iris/fgemma` (several MB) used to be left behind every time the model or Iris's tools changed; old ones are now removed. A cache left half written by a run that failed is made again, so it cannot stop the planner from working.
- **Copy and paste.** Copying twice in quick succession in another app could make Iris drop the second copy. Text larger than 16 MB on the clipboard is no longer pasted cut off in the middle of a character.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.8.0: a planner that has met its model, voice you can switch on, and her eye is back.

- **The planner was run against the real model.** FunctionGemma had never been loaded before. It now runs through `llama-completion` (the old command no longer worked with current llama.cpp), the prompt and the reply reader were fixed where the model disagreed, and a plan is also checked against your own words: an argument the sentence never said is refused. About 0.9 s per plan on a CI machine; the rules planner answers when the model is wrong or absent. First-try accuracy on 36 test sentences: the model 21, the rules 27.
- **Voice, off until you use it.** A mic button (hold to talk; the words go into the input and never run by themselves) and a speaker that reads Iris's reply. Moonshine and Kokoro run on your machine through one library; install the models with `nim r tools/voice_models.nim` (about 180 MB). English only. Tested with recordings and a virtual sound card, not yet with a real microphone.
- **Recall by meaning.** The embedding model is written, tested against the reference library and caches each chat's vectors. It is still English only, and it needs the potion-base-8M folder in `models/`.
- **Her eye is back.** The icon is the vector ASCII eye again, and the website draws her portrait in characters, animated, and responsive to the size of the screen.
- **Terminal.** Iris Terminal 1.0.0 is a separate download (`terminal-v1.0.0`).

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.7.2: lighter saves for long chats, and Chromium updates can arrive again.

- **Long chats save lighter.** Each new message used to write the whole chat to your library again. Now only what changed is written, so a long conversation stays quick and spares your disk.
- **Chromium updates can reach Iris again.** The automatic check that proposes newer Chromium builds had been stopping before it could open its update since the end of November. It runs through again, and its own tests now run with every build so this cannot go unnoticed again. A newer Chromium (158) is out; its update will be opened for review, since a new major version is checked by a person before it ships.
- **Update notices only point to Iris.** The notice that a new version is out now only links to Iris's own release downloads, never to another project, even one on GitHub.
- **Your chats file stays private.** The temporary files next to your library (iris.db-wal and iris.db-shm) left by an earlier version are now readable only by your account too.
- **Steadier.** A program that sends Iris hundreds of links at once opens at most 20 tabs, and a search of a very long pasted text no longer holds up the library.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris (Chromium) 3.7.1: your whole chat is kept, and clearer permission prompts.

- **Long chats keep every message.** Once a chat passed 200 messages, its oldest ones were removed from your library and from search each time you wrote. Every message is kept now; the window still draws the newest 200.
- **A site that asks to see your screen says so.** A request to record your screen was shown as a request for your camera or microphone. Permission prompts now name everything a site asks for, so Allow never grants something the prompt did not mention.
- **The address is never another site's.** A page that sent a window it had opened to a blank page could keep the earlier site's address in the bar and in permission prompts. A blank page now keeps an address only for a new tab, a pop-up on its way or the reader.
- **Your chats file is yours alone.** The library (iris.db) is now readable only by your account, including one made by an earlier version.
- **Downloads.** Names with invisible characters, line separators or control characters are cleaned, so two files cannot look the same and a name cannot break across lines. A download Chromium resumes by itself no longer shows as failed, and finished downloads use less memory.
- **Steadier.** A delayed load or close can no longer reach a different tab that took a closed tab's place; a program that connects to Iris's launch socket and says nothing can no longer freeze the window; a malformed embedding model file is refused instead of being read past its end; the update notice only links to GitHub.
- **Recall by meaning**, when you put the potion-base-8M model in `models/` in the data folder: chats and tabs are also ranked by what they mean, not only by their words.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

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
