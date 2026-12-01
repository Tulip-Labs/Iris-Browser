## Speedometer in Google Chrome, headless, for the benchmark in linux.yml.
##
##   speedometer_chrome URL [CHROME]
##
## Starts CHROME (default google-chrome) with --headless=new and
## --remote-debugging-port, opens URL (a Speedometer 3 page with
## ?startAutomatically=true) through the DevTools protocol, waits for
## benchmarkClient to have results and prints `SPEEDOMETER <score>`, the same
## line Iris prints under IRIS_CEF_BENCH_URL. No packages: the WebSocket the
## protocol needs is the few lines below.
import std/[base64, httpclient, json, net, os, osproc, random, strformat, strutils, times]

let timeoutS = parseInt(getEnv("BENCH_TIMEOUT_S", "2400"))

proc recvSome(s: Socket, maxLen: int): string =
  ## whatever has arrived (at least one byte), up to maxLen; "" when the peer closed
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
    if op in {0x9'u8, 0xA'u8}: continue   # ping, pong: no answer needed for this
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

# the score once Speedometer has one: the mean of the iterations, as the
# results page shows it (null while it runs, "invalid" if it failed)
const ScoreJs = """(() => {
  const c = globalThis.benchmarkClient;
  if (!c || !c._hasResults) return null;
  const s = c.metrics && c.metrics.Score;
  if (s && typeof s.mean === "number" && isFinite(s.mean) && s.mean > 0) return s.mean;
  const t = document.getElementById("result-number");
  const v = t ? parseFloat(t.textContent) : NaN;
  return isFinite(v) && v > 0 ? v : "invalid";
})()"""

proc main(): int =
  let a = commandLineParams()
  if a.len < 1:
    stderr.writeLine "usage: speedometer_chrome URL [CHROME]"
    return 2
  let url = a[0]
  let chrome = if a.len > 1: a[1] else: "google-chrome"
  if findExe(chrome).len == 0:
    stderr.writeLine chrome & " is not installed"
    return 1
  randomize()
  let profile = getTempDir() / ("speedometer-chrome-" & $getCurrentProcessId())
  createDir profile
  var port = 0
  block:
    let s = newSocket()
    s.bindAddr(Port(0), "127.0.0.1")
    port = int(s.getLocalAddr()[1])
    s.close()
  let proc0 = startProcess(findExe(chrome), args = ["--headless=new", &"--remote-debugging-port={port}",
    &"--user-data-dir={profile}", "--window-size=1600,1000", "--no-first-run", "--no-default-browser-check",
    "--disable-extensions", "--disable-background-networking", "--disable-renderer-backgrounding",
    "--disable-background-timer-throttling", "about:blank"], options = {})
  defer:
    try:
      proc0.terminate()
      if proc0.waitForExit(10000) < 0: proc0.kill()
    except OSError: discard   # it had already gone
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
    stderr.writeLine "Chrome's DevTools did not answer"
    return 1
  var dt = DevTools(ws: connect(wsUrl))
  stderr.writeLine "Chrome " & dt.call("Browser.getVersion"){"product"}.getStr("?")
  discard dt.call("Page.navigate", %*{"url": url})
  let start = epochTime()
  while epochTime() - start < float(timeoutS):
    sleep 5000
    let r = dt.call("Runtime.evaluate", %*{"expression": ScoreJs, "returnByValue": true})
    let v = r{"result"}{"value"}
    if v != nil and v.kind == JString and v.getStr == "invalid":
      stderr.writeLine "Speedometer finished without a valid score"
      return 1
    if v != nil and v.kind in {JInt, JFloat}:
      echo "SPEEDOMETER ", formatFloat(v.getFloat, ffDecimal, 2)
      stdout.flushFile
      return 0
  stderr.writeLine &"no score after {timeoutS} s"
  1

quit(main())
