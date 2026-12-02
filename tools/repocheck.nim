## Small checks the CI runs on the repository.
##
##   repocheck versions-cef   [TAG]   Iris (Chromium)'s version, its notes and a cef-v tag agree
##   repocheck versions-shell [TAG]   Iris Shell's version, its notes and a shell-v tag agree
##   repocheck versions-terminal [TAG] Iris Terminal's version, its notes, the version the emulator
##                                    reports (XTVERSION, TERM_PROGRAM_VERSION) and a terminal-v tag agree
##   repocheck cef-pin [--print | --verify FILE]
##                                    packaging/cef_version.lock: write CEF_* to $GITHUB_ENV,
##                                    print them, or check FILE against the lock's checksums
##   repocheck screenshot FILE.png    the file is a drawn screen (not empty): size and variety of its bytes
## Run from the repository root.
import std/[os, osproc, strutils]
import miniregex

proc firstGroup(text, pattern: string): string =
  let (ok, m) = re(pattern, multiline = true).find(text)
  if ok: m.group(1) else: ""

proc versions*(root, what, tag: string): (bool, string) =
  var (file, constPat, notesFile, notesPat, label, prefix) = ("", "", "", "", "", "")
  if what == "cef":
    (file, constPat) = ("linux/src/version_cef.odin", r"^CEF_VERSION :: ""(.*)""$")
    (notesFile, notesPat, label, prefix) = ("packaging/release-notes-cef.md", r"^Iris \(Chromium\) ([0-9][0-9.]*):.*", "Iris (Chromium)", "cef-v")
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

proc lockValue(lock, key: string): string =
  for l in readFile(lock).splitLines:
    if l.startsWith(key & "="): return l[key.len + 1 .. ^1]

proc cefPin*(root: string, args: seq[string]): (bool, string) =
  let lock = root / "packaging/cef_version.lock"
  let (ver, sha1, sha256) = (lockValue(lock, "cef_version"), lockValue(lock, "sha1"), lockValue(lock, "sha256"))
  if not re(r"^[0-9]+\.[0-9]+\.[0-9]+\+g.*\+chromium-[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$").matchFull(ver):
    return (false, "cef_version.lock: bad cef_version '" & ver & "'\n")
  let name = "cef_binary_" & ver & "_linux64_minimal"
  let printed = "CEF_VERSION=" & ver & "\nCEF_TARBALL=" & name & "\nCEF_DIRNAME=" & name & "\nCEF_SHA1=" & sha1 & "\nCEF_SHA256=" & sha256 & "\n"
  if args.len > 0 and args[0] == "--verify":
    if args.len < 2: return (false, "file?\n")
    var o = ""
    for (tool, want, label) in [("sha1sum", sha1, "SHA-1"), ("sha256sum", sha256, "SHA-256")]:
      if want.len > 0:
        let (got, code) = execCmdEx(tool & " " & quoteShell(args[1]))
        if code != 0 or got.splitWhitespace[0] != want:
          return (false, "CEF tarball " & label & " differs from cef_version.lock\n")
        o.add args[1] & ": OK (" & label & ")\n"
    if sha1.len == 0 and sha256.len == 0:
      o.add "::warning::cef_version.lock has no checksums yet; the next cef-update run fills them in\n"
    return (true, o)
  if args.len > 0 and args[0] == "--print": return (true, printed)
  let env = getEnv("GITHUB_ENV")
  if env.len == 0: return (false, "run in CI, or use --print\n")
  let f = open(env, fmAppend)
  f.write printed
  f.close
  (true, "")

proc screenshot*(file: string): (bool, string) =
  let d = readFile(file)
  var seen: set[char]
  for c in d[min(1000, d.len) ..< min(200000, d.len)]: seen.incl c
  let o = "screenshot: " & $d.len & " bytes\n"
  if d.len > 50000 and seen.card > 64: (true, o & "drawn\n") else: (false, o & "the screen is empty\n")

when isMainModule:
  let a = commandLineParams()
  if a.len == 0: quit("usage: repocheck versions-cef|versions-shell|versions-terminal|cef-pin|screenshot", 2)
  let (ok, o) = case a[0]
    of "versions-cef": versions(".", "cef", if a.len > 1: a[1] else: "")
    of "versions-shell": versions(".", "shell", if a.len > 1: a[1] else: "")
    of "versions-terminal": versions(".", "terminal", if a.len > 1: a[1] else: "")
    of "cef-pin": cefPin(".", a[1 .. ^1])
    of "screenshot": screenshot(a[1])
    else: quit("unknown check " & a[0], 2)
  stdout.write o
  quit(if ok: 0 else: 1)
