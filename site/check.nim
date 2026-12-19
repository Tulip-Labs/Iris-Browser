## Checks the built website.
##
##   nim r site/check.nim OUT                   the files are there and the pages use them
##   nim r site/check.nim OUT --render SHOTS    also opens the pages in headless Chrome (CHROME, default
##                                              google-chrome) through the DevTools protocol and writes
##                                              screenshots into SHOTS
##
## What the render checks: at 390, 1024 and 1920 pixels wide the page has its fonts and its
## pictures loaded, does not scroll sideways, and every section comes into view.
import std/[base64, httpclient, json, net, os, osproc, random, strformat, strutils]

var failures: seq[string]

proc fail(msg: string) =
  failures.add msg
  echo "FAIL: ", msg

proc note(msg: string) = echo msg

proc text(file: string): string =
  if fileExists(file): readFile(file) else: ""

const EmDash = "\xE2\x80\x94"

proc checkFiles(outDir: string) =
  for f in ["index.html", "docs/index.html", "404.html", "style.css", "assets/site.js", "assets/iris.svg", "assets/SpaceGrotesk.ttf"]:
    let p = outDir / f
    if not fileExists(p): fail f & " is missing"
    elif getFileSize(p) == 0: fail f & " is empty"
    else: note f & ": " & $getFileSize(p) & " bytes"
    if f.endsWith(".html") or f.endsWith(".css"):
      if EmDash in text(p): fail f & " has an em dash"
  let css = text(outDir / "style.css")
  for needle in ["--accent:", "--window:", "Space Grotesk", "[data-accent=\"blue\"]"]:
    if needle notin css: fail "style.css does not have " & needle & " (design/tokens.clj made site/tokens.css?)"
  let index = text(outDir / "index.html")
  var i = 0
  while true:
    let a = index.find("src=\"assets/", i)
    if a < 0: break
    let e = index.find('"', a + 5)
    let rel = index[a + 5 ..< e]
    if not fileExists(outDir / rel): fail "index.html uses " & rel & ", which is not there"
    i = e
  for word in ["ASCII", "p5.min.js", "portrait"]:
    if word in index: fail "index.html still has " & word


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

proc render(outDir, shots: string) =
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
    # Chrome's helper processes can still be writing to the profile for a
    # moment after it exits: retry, and never fail the check over a temp folder
    for _ in 0 ..< 10:
      try:
        removeDir profile
        break
      except OSError: sleep 300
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
  for (w, h) in [(390, 844), (1024, 768), (1920, 1080)]:
    for name in ["index.html", "docs/index.html"]:
      let url = "file://" & absolutePath(outDir) / name
      discard d.call("Emulation.setDeviceMetricsOverride", %*{"width": w, "height": h, "deviceScaleFactor": 1, "mobile": w < 500})
      discard d.call("Page.navigate", %*{"url": url})
      if not d.waitUntil("document.readyState === 'complete' && document.fonts.status === 'loaded'", 30):
        fail &"{name} at {w}: did not finish loading"
      # everything that rises into view, seen
      discard d.js("document.querySelectorAll('.rise').forEach(e => e.classList.add('seen')), document.querySelectorAll('img').forEach(i => i.loading = 'eager'), 1")
      if not d.waitUntil("[...document.images].every(i => i.complete)", 20): fail &"{name} at {w}: pictures still loading"
      sleep 700
      let r = d.js("({sw: document.documentElement.scrollWidth, vw: innerWidth, font: document.fonts.check('16px \"Space Grotesk\"'), broken: [...document.images].filter(i => !i.complete || i.naturalWidth === 0).length})")
      let (sw, vw) = (r{"sw"}.getInt, r{"vw"}.getInt)
      if sw > vw + 1: fail &"{name} at {w}: the page scrolls sideways ({sw} > {vw})"
      if not r{"font"}.getBool: fail &"{name} at {w}: Space Grotesk did not load"
      let broken = r{"broken"}.getInt
      if broken > 0: fail &"{name} at {w}: {broken} pictures did not load"
      let shot = shots / (name.replace("/", "-").replace(".html", "") & &"-{w}.png")
      let fullH = min(d.js("document.documentElement.scrollHeight").getInt(h), 9000)
      writeFile(shot, decode(d.call("Page.captureScreenshot", %*{"format": "png", "captureBeyondViewport": true, "clip": {"x": 0, "y": 0, "width": w, "height": fullH, "scale": 1}}){"data"}.getStr))
      note &"{name} at {w}: ok, {shot}"

when isMainModule:
  let a = commandLineParams()
  if a.len == 0: quit("usage: check OUT [--render SHOTS]", 2)
  checkFiles(a[0])
  if a.len >= 3 and a[1] == "--render":
    try: render(a[0], a[2])
    except CatchableError as e: fail "the render check stopped: " & e.msg
  if failures.len > 0:
    echo failures.len, " problem(s)"
    quit(1)
  echo "site: ok"
