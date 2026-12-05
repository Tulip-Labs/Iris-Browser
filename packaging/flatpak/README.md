# Iris as a Flatpak

`io.github.tulip_labs.Iris.Cef.yml` builds Iris, app ID
`io.github.tulip_labs.Iris.Cef`: the Odin app from `linux/` (Wayland, EGL and
OpenGL ES, no GTK), and sway with wlroots as the private compositor Iris keeps
the browser in. The page engine, Chromium, is not in it: Iris downloads it
(see below). It uses the GNOME 50 SDK.

The app id, the bundle's file name (`Iris-Cef-x86_64.flatpak`) and the release
tags (`cef-v*`) keep the name of the first engine, which is long gone. Copies
already installed look for updates by them, and renaming would leave those
copies behind. When to rename is a decision for the owner.

What is in it, and under which license:

- **sway** and **wlroots**, built from source in the manifest: MIT. The private
  compositor Chromium draws into.
- **json-c**, **libinput** and **mtdev**, which sway needs (libinput only for its headers): MIT.
- **zypak** (refi64/zypak), built from source at a pinned commit: it lets Chromium's
  own sandbox run through Flatpak's sub-sandbox (see "The sandbox" below).
- Iris itself, built with `nim r linux/build.nim release`, and Iris's Rust
  core and `ipc_bridge`.

**What is not in it: the web engine.** There is no Chromium (or Firefox, CEF or
Electron) in the manifest, the bundle or the repository, and
`nim r tools/repocheck.nim engine-bundles packaging-tarball fetch-hosts` fails
the build if one appears. Iris downloads Chrome for Testing's Stable the first
time it starts and keeps it in its own data folder
(`~/.var/app/io.github.tulip_labs.Iris.Cef/data/iris/chromium/`), which a Flatpak
always has and keeps across updates. Iris never redistributes Chromium.

## The engine: how it is fetched and kept

(The code is in `linux/cft` and `linux/src/chromium_fetch.odin`; its tests run in
CI: `odin test cft` with a fake server, `linux/tools/cftcheck.nim` against a look-alike
of Chrome for Testing, and `chromium-fetch.yml` against the real one.)

- **First start:** needs network once. Iris reads
  `googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json`
  (`channels.Stable.version`, the `linux64` zip; `linux-arm64` on aarch64), downloads the
  zip from `storage.googleapis.com` into `downloads/` (resumed from where it broke,
  retried with a pause, a timeout of 30 s per read), checks that it is a zip with
  `chrome-linux64/chrome` in it and that the disk has room, unpacks it
  (streaming; each file's CRC-32 is checked) into `<version>/`, runs
  `chrome --version`, and only then links `current` to it. Without network it says
  "Iris needs network once to fetch its engine."
- **Updates:** at most once a day (and on the manual command, `iris --chromium-update`)
  Iris asks for the list again, with its ETag so that an unchanged list costs a few
  hundred bytes. A newer Stable is downloaded, unpacked and tried in the background and
  linked as `next`; at the next start `next` becomes `current` and `current` becomes
  `previous`. A running browser is never swapped. Only `current` and `previous` are kept
  (the one before `previous` is deleted, before the download, to cap the disk at two builds
  and a zip). A build that fails its `--version` is never switched to, and is not fetched again.
  `chromium_rollback()` goes back to `previous` when the engine cannot run `current`.
- **Integrity, plainly.** Chrome for Testing publishes no checksums or signatures.
  What protects the download is HTTPS to `storage.googleapis.com` (the list comes from
  `googlechromelabs.github.io`), and the zip's CRC-32s, which catch damage, not
  tampering. Nothing more is claimed.
- **No extra services, no polling:** one thread while it downloads, one timer a day.
- `IRIS_CHROMIUM_BIN=/path/to/chrome` skips all of it (CI).

## The sandbox (decision, with evidence)

**Decision.** Inside this Flatpak, Chromium's own sandbox does not run with an engine that is
downloaded to the user's data folder. Iris therefore never starts Chromium with `--no-sandbox` on
its own. The engine (`chromium_sandbox_mode()`, owned by the engine agent) must pick one of three
modes, and the third must be visible to the person using the browser:

| Mode | When | What the engine does |
|---|---|---|
| `Native` | Not in a Flatpak (no `/.flatpak-info`), and a user namespace can be made (probe: `unshare -U true`) | Start `chrome` with no sandbox flag. Chromium's namespace sandbox is on. |
| `Zypak` | In a Flatpak, and a one-time probe passed: `zypak-wrapper chrome --headless=new --dump-dom about:blank` exits 0 within a few seconds | Start `zypak-wrapper chrome ...` (path in `IRIS_ZYPAK_WRAPPER`). Not selected today, see P3 below. |
| `Unsandboxed` | Neither works, and the person has said yes (a setting or `IRIS_ALLOW_NO_SANDBOX=1`) | Start `chrome --no-sandbox`, and show a permanent, readable "Unsandboxed engine" mark in the browser window until the mode changes. Say it in the first-run text and in `--chromium-status`. |

With none of the three possible (no namespaces, no zypak, no consent) the engine refuses to start
and says why. It never falls back on its own. In a Flatpak today that means the first run shows
the "Unsandboxed engine" question, because `Native` and `Zypak` both fail (below).

**Evidence** (CI job `flatpak`, run 47525139376 on the GitHub-hosted ubuntu-24.04 runner, kernel
7.0.0-1018-aws, Flatpak 1.14.6, GNOME 50 runtime, Chrome for Testing 158.0.8127.107 downloaded by
Iris itself into the app's data folder; the full output is the `sandbox-probe` artifact):

| Probe | Result |
|---|---|
| P1 `unshare -U` inside the Flatpak | `unshare failed: Operation not permitted`. The Flatpak seccomp filter blocks `unshare` and `clone(CLONE_NEWUSER)`, so Chromium's user-namespace sandbox cannot start. |
| P2 `chrome --headless=new` directly | `FATAL ... zygote_host_impl_linux.cc:144 No usable sandbox!`, exit 134. |
| P3 `zypak-wrapper chrome ...` (zypak v2025.09, built in the Flatpak) | zypak starts, picks its spawn strategy, then `zypak-helper: exec failed for .../data/iris/chromium/158.0.8127.107/chrome-linux64/chrome --type=zygote ...`, and Chrome hangs until the 60 s timeout (exit 124). The sub-sandbox that zypak asks the Flatpak portal for does not see the app's data folder, so it cannot exec a Chrome that lives there. zypak is made for a Chromium that sits under `/app`. |
| P3b same, with `ZYPAK_EXPOSE_WIDEVINE_PATH` set to the engine folder | `Rejecting potentially incorrect Widevine CDM path`, exit 1. That variable only accepts a real CDM path, so it is not a way to expose the engine. |
| P4 `chrome --no-sandbox` | Works: `--dump-dom about:blank` prints `<html><head></head><body></body></html>`, exit 0. Shown only to prove that the rest of the stack (libraries, display, GPU-less headless) is fine. |

**Why not just bundle Chromium under /app so zypak works.** That is the one thing Iris does not do:
Chromium is not bundled, not redistributed, and not built here. The user's copy comes from Chrome
for Testing on first run.

**What is not measured.** A Flatpak on a real desktop (the
Flatpak seccomp filter is the same one every Flatpak gets, so P1 and P2 are expected to repeat
there). Distros differ on `kernel.unprivileged_userns_clone` and AppArmor, so `Native` outside the
Flatpak must be probed at run time, never assumed. P3 was measured on one Chrome version.

**Ways forward (not done here).**
1. Unpack the engine under `/app` at install time with an extra-data source (needs a pinned
   checksum, which Chrome for Testing does not publish, so it cannot be done honestly today).
2. Ask upstream zypak for a way to expose a data folder to its sub-sandbox.
3. Run Iris outside the Flatpak (built from source, or any future native package), where `Native` works with
   namespaces. That is the way to have Chromium's sandbox on today; Iris ships no such package yet.

## Desktops

Iris for Linux needs a Wayland session and works on any desktop that gives one
(KDE Plasma, GNOME, niri, sway); X11 sessions are not supported. It uses the desktop
through Wayland protocols (xdg-shell, xdg-decoration where the compositor offers it,
fractional scale, ext-background-effect-v1 where it exists) and the freedesktop portals
only (FileChooser, Settings for the colour scheme, `xdg-open` which the runtime sends
through the OpenURI portal), so it needs `xdg-desktop-portal` and a backend for the desktop
(`-kde`, `-gnome`, `-gtk`, `-wlr`...). The desktop file has no GTK category and the icon is a scalable SVG,
which KDE's launcher and GNOME's both use.

What CI proves and does not: see the report of this change. In short, CI has no KDE or
GNOME session: it runs Iris against headless compositors only, so the portals and the
launcher on a real Plasma or GNOME are reasoned from the code and not tested.

## Glass and the compositor

The window is translucent. Where the compositor offers background blur
through the `ext-background-effect-v1` protocol (niri 26.04 and newer, and
others that adopt it), Iris asks for it, shaped like the window; elsewhere
the window stays nearly solid.

## Its own releases (tags `cef-v*`)

A tag `cef-vX.Y.Z` runs `.github/workflows/release-cef.yml`, which builds this
Flatpak (linux.yml's `odin` and `flatpak` jobs) and publishes a release
"Iris X.Y.Z" with only `Iris-Cef-x86_64.flatpak` and `SHA256SUMS`, its notes
from `packaging/release-notes-linux.md`. It is never marked latest, so the
update check of old Android installs (`releases/latest`) never reads it; Iris
looks for the newest `cef-v*` release itself and links to its bundle. Its
version is `BUILD_VERSION` in `linux/src/version.odin`;
`nim r tools/repocheck.nim versions-linux` checks it against the notes and the
tag.

    # BUILD_VERSION and the top line of release-notes-linux.md say 5.0.0
    nim r tools/repocheck.nim versions-linux cef-v5.0.0
    git tag cef-v5.0.0 && git push origin cef-v5.0.0

CI still runs Speedometer 3.1 in Firefox (job `bench`, informational): it is
a leftover of the Firefox engine, to be pointed at the fetched Chromium once the
engine adapter is merged. Runners have no GPU, so it draws in software: the
number is for comparing runs, not a real-world score.

What to know about it:

- **Codecs**: which proprietary codecs (H.264, AAC) a Chrome for Testing build
  plays has not been checked here. VP8, VP9, AV1, Opus and Vorbis are open.
- **DRM**: Widevine is not shipped.
- **GPU**: with a render node the private compositor and the browser use it;
  without one they draw on the CPU. What CI verifies is the CPU path.
- **Size** (measured, Chrome for Testing 158.0.8127.107): the zip is 198 MB (208,053,173
  bytes) and unpacks to 413 MB; Iris keeps two builds (current and previous), so about
  830 MB of the user's disk, plus a zip while an update downloads.
