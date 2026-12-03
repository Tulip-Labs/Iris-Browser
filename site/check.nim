## Checks the built website.
##
##   nim r site/check.nim OUT                   the files are there and the page uses them
##   nim r site/check.nim OUT --render SHOTS    also draws the page in headless Chrome (CHROME, default
##                                              google-chrome) at 390, 1024 and 1920 pixels wide, writes the
##                                              screenshots into SHOTS and checks them
##
## What the render checks, from what the page itself reports on its portrait box (data-cols,
## data-rows, data-ink: how many of the canvas's sampled pixels are not the background) and from
## the screenshots:
##   - the box has more columns on a bigger window, never fewer than 56 or more than 230, and
##     the rows keep the art's aspect
##   - the canvas is not blank (a few per cent of its pixels are drawn) and not a solid fill
##   - each screenshot is a PNG of the size asked for, with more than a few colours
##   - the picture moves (two screenshots a few seconds apart differ), and with reduced motion
##     (a copy of the site whose script is told so) it does not
##   - at night (a copy of the site whose script is told so) the page is dark and still drawn
import std/[os, osproc, strutils]

var failures: seq[string]
var report: seq[string]

proc fail(msg: string) =
  failures.add msg
  echo "FAIL: ", msg

proc note(msg: string) =
  report.add msg
  echo msg

proc text(file: string): string =
  if fileExists(file): readFile(file) else: ""

const EmDash = "\xE2\x80\x94"

proc checkFiles(outDir: string) =
  for f in ["index.html", "docs/index.html", "404.html", "style.css", "assets/site.js", "assets/portrait.js", "assets/iris.svg"]:
    let p = outDir / f
    if not fileExists(p): fail f & " is missing"
    elif getFileSize(p) == 0: fail f & " is empty"
    else: note f & ": " & $getFileSize(p) & " bytes"
    if EmDash in text(p): fail f & " has an em dash"
  if getFileSize(outDir / "assets/portrait.js") < 20000:
    fail "assets/portrait.js is too small to hold the art"
  let index = text(outDir / "index.html")
  for needle in ["<script src=\"assets/portrait.js\">", "id=\"portrait\"", "cdn.jsdelivr.net/npm/p5@1.11.2/lib/p5.min.js",
                 "integrity=\"sha384-", "crossorigin=\"anonymous\"", "rel=\"icon\" type=\"image/svg+xml\" href=\"assets/iris.svg\"",
                 "<img src=\"assets/iris.svg\""]:
    if needle notin index: fail "index.html does not have " & needle
  if index.find("assets/portrait.js") > index.find("p5.min.js") and index.find("p5.min.js") >= 0: discard
  else: fail "index.html must load p5 before portrait.js"
  for f in ["index.html", "docs/index.html", "404.html"]:
    if ".png" in text(outDir / f): fail f & " still refers to a PNG"
  for f in walkDirRec(outDir):
    if f.toLowerAscii.endsWith(".png") or f.toLowerAscii.endsWith(".jpg") or f.toLowerAscii.endsWith(".ico"):
      fail "the site holds a raster image: " & f

# ---------------------------------------------------------------- headless Chrome

let chromeBin = getEnv("CHROME", "google-chrome")
var profiles = 0

proc chrome(args: seq[string]): string =
  inc profiles
  let profile = getTempDir() / ("iris-site-chrome-" & $getCurrentProcessId() & "-" & $profiles)
  var cmd = @["timeout", "180", chromeBin, "--headless=new", "--no-sandbox", "--disable-gpu", "--disable-dev-shm-usage",
              "--hide-scrollbars", "--force-device-scale-factor=1", "--no-first-run", "--user-data-dir=" & profile]
  let (o, _) = execCmdEx(quoteShellCommand(cmd & args))
  removeDir profile
  o

proc attr(dom, name: string): int =
  ## a number from an attribute of the portrait box, or -1
  let at = dom.find("id=\"portrait\"")
  if at < 0: return -1
  let tag = dom[at ..< dom.find('>', at)]
  let k = tag.find(name & "=\"")
  if k < 0: return -1
  let s = k + name.len + 2
  try: parseInt(tag[s ..< tag.find('"', s)]) except ValueError: -1

proc pngSize(d: string): (int, int) =
  if d.len < 24 or d[0 ..< 4] != "\x89PNG": return (0, 0)
  proc be(i: int): int = (ord(d[i]) shl 24) or (ord(d[i + 1]) shl 16) or (ord(d[i + 2]) shl 8) or ord(d[i + 3])
  (be(16), be(20))

proc varied(d: string): int =
  var seen: set[char]
  for c in d[min(1000, d.len) ..< min(200000, d.len)]: seen.incl c
  seen.card

proc shot(site, file: string, w, h, budget: int) =
  discard chrome(@["--window-size=" & $w & "," & $h, "--virtual-time-budget=" & $budget, "--screenshot=" & file,
                   "file://" & absolutePath(site) / "index.html"])

proc dom(site: string, w, h, budget: int): string =
  chrome(@["--window-size=" & $w & "," & $h, "--virtual-time-budget=" & $budget, "--dump-dom",
           "file://" & absolutePath(site) / "index.html"])

proc variant(outDir, name, file, find, put: string): string =
  ## a copy of the site whose script file has `find` replaced: the way to ask for night or for less motion
  result = getTempDir() / ("iris-site-" & name & "-" & $getCurrentProcessId())
  removeDir result
  copyDir(outDir, result)
  let p = result / "assets" / file
  let s = readFile(p)
  if find notin s: fail file & " does not have " & find & " (for the " & name & " run)"
  writeFile(p, s.replace(find, put))

proc render(outDir, shots: string) =
  createDir shots
  let night = variant(outDir, "night", "site.js", "matchMedia('(prefers-color-scheme: dark)').matches", "true")
  let calm = variant(outDir, "calm", "portrait.js", "matchMedia('(prefers-reduced-motion: reduce)').matches", "true")
  var cols: seq[int]
  type Run = tuple[name: string, site: string, w, h: int]
  let runs: seq[Run] = @[("390", outDir, 390, 844), ("1024", outDir, 1024, 768), ("1920", outDir, 1920, 1080), ("night-1024", night, 1024, 768)]
  for r in runs:
    let d = dom(r.site, r.w, r.h, 6000)
    let c = attr(d, "data-cols")
    let rw = attr(d, "data-rows")
    let ink = attr(d, "data-ink")
    note "width " & r.name & ": columns " & $c & ", rows " & $rw & ", ink " & $ink & " per thousand"
    if c < 56 or c > 230: fail r.name & ": columns " & $c & " are not in 56..230 (the portrait did not draw?)"
    if rw < 1 or abs(rw - int(float(c) * 124 / 230 + 0.5)) > 1: fail r.name & ": rows " & $rw & " do not keep the art's aspect"
    if ink < 15: fail r.name & ": the canvas is blank (ink " & $ink & ")"
    if ink > 900: fail r.name & ": the canvas is a solid fill (ink " & $ink & ")"
    if r.name != "night-1024": cols.add c
    if r.name == "night-1024" and "data-theme=\"dark\"" notin d: fail "the night run is not dark"
    let f = shots / ("iris-site-" & r.name & ".png")
    shot(r.site, f, r.w, r.h, 6000)
    let png = text(f)
    let (pw, ph) = pngSize(png)
    note "screenshot " & r.name & ": " & $png.len & " bytes, " & $pw & " by " & $ph & ", " & $varied(png) & " byte values"
    if pw != r.w or ph != r.h: fail r.name & ": the screenshot is " & $pw & " by " & $ph & ", not " & $r.w & " by " & $r.h
    if png.len < 20000 or varied(png) < 64: fail r.name & ": the screenshot is empty"
  if cols.len == 3:
    if not (cols[0] < cols[1] and cols[1] < cols[2]): fail "the columns do not grow with the window: " & $cols
    else: note "columns grow with the window: " & $cols
  # it moves, and with less motion it does not
  for (name, site, moves) in [("motion", outDir, true), ("calm", calm, false)]:
    let a = shots / ("iris-site-" & name & "-a.png")
    let b = shots / ("iris-site-" & name & "-b.png")
    shot(site, a, 1024, 768, 5000)
    shot(site, b, 1024, 768, 9000)
    let same = text(a) == text(b) and text(a).len > 0
    note name & ": two screenshots four seconds apart are " & (if same: "the same" else: "different")
    if moves and same: fail "the portrait does not move"
    if not moves and not same: fail "the portrait moves with reduced motion"
  removeDir night
  removeDir calm

when isMainModule:
  let a = commandLineParams()
  if a.len == 0: quit("usage: check OUT [--render SHOTS]", 2)
  checkFiles(a[0])
  if a.len >= 3 and a[1] == "--render": render(a[0], a[2])
  if a.len >= 3: writeFile(a[2] / "report.txt", report.join("\n") & "\n" & (if failures.len > 0: "FAILED:\n" & failures.join("\n") & "\n" else: "all checks passed\n"))
  if failures.len > 0:
    echo failures.len, " check(s) failed"
    quit(1)
  echo "site checks passed"
