# bug-hunt (loop; branch hunt, based on the newest green engine/iris5 head)

You are the normal user. Your job is to find what breaks when a person simply uses Iris, then make it unable to break again.

## The loop (repeat until a full round finds nothing new)
1. PICK a user journey from the list below (or invent one a real person would do).
2. SCRIPT it as an Odin scenario in the CI harness the engine already uses (IRIS_TEST_* hooks, the nested sway, the local test web server;
   look at linux/tests and .github/workflows/chromium-view.yml). Do it like a person: click, type, wheel, Tab, Esc, Ctrl+L, Ctrl+T/W, drag,
   resize, right-click, back/forward, reload, open a few tabs, close them, quit and start again, go offline, kill the browser process.
3. RUN it in GitHub Actions (workflow on branch `hunt`, add one new workflow `hunt.yml`, dispatchable). LOOK at every screenshot you take.
4. A bug is anything a person would notice: crash, hang over 2 s, blank or stale frame, wrong tab, lost typing, text cut off, a click that
   does nothing, a key that does the wrong thing, memory that only grows, CPU while idle, a dialog that never closes, a state that
   does not survive restart, a message with a stack trace or jargon, a login/private space leaking into another.
5. For each bug: (a) write the smallest failing test or scenario assertion FIRST and show it red in CI, (b) find the root cause with one
   hypothesis at a time (print, bisect; no guessing fixes), (c) fix it in the owner's code on `hunt`, (d) show it green, (e) append a line to
   the file `hunt/bugs.md` in your branch: id, journey, symptom, root cause, fix commit, test name.
6. Bugs you cannot fix in about 3 CI rounds: write them up (journey, evidence image or log, suspected cause) and move on. Never hide a red.

## Journeys (start here; add more)
- First run: no network for Chrome download, slow network, download interrupted, disk full, then retry; the first screen must explain it in plain words.
- Open a site by NAME in the Go box ("github", "wikipedia", a typo, a name that matches two sites, a name that matches none); by URL; by search text.
- Tabs: 20 tabs, close the active one, close all, reopen, drag order, pinned, sidebar wide/strip, keyboard only.
- Spaces: HOME/WORK/TRIP; a cookie set in one must not appear in another; private space leaves nothing after quit.
- Forms and files: type in a field, paste, select all, undo; upload through the picker; download a file and open it; drag a file in.
- Media: a video page, fullscreen in and out, audio from a background tab, picture in picture if offered.
- Permissions and dialogs: geolocation, notifications, camera/mic prompt, alert/confirm/prompt, beforeunload, HTTP auth, bad certificate.
- Extensions: install uBlock Origin Lite, check it blocks, disable, remove, restart; a broken extension must not break the browser.
- Window: resize to tiny and huge, rotate shapes, move between outputs/scales (1x, 1.5x, 2x), minimise and restore, fullscreen, Wayland close button.
- Stress: a heavy page (canvas animation, 4k video), a page that crashes the renderer (chrome://crash), a hung page, 100 rapid keystrokes.
- Themes: switch all 8 while a page is open and while a request is loading; goddess pose follows; no dark remnants; glass off/low/full.
- Persistence: history, tabs restored after a crash (kill -9 the browser, and kill -9 Iris), settings saved, clean exit with no stray processes.
- FunctionGemma: say 20 ordinary requests in English and Spanish ("abre github", "cierra la pestana de youtube", "make it bigger"); destructive
  actions must always ask first; no request may hang the UI; with the model missing it must say so plainly and still work by rules.

## Honesty
Report counts: journeys tried, bugs found, fixed, left open (with evidence). CI is headless software GL on a shared runner; say what that
cannot show (real GPU, real KDE/GNOME desktop, real audio). Do not call a journey passed unless the scenario really did it and you looked.
