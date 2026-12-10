## Checks the built website.
##
##   nim r site/check.nim OUT                   the files are there and the page uses them
##   nim r site/check.nim OUT --render SHOTS    also opens the page in headless Chrome (CHROME, default
##                                              google-chrome), drives it through the DevTools protocol and
##                                              writes screenshots and a report into SHOTS
##
## What the files check: the pages and the stylesheet are there and have no em dash; there is no
## dark mode anywhere (no prefers-color-scheme, no dark theme, color-scheme is light); each of the
## eight themes has its variables and its button; and each of the eight poses rasterises (pure
## ASCII, something drawn and not a solid block, the rainbow's bands showing, no two poses alike)
## at three sizes, with the same code the page runs (site/irisart.nim).
##
## What the render checks. The page reports on its portrait box (data-pose, data-cols, data-rows,
## data-frame, data-ink: how many of the canvas's sampled pixels are drawn on); the rest is read
## from the page and its canvas.
##   - at 390, 1024 and 1920 pixels wide: the box has more columns on a bigger window (never
##     fewer than 56 or more than 200), the rows keep the figure's aspect, the canvas is not blank
##     and not a solid fill, and the page does not scroll sideways
##   - each of the eight themes (?theme=NAME), with the browser asking for dark: the page is
##     light (white ground, dark text, color-scheme light), the theme's button is pressed, the
##     portrait is in the theme's pose, and the eight portraits are eight different pictures
##   - a click on a theme button changes the theme and the pose with no reload
##   - the window changes size without a reload and the portrait is laid out again
##   - the picture moves, the pointer turns characters gold, a click scrambles characters, and it
##     sleeps (no frames) while it is scrolled out of view and wakes when it comes back
##   - with prefers-reduced-motion it draws once and does not move
import std/[base64, httpclient, json, net, os, osproc, random, strformat, strutils]
import irisart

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
  let p5at = index.find("p5.min.js")
  if p5at < 0 or index.find("assets/portrait.js") < p5at: fail "index.html must load p5 before portrait.js"
  for f in ["index.html", "docs/index.html", "404.html"]:
    if ".png" in text(outDir / f): fail f & " still refers to a PNG"
  for f in walkDirRec(outDir):
    let l = f.toLowerAscii
    if l.endsWith(".png") or l.endsWith(".jpg") or l.endsWith(".ico"): fail "the site holds a raster image: " & f
  # no dark mode: not in the stylesheet, not in the pages
  let css = text(outDir / "style.css")
  for bad in ["prefers-color-scheme", "data-theme=\"dark\"", "color-scheme: light dark", "color-scheme: dark", "#110607"]:
    if bad in css: fail "style.css has dark mode (" & bad & ")"
  for f in ["index.html", "docs/index.html", "404.html"]:
    let t = text(outDir / f)
    for bad in ["prefers-color-scheme", "data-theme=\"dark\"", "Night", "Day ]"]:
      if bad in t: fail f & " has dark mode (" & bad & ")"
    if "<html lang=\"en\" data-theme=\"dawn\">" notin t: fail f & " does not start in the dawn theme"
    if "name=\"color-scheme\" content=\"light\"" notin t: fail f & " does not say it is light only"
  if "color-scheme: light;" notin css: fail "style.css does not say color-scheme: light"
  for t in Themes:
    if "html[data-theme=\"" & t.name & "\"]" notin css: fail "style.css has no variables for the theme " & t.name
    if "--wash:" notin css: fail "style.css has no gradient colour"
    for f in ["index.html", "docs/index.html", "404.html"]:
      if "data-pick=\"" & t.name & "\"" notin text(outDir / f): fail f & " has no button for the theme " & t.name

proc checkPoses() =
  ## each pose rasterises at three sizes, by the code the page runs
  var seen: seq[string]
  for pi in 0 ..< Poses.len:
    var at64 = ""
    for cols in [36, 64, 110]:
      let g = rasterise(pi, cols, mMixed)
      let id = Poses[pi].id
      if g.rows != rowsFor(cols) or g.cells.len != cols * g.rows: fail &"{id} at {cols}: the grid is {g.cols} by {g.rows}"
      var ink, dense, bad = 0
      var bands: array[7, bool]
      for c in g.cells:
        if ord(c.ch) < 32 or ord(c.ch) > 126: inc bad
        if c.ch != ' ':
          inc ink
          if c.slot >= SlotBody: bands[c.slot - SlotBody] = true
        if c.d >= 8: inc dense
      var nb = 0
      for b in bands:
        if b: inc nb
      note &"pose {id} at {cols} columns: {g.rows} rows, {ink * 100 div g.cells.len}% of the cells have a character, {dense * 100 div g.cells.len}% are dense, {nb} bands show"
      if bad > 0: fail &"{id} at {cols}: {bad} characters are not printable ASCII"
      if ink * 100 < g.cells.len * 6 or ink * 100 > g.cells.len * 90: fail &"{id} at {cols}: {ink} of {g.cells.len} cells have a character (empty or solid)"
      if dense * 2 > g.cells.len: fail &"{id} at {cols}: {dense} of {g.cells.len} cells are dense (a solid block)"
      if nb < (if cols >= 64: 5 else: 3): fail &"{id} at {cols}: only {nb} bands of the rainbow show"
      if cols == 64: at64 = toText(g)
    if at64 in seen: fail &"{Poses[pi].id} is the same picture as an earlier pose"
    seen.add at64

# ---------------------------------------------------------------- DevTools: a WebSocket and a few calls

proc recvSome(s: Socket, maxLen: int): string =
  var buf = newString(maxLen)
  let n = s.recv(addr buf[0], maxLen)
  if n <= 0: "" else: buf[0 ..< n]

type WebSocket = object
  sock: Socket
  buf: string

proc readN(w: var WebSocket, n: int): string =
  while w.buf.len < n:
    let chunk = w.sock.recvSome(65536)
    if chunk.len == 0: raise newException(IOError, "DevTools closed the connection")
    w.buf.add chunk
  result = w.buf[0 ..< n]
  w.buf = w.buf[n .. ^1]

proc connect(url: string): WebSocket =
  doAssert url.startsWith("ws://")
  let rest = url[5 .. ^1]
  let slash = rest.find('/')
  let hostport = rest[0 ..< slash]
  let path = rest[slash + 1 .. ^1]
  let colon = hostport.find(':')
  let host = hostport[0 ..< colon]
  let port = if colon >= 0: parseInt(hostport[colon + 1 .. ^1]) else: 80
  result.sock = newSocket(buffered = false)
  result.sock.connect(host, Port(port), timeout = 60000)
  var raw = newString(16)
  for i in 0 ..< 16: raw[i] = char(rand(255))
  result.sock.send(&"GET /{path} HTTP/1.1\r\nHost: {hostport}\r\nUpgrade: websocket\r\n" &
    &"Connection: Upgrade\r\nSec-WebSocket-Key: {encode(raw)}\r\nSec-WebSocket-Version: 13\r\n\r\n")
  var head = ""
  while "\r\n\r\n" notin head:
    let chunk = result.sock.recvSome(4096)
    if chunk.len == 0: raise newException(IOError, "DevTools closed the connection during the handshake")
    head.add chunk
  let cut = head.find("\r\n\r\n")
  result.buf = head[cut + 4 .. ^1]
  if " 101 " notin head[0 ..< head.find("\r\n")]:
    raise newException(IOError, "DevTools refused the WebSocket: " & head)

proc send(w: var WebSocket, text: string) =
  let n = text.len
  var hdr = "\x81"
  if n < 126: hdr.add char(0x80 or n)
  elif n < 65536:
    hdr.add char(0x80 or 126)
    hdr.add char(n shr 8)
    hdr.add char(n and 255)
  else:
    hdr.add char(0x80 or 127)
    for i in countdown(7, 0): hdr.add char((n shr (8 * i)) and 255)
  var mask = newString(4)
  for i in 0 ..< 4: mask[i] = char(rand(255))
  var body = newString(n)
  for i in 0 ..< n: body[i] = char(byte(text[i]) xor byte(mask[i mod 4]))
  w.sock.send(hdr & mask & body)

proc recv(w: var WebSocket): string =
  while true:
    let h = w.readN(2)
    let (b0, b1) = (byte(h[0]), byte(h[1]))
    var n = int(b1 and 0x7F)
    if n == 126:
      let x = w.readN(2)
      n = (int(byte(x[0])) shl 8) or int(byte(x[1]))
    elif n == 127:
      let x = w.readN(8)
      n = 0
      for c in x: n = (n shl 8) or int(byte(c))
    let payload = w.readN(n)
    let op = b0 and 0x0F
    if op == 0x8: raise newException(IOError, "DevTools closed the WebSocket")
    if op in {0x9'u8, 0xA'u8}: continue
    result.add payload
    if (b0 and 0x80) != 0: return

type DevTools = object
  ws: WebSocket
  nextId: int

proc call(d: var DevTools, meth: string, params: JsonNode = newJObject()): JsonNode =
  inc d.nextId
  d.ws.send($(%*{"id": d.nextId, "method": meth, "params": params}))
  while true:
    let m = parseJson(d.ws.recv())
    if m{"id"}.getInt == d.nextId:
      if m.hasKey("error"): raise newException(IOError, meth & ": " & $m["error"])
      return if m.hasKey("result"): m["result"] else: newJObject()

proc js(d: var DevTools, expr: string): JsonNode =
  let r = d.call("Runtime.evaluate", %*{"expression": expr, "returnByValue": true})
  if r.hasKey("exceptionDetails"): raise newException(IOError, "the page's script failed: " & $r["exceptionDetails"])
  r{"result"}{"value"}

proc waitUntil(d: var DevTools, expr: string, seconds: int): bool =
  for _ in 0 ..< seconds * 5:
    let v = d.js(expr)
    if v != nil and v.kind == JBool and v.getBool: return true
    sleep 200
  false

# ---------------------------------------------------------------- the page

const InfoJs = """(() => {
  const b = document.getElementById('portrait'), c = b && b.querySelector('canvas');
  const n = a => b ? parseInt(b.getAttribute(a) || '-1') : -1;
  const px = e => (getComputedStyle(e).backgroundColor.match(/[0-9.]+/g) || [0, 0, 0]).slice(0, 3).map(Number);
  const fg = (getComputedStyle(document.body).color.match(/[0-9.]+/g) || [255, 255, 255]).slice(0, 3).map(Number);
  const pk = document.querySelector('.pick[aria-pressed="true"]');
  return {pose: b ? b.getAttribute('data-pose') : null, bg: px(document.documentElement), fg: fg, scheme: getComputedStyle(document.documentElement).colorScheme,
    pressed: pk ? pk.getAttribute('data-pick') : null, saved: (() => { try { return localStorage.getItem('iris-theme'); } catch (e) { return null; } })(),
    vw: innerWidth, vh: innerHeight, box: b ? b.clientWidth : -1, cols: n('data-cols'), rows: n('data-rows'),
    ink: n('data-ink'), frame: n('data-frame'), cw: c ? c.width : -1, ch: c ? c.height : -1,
    scrollW: document.documentElement.scrollWidth, scrollH: document.documentElement.scrollHeight,
    theme: document.documentElement.getAttribute('data-theme'), live: b ? b.classList.contains('is-live') : false};
})()"""

const StateJs = """(() => { const b = document.getElementById('portrait'); return {gold: parseInt(b.getAttribute('data-gold') || '-1'), ring: parseInt(b.getAttribute('data-ring') || '-1')}; })()"""

const ReadyJs = "(() => { const b = document.getElementById('portrait'); return !!b && b.getAttribute('data-ink') !== null; })()"

proc info(d: var DevTools): JsonNode = d.js(InfoJs)

proc boxClip(d: var DevTools): JsonNode =
  ## the portrait box in the window, after scrolling it to the middle
  let v = d.js("(() => { const b = document.getElementById('portrait'); b.scrollIntoView({block: 'center'}); const r = b.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; })()")
  %*{"x": v[0].getFloat, "y": v[1].getFloat, "width": v[2].getFloat, "height": v[3].getFloat, "scale": 1}

proc screenshot(d: var DevTools, file: string, clip: JsonNode = nil, beyond = false) =
  var p = %*{"format": "png"}
  if clip != nil: p["clip"] = clip
  if beyond: p["captureBeyondViewport"] = %true
  writeFile(file, decode(d.call("Page.captureScreenshot", p){"data"}.getStr))

proc visit(d: var DevTools, url: string, w, h: int, dark, calm: bool): JsonNode =
  discard d.call("Emulation.setDeviceMetricsOverride", %*{"width": w, "height": h, "deviceScaleFactor": 1, "mobile": false})
  discard d.call("Emulation.setEmulatedMedia", %*{"features": [
    {"name": "prefers-color-scheme", "value": if dark: "dark" else: "light"},
    {"name": "prefers-reduced-motion", "value": if calm: "reduce" else: "no-preference"}]})
  discard d.call("Page.navigate", %*{"url": "about:blank"})
  sleep 300
  discard d.call("Page.navigate", %*{"url": url})
  sleep 500
  if not d.waitUntil(ReadyJs, 40): fail &"{w} by {h}: the portrait did not draw in 40 seconds (did p5 load?)"
  d.info()

proc mouse(d: var DevTools, kind: string, x, y: float) =
  let pressed = kind == "mousePressed"
  discard d.call("Input.dispatchMouseEvent", %*{"type": kind, "x": x, "y": y, "button": (if kind == "mouseMoved": "none" else: "left"),
                                                "buttons": (if pressed: 1 else: 0), "clickCount": (if kind == "mouseMoved": 0 else: 1)})

proc frame(d: var DevTools): int = d.info(){"frame"}.getInt

var shots_dir = ""

proc render(outDir, shots: string) =
  shots_dir = shots
  createDir shots
  randomize()
  let chromeBin = findExe(getEnv("CHROME", "google-chrome"))
  if chromeBin.len == 0:
    fail "Chrome is not installed"
    return
  let profile = getTempDir() / ("iris-site-chrome-" & $getCurrentProcessId())
  createDir profile
  var port = 0
  block:
    let s = newSocket()
    s.bindAddr(Port(0), "127.0.0.1")
    port = int(s.getLocalAddr()[1])
    s.close()
  let proc0 = startProcess(chromeBin, args = ["--headless=new", &"--remote-debugging-port={port}", &"--user-data-dir={profile}",
    "--window-size=1280,900", "--no-first-run", "--no-default-browser-check", "--no-sandbox", "--disable-dev-shm-usage",
    "--disable-extensions", "--disable-background-networking", "--disable-renderer-backgrounding",
    "--disable-background-timer-throttling", "--disable-backgrounding-occluded-windows", "about:blank"], options = {})
  defer:
    try:
      proc0.terminate()
      if proc0.waitForExit(10000) < 0: proc0.kill()
    except OSError: discard
    proc0.close()
    removeDir profile
  var wsUrl = ""
  for _ in 0 ..< 150:
    try:
      let c = newHttpClient(timeout = 2000)
      let t = parseJson(c.getContent(&"http://127.0.0.1:{port}/json/list"))
      c.close()
      for x in t:
        if x{"type"}.getStr == "page":
          wsUrl = x["webSocketDebuggerUrl"].getStr
          break
      if wsUrl.len > 0: break
    except CatchableError: discard
    sleep 200
  if wsUrl.len == 0:
    fail "Chrome's DevTools did not answer"
    return
  var d = DevTools(ws: connect(wsUrl))
  note "Chrome " & d.call("Browser.getVersion"){"product"}.getStr("?")
  let url = "file://" & absolutePath(outDir) / "index.html"

  proc shape(name: string, i: JsonNode, w: int) =
    let vw = i{"vw"}.getInt
    let box = i{"box"}.getInt
    let cw = i{"cw"}.getInt
    let ch = i{"ch"}.getInt
    let cols = i{"cols"}.getInt
    let rows = i{"rows"}.getInt
    let ink = i{"ink"}.getInt
    let scrollW = i{"scrollW"}.getInt
    let fr = i{"frame"}.getInt
    note &"{name}: window {vw} wide, box {box} px, canvas {cw} by {ch}, {cols} columns by {rows} rows, ink {ink} per thousand, page {scrollW} wide, frame {fr}"
    if vw != w: fail &"{name}: the window is {vw} wide, not {w}"
    if not i{"live"}.getBool: fail &"{name}: the portrait box was never made live"
    if cols < 56 or cols > 200: fail &"{name}: {cols} columns are not in 56..200 (did the portrait draw?)"
    if rows < 1 or abs(rows - rowsFor(cols)) > 1: fail &"{name}: {rows} rows do not keep the figure's aspect with {cols} columns"
    if ink < 15: fail &"{name}: the canvas is blank (ink {ink})"
    if ink > 900: fail &"{name}: the canvas is a solid fill (ink {ink})"
    if scrollW > w + 1: fail &"{name}: the page scrolls sideways ({scrollW} wide in a {w} wide window)"
    if abs(cw - box) > 1: fail &"{name}: the canvas ({cw}) is not as wide as its box ({box})"

  # the sizes, by day and by night
  var cols: seq[int]
  for (name, w, h) in [("390", 390, 844), ("1024", 1024, 768), ("1920", 1920, 1080)]:
    let i = d.visit(url, w, h, false, false)
    shape(name, i, w)
    if i{"theme"}.getStr != "dawn": fail &"{name}: the page does not start in the dawn theme"
    cols.add i{"cols"}.getInt
    d.screenshot(shots / ("iris-site-" & name & "-top.png"))
    d.screenshot(shots / ("iris-site-" & name & "-page.png"), %*{"x": 0, "y": 0, "width": w, "height": i{"scrollH"}.getInt, "scale": 1}, beyond = true)
    d.screenshot(shots / ("iris-site-" & name & "-portrait.png"), d.boxClip())
  if cols.len == 3:
    if not (cols[0] < cols[1] and cols[1] < cols[2]): fail "the columns do not grow with the window: " & $cols
    else: note "the columns grow with the window: " & $cols

  # the eight themes, with the browser asking for dark: every page is light, in its own pose
  block:
    var shots: seq[string]
    for t in Themes:
      let i = d.visit(url & "?theme=" & t.name, 1024, 768, true, false)
      shape("theme-" & t.name, i, 1024)
      let bg = i{"bg"}
      let fg = i{"fg"}
      let lumBg = (bg[0].getFloat * 0.299 + bg[1].getFloat * 0.587 + bg[2].getFloat * 0.114) / 255.0
      let lumFg = (fg[0].getFloat * 0.299 + fg[1].getFloat * 0.587 + fg[2].getFloat * 0.114) / 255.0
      let (pageTheme, pose, pressed, scheme) = (i{"theme"}.getStr, i{"pose"}.getStr, i{"pressed"}.getStr, i{"scheme"}.getStr)
      note &"theme {t.name}: page {pageTheme}, pose {pose}, button {pressed}, scheme {scheme}, ground {lumBg:.2f}, text {lumFg:.2f}"
      if pageTheme != t.name: fail &"theme {t.name}: the page is in the theme {pageTheme}"
      if pose != t.pose: fail &"theme {t.name}: the portrait is in the pose {pose}, not {t.pose}"
      if pressed != t.name: fail &"theme {t.name}: the pressed button is {pressed}"
      if scheme != "light": fail &"theme {t.name}: color-scheme is {scheme}, not light (dark mode)"
      if lumBg < 0.9: fail &"theme {t.name}: the page's ground is dark (luminance {lumBg:.2f}) when the browser asks for dark"
      if lumFg > 0.45: fail &"theme {t.name}: the text is pale (luminance {lumFg:.2f})"
      d.screenshot(shots_dir / ("iris-site-theme-" & t.name & "-top.png"))
      d.screenshot(shots_dir / ("iris-site-theme-" & t.name & "-portrait.png"), d.boxClip())
      shots.add readFile(shots_dir / ("iris-site-theme-" & t.name & "-portrait.png"))
    for a in 0 ..< shots.len:
      for b in a + 1 ..< shots.len:
        if shots[a] == shots[b]: fail &"the portraits of {Themes[a].name} and {Themes[b].name} are the same picture"

  # a click on a theme button changes the theme and the pose, with no reload, and is kept
  block:
    discard d.visit(url, 1024, 768, false, false)
    discard d.js("document.querySelector('.pick[data-pick=\"sky\"]').click()")
    let ok = d.waitUntil("(() => { const b = document.getElementById('portrait'); return b.getAttribute('data-pose') === 'arc' && document.documentElement.getAttribute('data-theme') === 'sky'; })()", 10)
    sleep 300
    let i = d.info()
    let (nowTheme, nowPose, nowPressed, nowSaved) = (i{"theme"}.getStr, i{"pose"}.getStr, i{"pressed"}.getStr, i{"saved"}.getStr)
    note &"click on the sky button: theme {nowTheme}, pose {nowPose}, pressed {nowPressed}, saved {nowSaved}"
    if not ok: fail "a click on the sky button did not change the theme and the pose"
    if i{"pressed"}.getStr != "sky": fail "the sky button is not pressed after a click on it"
    if i{"saved"}.getStr != "sky": fail "the chosen theme is not kept"
    if i{"cols"}.getInt < 56: fail "the portrait was not drawn after the theme changed"
    discard d.js("localStorage.removeItem('iris-theme')")

  # a window that changes size, with no reload
  block:
    discard d.visit(url, 1024, 768, false, false)
    let before = d.info(){"cols"}.getInt
    discard d.call("Emulation.setDeviceMetricsOverride", %*{"width": 390, "height": 844, "deviceScaleFactor": 1, "mobile": false})
    let ok = d.waitUntil(&"(() => {{ const b = document.getElementById('portrait'); return parseInt(b.getAttribute('data-cols')) < {before}; }})()", 10)
    sleep 300
    let i = d.info()
    let (after, cw, box) = (i{"cols"}.getInt, i{"cw"}.getInt, i{"box"}.getInt)
    note &"resize without a reload: {before} columns at 1024, {after} at 390, canvas {cw} px in a box of {box}"
    if not ok: fail "the portrait was not laid out again when the window changed size"
    elif abs(cw - box) > 1: fail "after the resize the canvas is not as wide as its box"

  # it moves, answers the pointer and a click, and sleeps off screen
  block:
    discard d.visit(url, 1024, 768, false, false)
    let clip = d.boxClip()
    let (x, y, w, h) = (clip["x"].getFloat, clip["y"].getFloat, clip["width"].getFloat, clip["height"].getFloat)
    sleep 400
    let f0 = d.frame()
    d.screenshot(shots / "iris-site-motion-a.png", clip)
    sleep 3000
    d.screenshot(shots / "iris-site-motion-b.png", clip)
    let f1 = d.frame()
    let moved = readFile(shots / "iris-site-motion-a.png") != readFile(shots / "iris-site-motion-b.png")
    let how = if moved: "differ" else: "are the same"
    note &"motion: frame {f0}, then {f1} three seconds later, the two pictures {how}"
    if f1 - f0 < 30: fail &"the portrait is not running ({f1 - f0} frames in three seconds)"
    if not moved: fail "the portrait does not move"

    # the pointer: the cells near it are pushed away and turn gold (the page counts them)
    d.mouse("mouseMoved", x + w / 2 - 30, y + h / 2)
    sleep 150
    d.mouse("mouseMoved", x + w / 2, y + h / 2)
    sleep 400
    let gold = d.js(StateJs){"gold"}.getInt
    d.screenshot(shots / "iris-site-pointer.png", clip)
    d.mouse("mouseMoved", 2, 2)
    sleep 400
    let gone = d.js(StateJs){"gold"}.getInt
    note &"pointer: {gold} cells gold with the pointer over the picture, {gone} after it left"
    if gold < 20: fail &"the pointer does not turn characters gold ({gold} cells)"
    if gone != 0: fail &"the cells stay gold after the pointer leaves ({gone})"

    # a click: a ring runs out and scrambles the cells it crosses, then is gone
    d.mouse("mouseMoved", x + w * 0.3, y + h * 0.3)
    d.mouse("mousePressed", x + w * 0.3, y + h * 0.3)
    d.mouse("mouseReleased", x + w * 0.3, y + h * 0.3)
    d.mouse("mouseMoved", 2, 2)
    sleep 600
    let ring = d.js(StateJs){"ring"}.getInt
    d.screenshot(shots / "iris-site-click.png", clip)
    sleep 2500
    let ringLater = d.js(StateJs){"ring"}.getInt
    note &"click: {ring} cells scrambled by the ring after 0.6 seconds, {ringLater} after 3"
    if ring < 20: fail &"a click does not scramble characters ({ring} cells)"
    if ringLater != 0: fail &"the ring does not end ({ringLater} cells after 3 seconds)"

    # it sleeps while it is off screen
    discard d.js("window.scrollTo(0, document.body.scrollHeight)")
    sleep 800
    let s0 = d.frame()
    sleep 1200
    let s1 = d.frame()
    note &"off screen: frame {s0}, then {s1} 1.2 seconds later"
    if s1 - s0 > 2: fail &"the portrait draws while it is off screen ({s1 - s0} frames)"
    discard d.js("document.getElementById('portrait').scrollIntoView({block: 'center'})")
    sleep 1200
    let s2 = d.frame()
    note &"back in view: frame {s2}"
    if s2 - s1 < 20: fail "the portrait did not wake when it came back into view"

  # less motion: it draws once and holds still
  block:
    let i = d.visit(url, 1024, 768, false, true)
    shape("calm-1024", i, 1024)
    let clip = d.boxClip()
    let (x, y, w, h) = (clip["x"].getFloat, clip["y"].getFloat, clip["width"].getFloat, clip["height"].getFloat)
    sleep 500
    let f0 = d.frame()
    d.screenshot(shots / "iris-site-calm-a.png", clip)
    d.mouse("mouseMoved", x + w / 2, y + h / 2)
    d.mouse("mousePressed", x + w / 2, y + h / 2)
    d.mouse("mouseReleased", x + w / 2, y + h / 2)
    sleep 2500
    d.screenshot(shots / "iris-site-calm-b.png", clip)
    let f1 = d.frame()
    let same = readFile(shots / "iris-site-calm-a.png") == readFile(shots / "iris-site-calm-b.png")
    let how = if same: "are the same" else: "differ"
    note &"reduced motion: frame {f0}, then {f1}; the two pictures {how}, with the pointer and a click between them"
    if f1 - f0 > 3: fail &"the portrait runs with reduced motion ({f1 - f0} frames)"
    if not same: fail "the portrait changes with reduced motion"

when isMainModule:
  let a = commandLineParams()
  if a.len == 0: quit("usage: check OUT [--render SHOTS]", 2)
  checkFiles(a[0])
  checkPoses()
  if a.len >= 3 and a[1] == "--render":
    try: render(a[0], a[2])
    except CatchableError as e: fail "the render check stopped: " & e.msg
  if a.len >= 3: writeFile(a[2] / "report.txt", report.join("\n") & "\n" & (if failures.len > 0: "FAILED:\n" & failures.join("\n") & "\n" else: "all checks passed\n"))
  if failures.len > 0:
    echo failures.len, " check(s) failed"
    quit(1)
  echo "site checks passed"
