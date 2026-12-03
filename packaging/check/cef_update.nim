## Keeps Iris (Chromium) on the newest stable CEF Spotify publishes.
##
##   cef_update latest [--index URL|FILE] [--lock FILE]
##       prints key=value lines (for $GITHUB_OUTPUT): update, major_bump,
##       version_changes, cef_version, chromium, name, sha1, current
##   cef_update apply --cef-version V --sha1 H --sha256 H [--root DIR]
##       writes the lock, the Flatpak manifest, the docs that name the build,
##       and bumps Iris (Chromium)'s own version and release notes
##
## Nim's standard library only (-d:ssl for the download). Nothing here touches
## .github/workflows: a workflow run with GITHUB_TOKEN may not change those
## files, so the pin lives in packaging/cef_version.lock and the workflows
## read it. Tests: cef_update_test.nim.
import std/[algorithm, httpclient, json, os, strutils, tables, times]
import ../../tools/miniregex

const IndexUrl* = "https://cef-builds.spotifycdn.com/index.json"

type
  Fail* = object of CatchableError
  CefVersion* = object
    cef*, hash*, chromium*: string
    major*: int
    key*: seq[int]
  Lock* = object
    version*, sha1*, sha256*: string

proc fail(msg: string) {.noreturn.} = raise newException(Fail, msg)

proc isHex(s: string, n: int): bool =
  s.len == n and s.allCharsInSet({'0'..'9', 'a'..'f'})

proc parseCefVersion*(v: string): CefVersion =
  let (ok, m) = re(r"^(\d+\.\d+\.\d+)\+g([0-9a-f]+)\+chromium-(\d+)\.(\d+)\.(\d+)\.(\d+)$").find(v)
  if not ok: fail("not a CEF version: '" & v & "'")
  result.cef = m.group(1)
  result.hash = m.group(2)
  result.major = parseInt(m.group(3))
  result.chromium = [m.group(3), m.group(4), m.group(5), m.group(6)].join(".")
  for i in 3 .. 6: result.key.add parseInt(m.group(i))
  for x in m.group(1).split('.'): result.key.add parseInt(x)

proc cmpKey(a, b: seq[int]): int =
  for i in 0 ..< min(a.len, b.len):
    if a[i] != b[i]: return cmp(a[i], b[i])
  cmp(a.len, b.len)

proc readLock*(path: string): Lock =
  for line in readFile(path).splitLines:
    let l = line.strip
    if l.len > 0 and not l.startsWith("#") and '=' in l:
      let kv = l.split('=', 1)
      case kv[0].strip
      of "cef_version": result.version = kv[1].strip
      of "sha1": result.sha1 = kv[1].strip
      of "sha256": result.sha256 = kv[1].strip
      else: discard
  if result.version.len == 0: fail(path & " has no cef_version")
  discard parseCefVersion(result.version)

proc loadIndex(src: string): JsonNode =
  if src.startsWith("http"):
    let c = newHttpClient(timeout = 60000)
    defer: c.close()
    parseJson(c.getContent(src))
  else: parseJson(readFile(src))

proc tarballName*(v: string): string = "cef_binary_" & v & "_linux64_minimal"

type Pick = tuple[p: CefVersion, ver, sha1: string]

proc newest(index: JsonNode): Table[int, Pick] =
  ## the newest stable linux64 build that has a minimal tarball, per Chromium major
  if index.kind != JObject or not index.hasKey("linux64") or index["linux64"].kind != JObject or
     not index["linux64"].hasKey("versions"):
    fail("index.json has no linux64.versions: its format changed")
  for v in index["linux64"]["versions"]:
    if v{"channel"}.getStr != "stable": continue
    var p: CefVersion
    try: p = parseCefVersion(v{"cef_version"}.getStr)
    except Fail: continue
    var sha1 = ""
    var name = ""
    var found = false
    for f in v{"files"}:
      if f{"type"}.getStr == "minimal":
        found = true
        sha1 = f{"sha1"}.getStr
        name = f{"name"}.getStr
        break
    if not found or not isHex(sha1, 40): continue
    if name != tarballName(v["cef_version"].getStr) & ".tar.bz2": continue
    if p.major notin result or cmpKey(p.key, result[p.major].p.key) > 0:
      result[p.major] = (p, v["cef_version"].getStr, sha1)

proc latest*(index, lock: string): seq[(string, string)] =
  let lk = readLock(lock)
  let cur = parseCefVersion(lk.version)
  let best = newest(loadIndex(index))
  if best.len == 0: fail("no stable linux64 minimal build in the index")
  var top = 0
  for k in best.keys: top = max(top, k)
  # a patch of the major Iris is on is taken on its own; a newer major is
  # taken too, but its pull request waits for a person
  let (p, ver, sha1) = best[top]
  let sameMajor = p.major == cur.major
  let newer = cmpKey(p.key, cur.key) > 0
  let fill = ver == lk.version and (lk.sha1.len == 0 or lk.sha256.len == 0)
  let changed = ver == lk.version and lk.sha1.len > 0 and lk.sha1 != sha1
  @[("update", $(newer or fill or changed)), ("major_bump", $(newer and not sameMajor)),
    ("version_changes", $(newer or changed)), ("cef_version", ver), ("chromium", p.chromium),
    ("name", tarballName(ver) & ".tar.bz2"), ("sha1", sha1), ("current", lk.version)]

proc subOnce(text: string, rx: Regex, repl: proc(m: Match): string, what: string): string =
  let (r, n) = rx.subOnce(text, repl)
  if n != 1: fail(what & ": pattern not found")
  r

proc replaceFirst(s, a, b: string): string =
  let i = s.find(a)
  if i < 0: s else: s[0 ..< i] & b & s[i + a.len .. ^1]

proc bumpPatch(v: string): string =
  let p = v.split('.')
  p[0] & "." & p[1] & "." & $(parseInt(p[2]) + 1)

proc apply*(root, cefVersion, sha1, sha256: string): string =
  ## returns the new Iris (Chromium) version, or "" when the build did not change
  let lockp = root / "packaging/cef_version.lock"
  let old = readLock(lockp)
  let new = parseCefVersion(cefVersion)
  let oldP = parseCefVersion(old.version)
  if not isHex(sha1, 40) or not isHex(sha256, 64): fail("sha1 is 40 hex digits and sha256 is 64")
  # the lock
  var text = readFile(lockp)
  for (key0, val0) in [("cef_version", cefVersion), ("sha1", sha1), ("sha256", sha256)]:
    let key = key0
    let val = val0
    text = subOnce(text, re("^" & key & "=.*$", multiline = true), proc(m: Match): string = key & "=" & val, "lock " & key)
  writeFile(lockp, text)
  # the Flatpak manifest: the CEF source's url and checksum (not Odin's), and its header comment
  let mp = root / "packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml"
  var mt = readFile(mp)
  mt = subOnce(mt, re(r"(url: https://cef-builds\.spotifycdn\.com/)cef_binary_\S+?(\n(?: *#.*\n)*? *sha256: )[0-9a-f]{64}"),
    proc(x: Match): string = x.group(1) & tarballName(cefVersion) & ".tar.bz2" & x.group(2) & sha256, "manifest source")
  mt = subOnce(mt, re(r"CEF \d+\.\d+\.\d+ \(Chromium [\d.]+\)"),
    proc(x: Match): string = "CEF " & new.cef & " (Chromium " & new.chromium & ")", "manifest comment")
  writeFile(mp, mt)
  # the docs that name the build (best effort: a missing phrase is not an error)
  let readme = root / "packaging/flatpak/README.md"
  if fileExists(readme):
    var t = readFile(readme)
    t = t.replace(tarballName(old.version), tarballName(cefVersion))
    t = t.replace(oldP.cef, new.cef).replace(oldP.chromium, new.chromium)
    writeFile(readme, t)
  # Iris (Chromium)'s own version and notes, when the build itself changed
  if cefVersion != old.version:
    let vp = root / "linux/src/version_cef.odin"
    let v = readFile(vp)
    let (ok, cur) = re(r"^CEF_VERSION :: ""(\d+\.\d+\.\d+)""", multiline = true).find(v)
    if not ok: fail("no CEF_VERSION in version_cef.odin")
    let nv = bumpPatch(cur.group(1))
    writeFile(vp, v.replaceFirst("CEF_VERSION :: \"" & cur.group(1) & "\"", "CEF_VERSION :: \"" & nv & "\""))
    let np = root / "packaging/release-notes-cef.md"
    let major = if new.major == oldP.major: "" else: " (a new Chromium major, " & $new.major & ")"
    let entry = "Iris (Chromium) " & nv & ": Chromium " & new.chromium & major & ".\n\n" &
      "- Chromium updated from " & oldP.chromium & " to " & new.chromium & " (CEF " & new.cef & "), with the fixes Chromium shipped in it: see the Chrome Releases blog (chromereleases.googleblog.com). Checked and published automatically.\n\n" &
      "**Install**\n- `flatpak install --user --reinstall Iris-Cef-x86_64.flatpak`\n\n---\n\n"
    writeFile(np, entry & readFile(np))
    # the release in the app's metadata (software centres list it)
    let mi = root / "packaging/linux/io.github.tulip_labs.Iris.metainfo.xml"
    if fileExists(mi):
      let m = readFile(mi)
      if ("<release version=\"" & nv & "\"") notin m:
        writeFile(mi, m.replace("<releases>\n", "<releases>\n    <release version=\"" & nv & "\" date=\"" &
          now().utc.format("yyyy-MM-dd") & "\"/>\n"))
    return nv

when isMainModule:
  var args = commandLineParams()
  if args.len == 0: quit("usage: cef_update latest|apply ...", 2)
  let cmd = args[0]
  var opts: Table[string, string]
  var i = 1
  while i + 1 < args.len:
    opts[args[i]] = args[i + 1]
    i += 2
  try:
    case cmd
    of "latest":
      for (k, v) in latest(opts.getOrDefault("--index", IndexUrl), opts.getOrDefault("--lock", "packaging/cef_version.lock")):
        echo k, "=", v.toLowerAscii
    of "apply":
      for need in ["--cef-version", "--sha1", "--sha256"]:
        if need notin opts: quit("apply needs " & need, 2)
      let nv = apply(opts.getOrDefault("--root", "."), opts["--cef-version"], opts["--sha1"], opts["--sha256"])
      if nv.len > 0: echo "version=", nv
    else: quit("unknown command " & cmd, 2)
  except Fail as e:
    stderr.writeLine e.msg
    quit(1)
