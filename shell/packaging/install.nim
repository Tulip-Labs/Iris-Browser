## Installs Iris Shell for you (no root): ~/.local/bin/iris-shell.
##   ./install            install (and replace a running shell)
##   ./install --remove   take it out of niri's settings, stop it, delete it
import std/[os, osproc, strutils]

let here = getAppDir()
let bin = getEnv("XDG_BIN_HOME", getHomeDir() / ".local/bin")
let target = bin / "iris-shell"

proc runIgnoring(cmd: string) = discard execCmd(cmd)

case (if paramCount() > 0: paramStr(1) else: "")
of "--remove":
  if fileExists(target):
    runIgnoring(quoteShell(target) & " --remove-niri")
    runIgnoring(quoteShell(target) & " --quit")
    removeFile target
    echo "Iris Shell removed from ", bin
  else:
    echo "Iris Shell is not installed in ", bin
of "":
  if not fileExists(here / "iris-shell"):
    quit("iris-shell is not next to install", 1)
  createDir bin
  # a new file, then a rename: a running shell keeps its old one until replaced
  copyFile(here / "iris-shell", target & ".new")
  setFilePermissions(target & ".new", {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead, fpGroupExec, fpOthersRead, fpOthersExec})
  moveFile(target & ".new", target)
  let (ver, _) = execCmdEx(quoteShell(target) & " --version")
  echo "Installed ", ver.strip, " in ", bin
  if bin notin getEnv("PATH").split(':'):
    echo "Add ", bin, " to your PATH (niri starts programs with it)."
  echo "Next: iris-shell --setup-niri   (then sign in again, or run: iris-shell &)"
else:
  quit("usage: ./install [--remove]", 2)
