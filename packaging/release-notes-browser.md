Iris 6.0.0: one language, a newer Chromium, and a new way to keep things. Iris is now written in Rust from end to end: the interface is drawn with iced, the pages come from CEF 158 (Chromium 158) built with the proprietary codecs, and it is packaged for NixOS with a flake.

- **Rust only.** The interface (iced on wgpu), the engine glue (the cef crate), the store (SQLite) and Shields (adblock-rust) are one Rust program. Falkon, Qt, Odin, Nim and Clojure are gone from the browser.
- **CEF 158 with the codecs.** Chromium 158 from anomalyco/cef-builds, built with proprietary_codecs=true and ffmpeg_branding=Chrome: H.264, AAC and HEVC play. Pages render off screen straight into a GPU texture, copying only what changed.
- **#tags, not bookmarks.** Ctrl+D saves a page with a few tags; #rust #docs in the bar finds it again. No folders.
- **@containers, typed.** @work in the bar opens there; a new @name makes a container. @private and @anon:name keep everything in memory and lose it with their last tab. No private windows.
- **The Tableau.** A new tab shows your spaces, your tags, pinned tags and what you saved last.
- **A smart bar.** It shows the domain while you read and opens into the full address, with suggestions from your tabs, your tags and your history.
- **Kept:** Shields per site (now uBlock Origin's lists and EasyList in adblock-rust alone), split view, tabs on top or at the side, the accent of your choice (purple by default), Space Grotesk.
- **Packaging:** a Nix flake replaces the Flatpak.

Iris 5.0.0: a new browser underneath and a new face on top. Iris now runs on Falkon's engine (Qt WebEngine, Chromium) and is used like Falkon: tabs, an address bar, back and forward. Monochrome, light, with purple details.

- **Falkon's engine.** Pages run in iris-engine, a fork of KDE's Falkon kept as an engine only: Qt WebEngine, Falkon's AdBlock, passwords and form filling, downloads. Firefox is gone from Iris.
- **Containers, built in.** Personal, Work, Social and School to start with, as in Brave, each with its own cookies, storage and sign-ins and its colour on the tab. Make your own, move a tab to another, open a link in one.
- **Temporary containers.** A fresh container in one click (Ctrl+Shift+E); it and everything it kept go when its last tab closes.
- **Private is a container now.** No private windows: a private tab (Ctrl+Shift+P) sits among the others and keeps nothing after its last tab closes, not even history.
- **Shields with two engines.** Falkon's AdBlock (EasyList, EasyPrivacy) and Brave's adblock-rust (uBlock Origin's lists) block together. Turn them off for the sites you choose, from the shield in the address bar; Standard, Aggressive or Off for the rest.
- **Split view.** Two tabs side by side, from different containers too (Ctrl+\); drag the line between them.
- **Tabs on top or at the side**, and an accent of your choice: purple, or blue, teal, green, amber, rose, graphite.
- **A new look.** Monochrome and light, frosted menus, mica where the desktop blurs behind windows, small animations in the accent. Space Grotesk, close to the Anthropic site's type.
- **Gone:** the chat, the local models and voice, and every ASCII drawing.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris 4.0.5: a steadier chat when it moves you between spaces, and guardrails on what one sentence can do.

- **Replies stay in the right chat.** Asking Iris to make a new space, or to go to another one, could put its answer into a different chat, and with exactly 8 or 24 chats kept it could crash Iris. The answer is now written in the chat you typed into before Iris takes you to the space, and a page you asked for in the same sentence opens in that space.
- **Odd text no longer crashes Iris.** A sentence with certain letters, or with stray bytes pasted from another program, together with "and" (as in "... and open example.com") could close Iris. It is now split in the right place.
- **One sentence, a few steps.** Pasting a very long "open this and open that and ..." could freeze the window and open thousands of tabs. Iris now does at most 8 things per sentence and otherwise asks you for fewer.
- **Only the tab you name.** A tab number far too long ("close tab 18446744073709551617") could close tab 1. Such a number now names no tab, and a date that far back is no date.
- **Small fixes.** If the optional recall model cannot be loaded, the memory it took is given back. Opening the spaces list no longer leaves a little memory behind each time.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris 4.0.4: safer names for saved links, downloads that keep you posted, and a steadier file chooser.

- **Saved links get safe names.** A link saved with Iris now gets the same careful file name as every other download. A name written to look like a different kind of file (with an invisible mark that turns `invoice[mark]fdp.exe` into what reads as `invoiceexe.pdf`) can no longer pass, and a long name in a language whose letters take several bytes, such as Japanese or Chinese, is shortened to what the file system takes instead of failing to save.
- **Downloads keep you posted.** While a download runs, its progress moves about once a second, and its end shows as soon as it comes (it could take several seconds before). A download whose file name the browser only decided after it started now shows that name, and opens.
- **The downloads button settles.** After you looked at your finished downloads, the button kept marking news that was not there. A finished download now counts as news once.
- **The file chooser never leaves a page waiting.** When the desktop's file chooser answered very quickly (or was closed at once), a page could wait for its file forever. Its answer is now always taken.
- **Small fixes.** Dragging something over the window no longer leaves a little memory behind each time. Pasting text that carries invisible control characters (from a terminal, say) into the input no longer brings them along.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris 4.0.3: private browsing that holds even after a crash, and a sturdier Iris.

- **Private stays private after a crash.** If Iris or the browser ended without closing properly while private tabs were open, what those tabs kept (cookies, sign-ins, storage) could still be there for the next private tab. It is now wiped when Iris starts, before any tab opens.
- **A private tab never opens unprotected.** If Iris cannot give a private tab its own separate container, it no longer opens it with your Home sign-ins. It says so and does not open it.
- **Pop-ups from private pages.** The first page of a pop-up opened by a private page is now kept out of the history, like the rest of private browsing.
- **Selected text and links are read from the right tab.** Ask AI about a selection, and the link shown under the pointer, now come from the tab you are looking at. Before, they could come from another tab, or not work at all.
- **Pasted text keeps its lines.** Text with line breaks or tabs copied from another app and pasted into a page arrived as one long line. It keeps its lines now.
- **Fewer ways to crash.** Clearing finished downloads could crash Iris a few seconds later. Iris no longer closes when an app you paste into, or the browser, goes away mid-write, and a paste into an app that stops reading holds the window for 2 seconds at most.
- **Spaces remember their tab.** Switching back to a space now reliably brings back the tab you had in front there.
- **Small guardrails.** Your private chat is never written to disk, even if the chats library cannot be opened. Another program can open at most 40 tabs in Iris every 10 seconds. Iris gives back memory after reading a very large page.

**Install**
- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`

---

Iris 4.0.2: private downloads stay private, and a steadier link to the page engine.

- **Downloads from a private tab stay private.** A link saved from a private tab was fetched with the cookies of your Home space, and stayed in the browser's download list and history. It is now downloaded privately: it carries no space's sign-ins and is never written to the list or the history on disk. When private browsing ends, the records of downloads that private pages started are cleared as well; the files you saved stay where you saved them.
- **Saved links use their space.** A link saved from a tab of a space is fetched in that space's container where Firefox supports it, instead of always in Home's.
- **A steadier link to the page engine.** When the browser's answers arrived in an unexpected order while Iris was closing, one could be read twice and the next cut short. Each answer is now taken out before it is handled. If the connection to the browser ever carries something that is not the browser's, Iris now says the engine stopped instead of waiting on it silently.
- **Update notices only point to Iris.** An update link written with escaped dots (`%2e%2e`) could have led out of Iris's own releases page. Such links are refused and the releases page is offered instead.
- **Small guardrails.** Settings and history files are always written fresh with permissions for your account alone, even after a crash left a temporary file behind. A program that opens many connections to Iris at once can no longer hold the window while Iris reads them.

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
