## Speedometer in Firefox (or Zen), headless, for the benchmark in linux.yml.
##
##   speedometer_firefox URL [BROWSER]
##
## Starts BROWSER (default firefox) with --headless and Marionette on a free
## port, opens URL (a Speedometer 3 page with ?startAutomatically=true),
## waits for benchmarkClient to have results and prints `SPEEDOMETER <score>`.
## It measures the browser that Iris runs, on its own (the cost of Iris's
## window is the frame-rate and latency checks of gecko-view.yml). No
## packages: Marionette is `<length>:<json>` over TCP.
import std/[json, net, os, osproc, strformat, strutils, times]

let timeoutS = parseInt(getEnv("BENCH_TIMEOUT_S", "2400"))

type Mn = object
  sock: Socket
  buf: string
  nextId: int

proc readMsg(m: var Mn): JsonNode =
  while true:
    let colon = m.buf.find(':')
    if colon > 0:
      let n = parseInt(m.buf[0 ..< colon])
      if m.buf.len >= colon + 1 + n:
        result = parseJson(m.buf[colon + 1 ..< colon + 1 + n])
        m.buf = m.buf[colon + 1 + n .. ^1]
        return
    var chunk = newString(65536)
    let got = m.sock.recv(addr chunk[0], 65536)
    if got <= 0: raise newException(IOError, "the browser closed Marionette")
    m.buf.add chunk[0 ..< got]

proc call(m: var Mn, command: string, params: JsonNode): JsonNode =
  inc m.nextId
  let body = $(%*[0, m.nextId, command, params])
  m.sock.send($body.len & ":" & body)
  while true:
    let r = m.readMsg()
    if r.kind == JArray and r.len == 4 and r[1].getInt == m.nextId:
      if r[2].kind != JNull: raise newException(IOError, command & ": " & $r[2])
      return r[3]

# the score once Speedometer has one: the mean of the iterations, as the
# results page shows it (null while it runs, "invalid" if it failed)
const ScoreJs = """const c = globalThis.benchmarkClient;
if (!c || !c._hasResults) return null;
const s = c.metrics && c.metrics.Score;
if (s && typeof s.mean === "number" && isFinite(s.mean) && s.mean > 0) return s.mean;
const t = document.getElementById("result-number");
const v = t ? parseFloat(t.textContent) : NaN;
return isFinite(v) && v > 0 ? v : "invalid";"""

proc main(): int =
  let a = commandLineParams()
  if a.len < 1:
    stderr.writeLine "usage: speedometer_firefox URL [BROWSER]"
    return 2
  let url = a[0]
  let browser = if a.len > 1: a[1] else: "firefox"
  let exe = if browser.contains('/'): browser else: findExe(browser)
  if exe.len == 0 or not fileExists(exe):
    stderr.writeLine browser & " is not installed"
    return 1
  let profile = getTempDir() / ("speedometer-firefox-" & $getCurrentProcessId())
  createDir profile
  var port = 0
  block:
    let s = newSocket()
    s.bindAddr(Port(0), "127.0.0.1")
    port = int(s.getLocalAddr()[1])
    s.close()
  writeFile(profile / "user.js", &"""user_pref("marionette.port", {port});
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("app.update.enabled", false);
user_pref("browser.tabs.warnOnClose", false);
""")
  putEnv("MOZ_CRASHREPORTER_DISABLE", "1")
  let proc0 = startProcess(exe, args = ["--headless", "--marionette", "--no-remote", "--profile", profile,
    "--width", "1600", "--height", "1000", "about:blank"], options = {})
  defer:
    try:
      proc0.terminate()
      if proc0.waitForExit(10000) < 0: proc0.kill()
    except OSError: discard   # it had already gone
    proc0.close()
    removeDir profile
  var m = Mn(sock: newSocket(buffered = false))
  var up = false
  for _ in 0 ..< 150:
    try:
      m.sock.connect("127.0.0.1", Port(port), timeout = 2000)
      up = true
      break
    except CatchableError:
      m.sock.close()
      m.sock = newSocket(buffered = false)
      sleep 200
  if not up:
    stderr.writeLine "Marionette did not answer"
    return 1
  discard m.readMsg()                       # the greeting
  let session = m.call("WebDriver:NewSession", %*{"capabilities": {}})
  stderr.writeLine "Firefox " & session{"capabilities"}{"browserVersion"}.getStr("?")
  discard m.call("WebDriver:Navigate", %*{"url": url})
  let start = epochTime()
  while epochTime() - start < float(timeoutS):
    sleep 5000
    let r = m.call("WebDriver:ExecuteScript", %*{"script": ScoreJs, "args": []})
    let v = r{"value"}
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
