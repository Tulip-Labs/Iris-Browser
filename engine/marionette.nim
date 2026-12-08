## marionette.nim: the Marionette protocol on top of the gateway (Rust) and the
## parser worker (Mojo).
##
## A message is `[0, id, "Command", {params}]`; the answer is `[1, id, error, result]`.
## The server speaks first: a hello `{"applicationType":"gecko","marionetteProtocol":3}`.
import std/[json, strutils, monotimes, times, options]
import gateway, parserclient, clock

type
  ErrKind* = enum
    ekTransport   ## the socket failed or closed: the browser is gone or dead
    ekTimeout     ## no answer in time: the tab (or the browser) hangs
    ekProtocol    ## an answer we cannot read
    ekCommand     ## Marionette answered with an error object

  MarioError* = object of CatchableError
    kind*: ErrKind
    errName*: string        ## Marionette's error name ("no such window", "timeout", ...)

  Mario* = object
    gw: Gateway
    parser: ParserClient
    useParser: bool
    parserPath: string
    parserRestarts*: int   ## the Mojo worker died or did not start and was started again
    parserFallbacks*: int  ## it could not be started: std/json parsed instead
    verify*: bool
    nextId: int
    hello*: string
    port*: int
    cmdTimeoutMs*: int
    # counters
    commands*: int
    parserMicros*: int64
    mismatches*: int     ## the Mojo parser and std/json disagreed


proc newMario*(port: int, parserPath = "", verify = false, cmdTimeoutMs = 15000): ref Mario =
  new result
  result.port = port
  result.cmdTimeoutMs = cmdTimeoutMs
  result.verify = verify
  if parserPath.len > 0:
    result.parserPath = parserPath
    # a worker that dies at its first frame was seen once in CI (the stack dump is logged);
    # one more try, then std/json: a scraper should not stop for its parser
    for attempt in 1 .. 2:
      try:
        result.parser = parserclient.start(parserPath)
        result.useParser = true
        break
      except CatchableError as e:
        stderr.writeLine "parser worker did not start (try " & $attempt & "): " & e.msg
        inc result.parserRestarts
    if not result.useParser:
      stderr.writeLine "parser worker unusable: parsing with std/json"
      inc result.parserFallbacks

proc usesParser*(m: ref Mario): bool = m.useParser

proc shutdown*(m: ref Mario) =
  if m.useParser: m.parser.stop(); m.useParser = false
  m.gw.free()

proc raiseErr(kind: ErrKind, msg: string, name = "") {.noreturn.} =
  var e = newException(MarioError, msg)
  e.kind = kind
  e.errName = name
  raise e

proc disconnect*(m: ref Mario) =
  if not m.gw.isNil: m.gw.close()

proc connect*(m: ref Mario, totalMs: int) =
  ## connect (retrying with backoff while the browser starts), and read the hello
  if m.gw.isNil:
    m.gw = gateway.open("127.0.0.1:" & $m.port, 500)
    if m.gw.isNil: raiseErr(ekTransport, "gateway: could not make a handle")
  let rc = m.gw.connect(totalMs)
  if rc < 0: raiseErr(ekTransport, "connect to port " & $m.port & ": " & errText(rc))
  var f: Frame
  let r = m.gw.nextFrame(min(totalMs, 10000), f)
  if r < 0: raiseErr(if r == GwTimeout: ekTimeout else: ekTransport, "no hello from Marionette: " & errText(r))
  m.hello = f.payloadString
  if "\"marionetteProtocol\":3" notin m.hello.replace(" ", ""):
    raiseErr(ekProtocol, "unexpected hello: " & m.hello[0 ..< min(m.hello.len, 200)])

proc unescapeStr(raw: string): string =
  ## a JSON string literal (with its quotes) to text
  try: parseJson(raw).getStr except CatchableError: raw

proc crossCheck(m: ref Mario, frame: string, pf: int, p: Parsed) =
  let j = parseJsonFrame(frame[pf .. ^1])
  if not j.ok or j.kind != p.kind or j.id != p.id or j.isError != p.isError:
    inc m.mismatches
    stderr.writeLine "parser mismatch: mojo kind=" & $p.kind & " id=" & $p.id & " err=" & $p.isError &
      " json kind=" & $j.kind & " id=" & $j.id & " err=" & $j.isError
  else:
    # the result text must parse to the same JSON as the whole frame's 4th element
    try:
      let whole = parseJson(frame[pf .. ^1])
      let part = parseJson(frame[p.resS ..< p.resE])
      if whole[3] != part:
        inc m.mismatches
        stderr.writeLine "parser mismatch: result text differs"
    except CatchableError as e:
      inc m.mismatches
      stderr.writeLine "parser mismatch: " & e.msg

proc call*(m: ref Mario, cmd: string, params: JsonNode = newJObject(), timeoutMs = 0): JsonNode =
  ## Send one command and return its result. Raises MarioError.
  let tmo = if timeoutMs > 0: timeoutMs else: m.cmdTimeoutMs
  inc m.nextId
  let id = m.nextId
  inc m.commands
  let msg = $(%*[0, id, cmd, params])
  let sr = m.gw.send(msg, 10000)
  if sr < 0: raiseErr(if sr == GwTimeout: ekTimeout else: ekTransport, cmd & ": send failed: " & errText(sr))
  let deadline = nowMs() + tmo
  while true:
    var f: Frame
    let left = int(deadline - nowMs())
    if left <= 0: raiseErr(ekTimeout, cmd & ": no answer in " & $tmo & " ms")
    let rc = m.gw.nextFrame(left, f)
    if rc == GwTimeout: raiseErr(ekTimeout, cmd & ": no answer in " & $tmo & " ms")
    if rc < 0: raiseErr(ekTransport, cmd & ": " & errText(rc))
    var usedParser = false
    if m.useParser:
      let t0 = getMonoTime()
      var p = m.parser.parse(f.data, f.len)
      if not p.ok and p.code == -102:
        # the worker is gone: start another and ask again, else std/json from here on
        stderr.writeLine "parser worker died; starting it again"
        inc m.parserRestarts
        m.parser.stop()
        try:
          m.parser = parserclient.start(m.parserPath)
          p = m.parser.parse(f.data, f.len)
        except CatchableError as e:
          stderr.writeLine "parser worker could not be restarted (" & e.msg & "): parsing with std/json"
          m.useParser = false
          inc m.parserFallbacks
      m.parserMicros += (getMonoTime() - t0).inMicroseconds
      if m.useParser:
        usedParser = true
        if not p.ok: raiseErr(ekProtocol, cmd & ": parser rejected a frame (code " & $p.code & ")")
        if p.kind != 1 or p.id != id: continue          # not our answer (a late one for an earlier command)
        let frame = f.toString
        if m.verify: m.crossCheck(frame, f.payload, p)
        if p.isError:
          var name, message: string
          let i = p.errKeys.find(frame, "error")
          if i >= 0: name = unescapeStr(frame[p.errKeys[i].vs ..< p.errKeys[i].ve])
          let j = p.errKeys.find(frame, "message")
          if j >= 0: message = unescapeStr(frame[p.errKeys[j].vs ..< p.errKeys[j].ve])
          raiseErr(ekCommand, cmd & ": " & name & ": " & message, name)
        try:
          return parseJson(frame[p.resS ..< p.resE])
        except CatchableError as e:
          raiseErr(ekProtocol, cmd & ": result is not JSON: " & e.msg)
    if not usedParser:
      let payload = f.payloadString
      var n: JsonNode
      try: n = parseJson(payload)
      except CatchableError: raiseErr(ekProtocol, cmd & ": answer is not JSON")
      if n.kind != JArray or n.len < 4 or n[0].getInt != 1 or n[1].getInt != id: continue
      if n[2].kind == JObject:
        let name = n[2]{"error"}.getStr
        raiseErr(ekCommand, cmd & ": " & name & ": " & n[2]{"message"}.getStr, name)
      return n[3]

proc value*(n: JsonNode): JsonNode =
  ## most answers are {"value": X}
  if n.kind == JObject and n.hasKey("value"): n["value"] else: n

# ---- the commands the engine uses

proc newSession*(m: ref Mario) =
  try:
    discard m.call("WebDriver:NewSession", %*{"capabilities": {"alwaysMatch": {"acceptInsecureCerts": true, "unhandledPromptBehavior": "dismiss"}}})
  except MarioError as e:
    if e.kind != ekCommand: raise
    discard m.call("WebDriver:NewSession", %*{"capabilities": {}})

proc setTimeouts*(m: ref Mario, pageLoadMs, scriptMs: int) =
  discard m.call("WebDriver:SetTimeouts", %*{"pageLoad": pageLoadMs, "script": scriptMs, "implicit": 0})

proc windowHandles*(m: ref Mario): seq[string] =
  let v = m.call("WebDriver:GetWindowHandles").value
  if v.kind == JArray:
    for h in v: result.add h.getStr

proc currentHandle*(m: ref Mario): string = m.call("WebDriver:GetWindowHandle").value.getStr

proc newTab*(m: ref Mario): string =
  let r = m.call("WebDriver:NewWindow", %*{"type": "tab", "focus": true})
  if r.hasKey("handle"): r["handle"].getStr else: r.value{"handle"}.getStr

proc switchTo*(m: ref Mario, handle: string) =
  discard m.call("WebDriver:SwitchToWindow", %*{"handle": handle, "focus": true})

proc closeTab*(m: ref Mario) = discard m.call("WebDriver:CloseWindow")

proc navigate*(m: ref Mario, url: string, timeoutMs: int) =
  discard m.call("WebDriver:Navigate", %*{"url": url}, timeoutMs + 5000)

proc execute*(m: ref Mario, script: string, args: JsonNode = newJArray(), timeoutMs = 0): JsonNode =
  m.call("WebDriver:ExecuteScript", %*{"script": script, "args": args}, timeoutMs).value

proc executeAsync*(m: ref Mario, script: string, args: JsonNode = newJArray(), timeoutMs = 0): JsonNode =
  m.call("WebDriver:ExecuteAsyncScript", %*{"script": script, "args": args}, timeoutMs).value

proc title*(m: ref Mario): string = m.call("WebDriver:GetTitle").value.getStr
proc currentUrl*(m: ref Mario): string = m.call("WebDriver:GetCurrentURL").value.getStr
proc pageSource*(m: ref Mario): string = m.call("WebDriver:GetPageSource", timeoutMs = 60000).value.getStr
proc deleteAllCookies*(m: ref Mario) = discard m.call("WebDriver:DeleteAllCookies")
proc setContext*(m: ref Mario, chrome: bool) =
  discard m.call("Marionette:SetContext", %*{"value": (if chrome: "chrome" else: "content")})

# Scripts. ExecuteAsyncScript passes a callback as the last argument.
const
  contentScrubJs* = """
const done = arguments[arguments.length - 1];
try { localStorage.clear(); } catch (e) {}
try { sessionStorage.clear(); } catch (e) {}
/* each deletion is waited for (2 s at most): one the page's own open connection holds back ends when the page is left */
const settle = (req, ms) => new Promise(res => { const t = setTimeout(res, ms); req.onsuccess = req.onerror = req.onblocked = () => { clearTimeout(t); res(); }; });
(async () => {
  try { if (indexedDB && indexedDB.databases) await Promise.all((await indexedDB.databases()).map(d => settle(indexedDB.deleteDatabase(d.name), 2000))); } catch (e) {}
  try { if (self.caches) for (const k of await caches.keys()) await caches.delete(k); } catch (e) {}
  try { if (navigator.serviceWorker) for (const r of await navigator.serviceWorker.getRegistrations()) await r.unregister(); } catch (e) {}
  done(1);
})();
"""
  chromeScrubJs* = """
const host = arguments[0];
const done = arguments[arguments.length - 1];
let out = [];
try { Services.cookies.removeCookiesWithOriginAttributes("{}", host); out.push("cookies"); } catch (e) { out.push("cookies:" + e); }
try { Services.cache2.clear(); out.push("cache"); } catch (e) { out.push("cache:" + e); }
done(out.join(","));
"""
  minimizeJs* = """
const done = arguments[arguments.length - 1];
try {
  Services.obs.notifyObservers(null, "memory-pressure", "heap-minimize");
} catch (e) {}
try {
  const mgr = Cc["@mozilla.org/memory-reporter-manager;1"].getService(Ci.nsIMemoryReporterManager);
  mgr.minimizeMemoryUsage(() => done("minimized"));
} catch (e) { done("notified only: " + e); }
"""

proc scrubContent*(m: ref Mario) =
  ## cookies, localStorage, sessionStorage, IndexedDB, Cache API and service workers of the
  ## page the tab is on. Must run while the tab still shows that page.
  m.deleteAllCookies()
  discard m.executeAsync(contentScrubJs, timeoutMs = 10000)

proc scrubChrome*(m: ref Mario, host: string): string =
  ## cookies of the host in every origin attribute (private windows too) and the HTTP cache,
  ## from the privileged side. Needs --remote-allow-system-access.
  m.setContext(true)
  try:
    result = m.executeAsync(chromeScrubJs, %*[host], 10000).getStr
  finally:
    m.setContext(false)

proc minimizeMemory*(m: ref Mario): string =
  ## what about:memory's "Minimize memory usage" does: memory-pressure, in chrome context
  m.setContext(true)
  try:
    result = m.executeAsync(minimizeJs, timeoutMs = 20000).getStr
  finally:
    m.setContext(false)

proc stats*(m: ref Mario): GatewayStats = m.gw.stats()
