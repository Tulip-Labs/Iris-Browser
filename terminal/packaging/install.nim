## Installs Iris Terminal for you (no root): ~/.local/bin/iris-terminal, its
## launcher entry and its icon. Works on Fedora Silverblue and Kinoite as it
## is: nothing is layered, nothing goes outside your home folder.
##   ./install            install
##   ./install --remove   undo --setup-niri and --setup-zsh, delete it all
import std/[os, osproc, strutils]

const App = "io.github.tulip_labs.IrisTerminal"
let here = getAppDir()
let bin = getEnv("XDG_BIN_HOME", getHomeDir() / ".local/bin")
let data = getEnv("XDG_DATA_HOME", getHomeDir() / ".local/share")
let target = bin / "iris-terminal"
let desktop = data / "applications" / (App & ".desktop")
let icon = data / "icons/hicolor/scalable/apps" / (App & ".svg")

proc runIgnoring(cmd: string) = discard execCmd(cmd)

proc updateDesktopDatabase() =
  if findExe("update-desktop-database").len > 0:
    runIgnoring("update-desktop-database " & quoteShell(data / "applications") & " >/dev/null 2>&1")

case (if paramCount() > 0: paramStr(1) else: "")
of "--remove":
  if fileExists(target):
    runIgnoring(quoteShell(target) & " --remove-niri")
    runIgnoring(quoteShell(target) & " --remove-zsh")
  removeFile target
  removeFile desktop
  removeFile icon
  updateDesktopDatabase()
  echo "Iris Terminal removed from ", bin, " (your settings in ~/.config/iris-terminal are kept)"
of "":
  if not fileExists(here / "iris-terminal"):
    quit("iris-terminal is not next to install", 1)
  createDir bin
  createDir(data / "applications")
  createDir(data / "icons/hicolor/scalable/apps")
  # a new file, then a rename: a running terminal keeps its old one
  copyFile(here / "iris-terminal", target & ".new")
  setFilePermissions(target & ".new", {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead, fpGroupExec, fpOthersRead, fpOthersExec})
  moveFile(target & ".new", target)
  copyFile(here / (App & ".svg"), icon)
  setFilePermissions(icon, {fpUserRead, fpUserWrite, fpGroupRead, fpOthersRead})
  var entry: seq[string]
  for l in readFile(here / (App & ".desktop")).splitLines:
    entry.add(if l.startsWith("Exec=iris-terminal"): "Exec=" & target & l["Exec=iris-terminal".len .. ^1] else: l)
  writeFile(desktop, entry.join("\n"))
  setFilePermissions(desktop, {fpUserRead, fpUserWrite, fpGroupRead, fpOthersRead})
  updateDesktopDatabase()
  let (ver, _) = execCmdEx(quoteShell(target) & " --version")
  echo "Installed ", ver.strip, " in ", bin
  if bin notin getEnv("PATH").split(':'):
    echo "Add ", bin, " to your PATH (niri starts programs with it)."
  echo "Next: iris-terminal --setup-niri   (rounded glass, blur on niri 26.04+)"
  echo "      iris-terminal --setup-zsh    (the refined zsh)"
  echo "      iris-terminal --install-fonts   (MesloLGS NF, if you want the prompt's symbols)"
else:
  quit("usage: ./install [--remove]", 2)
