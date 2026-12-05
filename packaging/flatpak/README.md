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

SANDBOX_SECTION_PLACEHOLDER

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
