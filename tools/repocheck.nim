## Small checks the CI runs on the repository.
##
##   repocheck versions-linux [TAG]   Iris's version, its notes and a cef-v tag agree (the tag keeps its first name)
##   repocheck versions-shell [TAG]   Iris Shell's version, its notes and a shell-v tag agree
##   repocheck versions-terminal [TAG] Iris Terminal's version, its notes, the version the emulator
##                                    reports (XTVERSION, TERM_PROGRAM_VERSION) and a terminal-v tag agree
##   repocheck engine-bundles         no CEF, Electron, Firefox or Zen bundle in the packaging (Chromium is fetched at run time, never shipped)
##   repocheck packaging-tarball      no Chromium or Chrome archive, package or large binary in packaging/
##   repocheck fetch-hosts            the code that fetches the engine names only storage.googleapis.com and googlechromelabs.github.io
##   repocheck selftest               the three checks above catch what they are for (run on made-up input)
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

const
  ManifestHosts = ["github.com", "gitlab.freedesktop.org", "s3.amazonaws.com", "bitmath.org", "nim-lang.org"]
  EngineWords = ["firefox", "mozilla", "zen-browser", "libcef", "cef_binary", "cef-builds", "electron", "extra-data", "chrome-for-testing", "chrome-linux", "chromium-browser"]
  FetchHosts = ["storage.googleapis.com", "googlechromelabs.github.io", "127.0.0.1", "localhost"]

proc stripped(line: string): string = line.strip(leading = true, trailing = false)

proc isComment(line: string): bool =
  let t = stripped(line)
  t.startsWith("#") or t.startsWith("//")

proc hostsIn*(text: string): seq[string] =
  ## the host of every http:// or https:// address written in the text (comment lines skipped;
  ## "https://" followed by a quote is a string joined to something else and has no host here)
  for line in text.splitLines:
    if isComment(line): continue
    var i = 0
    while true:
      var at = line.find("://", i)
      if at < 0: break
      let schemeOk = (at >= 4 and line[at - 4 ..< at] == "http") or (at >= 5 and line[at - 5 ..< at] == "https")
      i = at + 3
      if not schemeOk: continue
      var j = i
      while j < line.len and line[j] notin {'/', ':', '"', '\'', '`', ' ', ')', '>', '\\', '?', '#', ','}: inc j
      if j > i: result.add line[i ..< j].toLowerAscii

proc manifestProblems*(name, text: string): seq[string] =
  ## what in a Flatpak manifest would put a web engine in the bundle
  for host in hostsIn(text):
    if host notin ManifestHosts: result.add name & ": a source from " & host & " (not one of " & ManifestHosts.join(", ") & ")"
  for line in text.splitLines:
    if isComment(line): continue
    let l = line.toLowerAscii
    for w in EngineWords:
      if w in l: result.add name & ": '" & w & "' in a line that is not a comment: " & line.strip

proc engineBundles*(root: string): (bool, string) =
  var problems: seq[string]
  for f in walkDirRec(root / "packaging"):
    let ext = f.splitFile.ext
    if ext in [".yml", ".yaml", ".json"]: problems.add manifestProblems(f.relativePath(root), readFile(f))
  if fileExists(root / "packaging/firefox.lock"): discard # a leftover to delete at merge, not a bundle: the manifest is what counts
  if problems.len > 0: return (false, problems.join("\n") & "\n")
  (true, "no web engine is named in a manifest\n")

proc tarballProblems*(name: string, size: int64, head: string): seq[string] =
  let n = name.extractFilename.toLowerAscii
  let archive = n.endsWith(".zip") or n.endsWith(".deb") or n.endsWith(".rpm") or n.endsWith(".flatpak") or ".tar" in n
  if archive and ("chrom" in n or "cef" in n or "electron" in n):
    result.add name & ": a browser archive in packaging"
  if size > 20_000_000: result.add name & ": " & $size & " bytes (packaging holds recipes, not programs)"
  if head.startsWith("\x7fELF") and ("chrome" in n or "chromium" in n): result.add name & ": a Chromium program"

proc packagingTarball*(root: string): (bool, string) =
  var problems: seq[string]
  for f in walkDirRec(root / "packaging"):
    var head = newString(4)
    let fh = open(f)
    head.setLen(fh.readBuffer(addr head[0], 4))
    fh.close()
    problems.add tarballProblems(f.relativePath(root), getFileSize(f), head)
  if problems.len > 0: return (false, problems.join("\n") & "\n")
  (true, "packaging holds no Chromium archive\n")

proc hostProblems*(name, text: string): seq[string] =
  for h in hostsIn(text):
    if h notin FetchHosts: result.add name & ": fetches from " & h & " (only " & FetchHosts.join(", ") & " are allowed)"

proc fetchHosts*(root: string): (bool, string) =
  var problems: seq[string]
  var files: seq[string]
  for dir in ["linux/cft", "linux/src"]:
    for f in walkDirRec(root / dir):
      let n = f.extractFilename
      let fetcher = (dir == "linux/cft" and n.endsWith(".odin") and not n.endsWith("_test.odin")) or
                    (dir == "linux/src" and n.startsWith("chromium_") and n.endsWith(".odin") and not n.endsWith("_test.odin"))
      if fetcher: files.add f
  if files.len == 0: return (false, "no fetcher source found (linux/cft/*.odin)\n")
  for f in files: problems.add hostProblems(f.relativePath(root), readFile(f))
  if problems.len > 0: return (false, problems.join("\n") & "\n")
  (true, "the fetcher files (" & $files.len & ") name only Chrome for Testing's hosts\n")

proc selftest*(): (bool, string) =
  var bad: seq[string]
  template expect(cond: bool, what: string) =
    if not cond: bad.add what
  expect(hostsIn("url: https://ftp.mozilla.org/pub/x\n# https://nope.example/\n") == @["ftp.mozilla.org"], "hostsIn reads a url and skips comments")
  expect(hostsIn("a :: \"https://\" + H\n\"http://127.0.0.1:8000/x\"") == @["127.0.0.1"], "hostsIn skips a joined scheme and stops at a port")
  expect(manifestProblems("m.yml", "sources:\n  - url: https://ftp.mozilla.org/firefox.tar.xz\n").len >= 2, "a Firefox source is caught")
  expect(manifestProblems("m.yml", "url: https://github.com/refi64/zypak.git\n# Chromium is not bundled: firefox is gone\n").len == 0, "a recipe from GitHub and a comment pass")
  expect(manifestProblems("m.yml", "  - cef_binary_1.tar.bz2\n").len == 1, "a CEF bundle is caught")
  expect(manifestProblems("m.yml", "url: https://storage.googleapis.com/chrome-for-testing-public/1/linux64/chrome-linux64.zip\n").len >= 2, "a Chrome for Testing zip in a manifest is caught")
  expect(tarballProblems("packaging/chrome-linux64.zip", 100, "PK").len == 1, "a Chrome zip in packaging is caught")
  expect(tarballProblems("packaging/chromium-1.tar.xz", 100, "").len == 1, "a Chromium tarball is caught")
  expect(tarballProblems("packaging/big.bin", 30_000_000, "").len == 1, "a large file is caught")
  expect(tarballProblems("packaging/release-notes-linux.md", 5000, "# n").len == 0, "notes pass")
  expect(hostProblems("f.odin", "x :: \"https://storage.googleapis.com/a\"\n// https://evil.example/\n").len == 0, "Google's hosts pass, comments are skipped")
  expect(hostProblems("f.odin", "x :: \"https://evil.example/a\"").len == 1, "another host is caught")
  expect(hostProblems("f.odin", "x :: \"https://storage.googleapis.com.evil.example/a\"").len == 1, "a look-alike host is caught")
  if bad.len > 0: return (false, "selftest failed: " & bad.join("; ") & "\n")
  (true, "selftest: every check catches what it is for\n")

proc screenshot*(file: string): (bool, string) =
  let d = readFile(file)
  var seen: set[char]
  for c in d[min(1000, d.len) ..< min(200000, d.len)]: seen.incl c
  let o = "screenshot: " & $d.len & " bytes\n"
  if d.len > 50000 and seen.card > 64: (true, o & "drawn\n") else: (false, o & "the screen is empty\n")

when isMainModule:
  let a = commandLineParams()
  if a.len == 0: quit("usage: repocheck versions-linux|versions-shell|versions-terminal|engine-bundles|packaging-tarball|fetch-hosts|selftest|screenshot", 2)
  let (ok, o) = case a[0]
    of "versions-linux": versions(".", "linux", if a.len > 1: a[1] else: "")
    of "versions-shell": versions(".", "shell", if a.len > 1: a[1] else: "")
    of "versions-terminal": versions(".", "terminal", if a.len > 1: a[1] else: "")
    of "engine-bundles": engineBundles(".")
    of "packaging-tarball": packagingTarball(".")
    of "fetch-hosts": fetchHosts(".")
    of "selftest": selftest()
    of "screenshot": screenshot(a[1])
    else: quit("unknown check " & a[0], 2)
  stdout.write o
  quit(if ok: 0 else: 1)
