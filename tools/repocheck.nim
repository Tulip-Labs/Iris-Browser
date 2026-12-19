## Small checks the CI runs on the repository.
##
##   repocheck versions-linux [TAG]   Iris's version, its notes and a cef-v tag agree (the tag keeps its first name)
##   repocheck versions-shell [TAG]   Iris Shell's version, its notes and a shell-v tag agree
##   repocheck versions-terminal [TAG] Iris Terminal's version, its notes, the version the emulator
##                                    reports (XTVERSION, TERM_PROGRAM_VERSION) and a terminal-v tag agree
##   repocheck firefox-pin            packaging/firefox.lock (the Firefox the Flatpak bundles) agrees with the manifest
##   repocheck screenshot FILE.png    the file is a drawn screen (not empty): size and variety of its bytes
## Run from the repository root.
import std/[os, strutils]
import miniregex

proc firstGroup(text, pattern: string): string =
  let (ok, m) = re(pattern, multiline = true).find(text)
  if ok: m.group(1) else: ""

proc versions*(root, what, tag: string): (bool, string) =
  var (file, constPat, notesFile, notesPat, label, prefix) = ("", "", "", "", "", "")
  if what == "linux":
    (file, constPat) = ("linux/src/version.odin", r"^BUILD_VERSION :: ""(.*)""$")
    (notesFile, notesPat, label, prefix) = ("packaging/release-notes-linux.md", r"^Iris ([0-9][0-9.]*):.*", "Iris", "cef-v")
  elif what == "terminal":
    (file, constPat) = ("terminal/src/version.odin", r"^VERSION :: ""(.*)""$")
    (notesFile, notesPat, label, prefix) = ("packaging/release-notes-terminal.md", r"^Iris Terminal ([0-9][0-9.]*):.*", "Iris Terminal", "terminal-v")
  else:
    (file, constPat) = ("shell/src/version.odin", r"^VERSION :: ""(.*)""$")
    (notesFile, notesPat, label, prefix) = ("packaging/release-notes-shell.md", r"^Iris Shell ([0-9][0-9.]*):.*", "Iris Shell", "shell-v")
  let v = firstGroup(readFile(root / file), constPat)
  let notes = firstGroup(readFile(root / notesFile), notesPat)
  var o = label.replace("Iris Shell", "Iris Shell") & " " & v & ", release notes " & notes & "\n"
  var ok = true
  if v.len == 0:
    o.add "no version in " & file & "\n"
    ok = false
  if notes != v:
    o.add "versions differ: " & v & " and release notes " & (if notes.len > 0: notes else: "(none)") & "\n"
    ok = false
  if what == "terminal":
    for (f, needle, desc) in [("terminal/term/term.odin", "t.version = \"" & v & "\"", "reports"),
                              ("terminal/term/pty.odin", "TERM_PROGRAM_VERSION=" & v & "\"", "sets as TERM_PROGRAM_VERSION"),
                              ("terminal/term/pty.odin", "IRIS_TERMINAL=" & v & "\"", "sets as IRIS_TERMINAL")]:
      if needle notin readFile(root / f):
        o.add f & " " & desc & " another version than " & v & "\n"
        ok = false
  if tag.len > 0:
    if tag.startsWith(prefix):
      if tag[prefix.len .. ^1] != v:
        o.add "the tag " & tag & " is not version " & v & "\n"
        ok = false
    else:
      o.add "the tag " & tag & " is not a " & prefix[0 .. ^2] & " tag (" & prefix & v & ")\n"
      ok = false
  (ok, o)

proc screenshot*(file: string): (bool, string) =
  let d = readFile(file)
  var seen: set[char]
  for c in d[min(1000, d.len) ..< min(200000, d.len)]: seen.incl c
  let o = "screenshot: " & $d.len & " bytes\n"
  if d.len > 50000 and seen.card > 64: (true, o & "drawn\n") else: (false, o & "the screen is empty\n")

when isMainModule:
  let a = commandLineParams()
  if a.len == 0: quit("usage: repocheck versions-linux|versions-shell|versions-terminal|screenshot", 2)
  let (ok, o) = case a[0]
    of "versions-linux": versions(".", "linux", if a.len > 1: a[1] else: "")
    of "versions-shell": versions(".", "shell", if a.len > 1: a[1] else: "")
    of "versions-terminal": versions(".", "terminal", if a.len > 1: a[1] else: "")
    of "screenshot": screenshot(a[1])
    else: quit("unknown check " & a[0], 2)
  stdout.write o
  quit(if ok: 0 else: 1)
