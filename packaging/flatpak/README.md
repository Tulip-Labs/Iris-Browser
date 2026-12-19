# The Flatpak

`io.github.tulip_labs.Iris.Cef.yml` builds Iris for Linux: sway and wlroots (the private
compositor), Iris's Rust core, iris-engine (Falkon's engine, `falkon/`) on the KDE 6.10
runtime with `io.qt.qtwebengine.BaseApp`, and the Odin interface (`linux/`).

    flatpak-builder --user --install-deps-from=flathub --install --force-clean build packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml
    flatpak run io.github.tulip_labs.Iris.Cef

The app id and the bundle's name keep their first names (`.Cef`) so installed copies find
their updates. Qt WebEngine's Chromium sandbox works inside Flatpak through the BaseApp's
own support for sandboxed subprocesses (no zypak); it needs only the session bus socket
every Flatpak has. CI (`.github/workflows/linux.yml`) builds the bundle, installs it and
loads a page in it; `release-cef.yml` publishes it.
