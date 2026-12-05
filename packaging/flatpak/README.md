# Iris as a Flatpak

`io.github.tulip_labs.Iris.Cef.yml` builds Iris, app ID
`io.github.tulip_labs.Iris.Cef`: the Odin app from `linux/` (Wayland, EGL and
OpenGL ES, no GTK), Firefox as its page engine, and sway with wlroots as the
private compositor Iris keeps the browser in. It uses the GNOME 50 SDK.

The app id, the bundle's file name (`Iris-Cef-x86_64.flatpak`) and the release
tags (`cef-v*`) keep the name of the first engine, which is gone. Copies
already installed look for updates by them, and renaming would leave those
copies behind. When to rename is a decision for the owner.

What is in it, and under which license:

- **Firefox**, Mozilla's official release build for Linux x86_64 (en-US),
  unmodified, from ftp.mozilla.org, in `/app/lib/firefox`: MPL-2.0. It was
  chosen over Zen because Mozilla publishes a signed checksum list for it
  (SHA256SUMS) and a stable release cadence; Zen is a Firefox fork that
  works the same way for Iris (set `IRIS_GECKO_BIN`) but is not pinned by
  checksum from a vendor list in the same way.
- **sway** and **wlroots**, built from source in the manifest: MIT.
- **json-c**, **libinput** and **mtdev**, which sway needs (libinput only for its headers): MIT.
- Iris itself, built with `nim r linux/build.nim release`, and Iris's Rust
  core and `ipc_bridge`.

## How it updates

`packaging/firefox.lock` holds the Firefox version and its SHA-256 that the
manifest pins. `.github/workflows/firefox-update.yml` runs weekly: when
Mozilla has a newer release it checks the tarball against Mozilla's own
SHA256SUMS and opens a draft pull request that changes the lock and the
manifest. A person reads it; `gecko-view.yml` runs on it, because Marionette
and the page layout move with Firefox. `nim r tools/repocheck.nim firefox-pin`
checks that the lock and the manifest agree. A release of Iris then carries the
new Firefox; Iris does not update the browser by itself (its updater is off).

CI builds the bundle on every push (`.github/workflows/linux.yml`, jobs `odin`
and `flatpak`), and each release (tags `cef-v*`) carries it:

    flatpak install --user Iris-Cef-x86_64.flatpak

The bundle needs the GNOME 50 runtime, which Flatpak installs from Flathub
when the Flathub remote is set up (`flatpak remote-add --if-not-exists --user
flathub https://dl.flathub.org/repo/flathub.flatpakrepo`).

To build it yourself:

    flatpak install --user flathub org.gnome.Sdk//50 org.freedesktop.Sdk.Extension.rust-stable
    flatpak-builder --user --install --force-clean build packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml

Every source's sha256 is pinned. The ones CI fetched for the first build (Firefox, sway, wlroots,
libinput, mtdev, json-c) were taken from the download itself; for Firefox, CI also checks the pin
against Mozilla's own SHA256SUMS (job `flatpak`). A source added with a zeros placeholder is filled in
for that build and printed as a warning: pin it then.

## Flathub

Every source in the manifest is fixed by checksum or commit, and
Flathub asks that manifests and submissions be made by people, not AI tools.
That submission is for a person on the team to prepare.

## The page sandbox

Pages run inside two sandboxes. Firefox's own content sandbox is on: a
Flatpak gives no user namespaces, so Firefox runs each content process under
its seccomp-bpf filter without the namespace part, as Mozilla's own Flatpak
does. Flatpak's sandbox is around the whole browser. (Through 4.0.0 the
content sandbox was switched off here; CI now loads a page with it on.)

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

    # BUILD_VERSION and the top line of release-notes-linux.md say 4.0.0
    nim r tools/repocheck.nim versions-linux cef-v4.0.0
    git tag cef-v4.0.0 && git push origin cef-v4.0.0

CI also runs Speedometer 3.1 in Firefox (job `bench`, informational) and puts
the score in the job summary. Runners have no GPU, so it draws in software:
the number is for comparing runs, not a real-world score. There is no
Chromium to compare with any more.

What to know about it:

- **Codecs**: Firefox plays H.264 and AAC through the system's libavcodec,
  which is not in the GNOME runtime; the ffmpeg-full extension is not added
  yet. VP8, VP9, AV1, Opus and Vorbis play.
- **DRM**: Widevine is not shipped. On a machine with a GPU Firefox's switch
  for it is on and would fetch the module from Google when a site asks; that
  path is not tested.
- **GPU**: with a render node the private compositor and the browser use it;
  without one they draw on the CPU (`IRIS_GECKO_SOFTWARE=1` forces that). What
  CI verifies is the CPU path. The compositor's GPU (gles2) renderer could not
  be started on the CI runner (no render node), so Iris reads its output from
  shared memory (`ext-image-copy-capture`), not as a DMA-BUF.
- **Size**: Firefox is about 90 MB to download and 250 MB installed.
