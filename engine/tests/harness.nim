## harness.nim: no browser may outlive the engine. The scenarios:
##   (a) a normal exit            (b) kill -9 of the engine (idle, and in the middle of a page load)
##   (c) a batch that fails       (d) a panic: Odin panic and assert, a null write, abort(), a Nim exception, a Nim defect, quit(), SIGTERM
##   (e) SIGTERM during a job file: a drain, then a clean exit
## After each one the harness counts the processes whose executable is in the browser's folder, and
## the engine's own processes, and waits for them to reach 0. Zombies are counted apart: a process that
## died and is waiting for its parent to reap it is not a running browser.
##
##   harness ENGINE BROWSER_DIR PAGES_BASE [PARSER]
import std/[os, osproc, strutils, times, monotimes, posix, streams, sequtils]

type Census = object
  live, zombies: int
  names: seq[string]

proc exeOf(pid: string): string =
  try: expandSymlink("/proc/" & pid & "/exe") except OSError: ""

proc census(dir: string): Census =
  for kind, p in walkDir("/proc", relative = true):
    if kind != pcDir or p.len == 0 or not p[0].isDigit: continue
    let exe = exeOf(p)
    var cmd0 = ""
    try: cmd0 = readFile("/proc/" & p & "/cmdline").split('\0')[0] except IOError: discard
    if not (exe.startsWith(dir) or cmd0.startsWith(dir)): continue
    var state = '?'
    try:
      let st = readFile("/proc/" & p & "/stat")
      state = st[st.rfind(')') + 2]
    except IOError: continue
    if state == 'Z': inc result.zombies
    else:
      inc result.live
      result.names.add p & ":" & extractFilename(if exe.len > 0: exe else: cmd0)

proc engineProcs(engineExe: string): int =
  ## processes running the engine's binary (the engine itself, and its watchdogs, which are forks of it)
  for kind, p in walkDir("/proc", relative = true):
    if kind != pcDir or p.len == 0 or not p[0].isDigit: continue
    if exeOf(p) != engineExe: continue
    try:
      let st = readFile("/proc/" & p & "/stat")
      if st[st.rfind(')') + 2] != 'Z': inc result
    except IOError: discard

proc waitClean(dir, engineExe: string, maxMs = 10000): tuple[ms: int, c: Census, eng: int] =
  let t0 = getMonoTime()
  while true:
    result.c = census(dir)
    result.eng = engineProcs(engineExe)
    result.ms = int((getMonoTime() - t0).inMilliseconds)
    if (result.c.live == 0 and result.eng == 0) or result.ms > maxMs: return
    sleep(25)

var failures = 0
var rows: seq[string]

proc record(name, verdict, detail: string, ok: bool) =
  if not ok: inc failures
  rows.add "| " & name & " | " & (if ok: "pass" else: "FAIL") & " | " & verdict & " | " & detail & " |"
  echo rows[^1]
  stdout.flushFile

proc readUntil(p: Process, marker: string, maxMs: int): string =
  ## read lines of p's stdout until one has `marker`
  let t0 = getMonoTime()
  let o = p.outputStream
  while int((getMonoTime() - t0).inMilliseconds) < maxMs:
    if not p.running and o.atEnd: break
    var line = ""
    if o.readLine(line):
      result.add line & "\n"
      if marker in line: return
    else: sleep(20)

proc main() =
  if paramCount() < 3: quit("harness ENGINE BROWSER_DIR PAGES_BASE [PARSER]", 2)
  let engine = absolutePath(paramStr(1))
  let bdir = absolutePath(paramStr(2))
  let base = paramStr(3)
  let parser = if paramCount() >= 4: paramStr(4) else: ""
  let zen = block:
    var z = ""
    for f in ["zen", "firefox", "zen-bin", "firefox-bin"]:
      if fileExists(bdir / f): z = bdir / f; break
    z
  if zen.len == 0: quit("no browser binary in " & bdir, 2)
  let work = getTempDir() / "engine-harness"
  removeDir(work); createDir(work)
  var common = @["--zen", zen, "--profile-root", work / "prof", "--log-dir", work]
  common.add ["--port", "2900"]
  if parser.len > 0: common.add ["--parser", parser]
  let eng = engine
  echo "| scenario | result | what | detail |\n|---|---|---|---|"

  let pre = census(bdir)
  if pre.live != 0: quit("browser processes already running before the test: " & $pre.names)

  # (a) a normal exit
  block:
    let (o, code) = execCmdEx(quoteShellCommand(@[eng, "fetch", base & "/fast", "--quiet"] & common))
    let w = waitClean(bdir, engine)
    record("a. normal exit", "exit " & $code, "browser procs after exit: " & $w.c.live & ", engine procs: " & $w.eng & ", zombies: " & $w.c.zombies & ", cleaned in " & $w.ms & " ms",
           code == 0 and w.c.live == 0 and w.eng == 0)

  # (b) kill -9 of the engine, idle and in the middle of a load
  for variant in ["idle", "during a page load"]:
    var args = if variant == "idle": @["hold", "--idle", "600"] & common else: @["batch", work / "slow.txt", "--quiet"] & common
    if variant != "idle": writeFile(work / "slow.txt", base & "/slow?ms=30000\n")
    let p = startProcess(eng, args = args, options = {poStdErrToStdOut})
    if variant == "idle": discard readUntil(p, "ready", 90000)
    # wait for the browser to be up
    var up = census(bdir)
    var tries = 0
    while up.live == 0 and tries < 200: sleep(100); inc tries; up = census(bdir)
    if variant != "idle": sleep(6000)       # the browser is up and the page is loading
    up = census(bdir)
    let before = up.live
    discard posix.kill(Pid(p.processID), SIGKILL)
    discard p.waitForExit(5000)
    let w = waitClean(bdir, engine)
    record("b. kill -9 of the engine, " & variant, "browser procs " & $before & " -> " & $w.c.live,
           "engine procs (watchdog) after: " & $w.eng & ", zombies: " & $w.c.zombies & ", cleaned in " & $w.ms & " ms", before > 0 and w.c.live == 0 and w.eng == 0)
    p.close()

  # (c) a batch with a page that hangs: the tab fails, the browser is hard-killed and restarted, the batch goes on
  block:
    writeFile(work / "fail.txt", base & "/fast\n" & base & "/hang\n" & base & "/fast?after=1\n")
    let (o, code) = execCmdEx(quoteShellCommand(@[eng, "batch", work / "fail.txt", "--nav-timeout", "1500", "--retries", "0"] & common), options = {poStdErrToStdOut})
    let w = waitClean(bdir, engine)
    let okLines = o.splitLines.filterIt(it.startsWith("{") and "\"ok\":true" in it and "\"id\"" in it).len
    record("c. a failed batch", "exit " & $code & ", " & $okLines & " pages ok, hardkill " & $("\"event\":\"hardkill\"" in o) & ", restarted " & $("\"event\":\"restarted\"" in o),
           "browser procs after: " & $w.c.live & ", zombies: " & $w.c.zombies & ", cleaned in " & $w.ms & " ms",
           code == 3 and okLines == 2 and "\"event\":\"hardkill\"" in o and "\"event\":\"restarted\"" in o and w.c.live == 0 and w.eng == 0)

  # (d) panics and fatal signals while the browser runs
  for kind in ["odin-panic", "odin-assert", "segv", "abort", "nim-raise", "nim-defect", "quit", "term"]:
    let p = startProcess(eng, args = @["selftest", kind] & common, options = {poStdErrToStdOut})
    let o = readUntil(p, "ready", 90000)
    var up = census(bdir)
    let before = up.live
    if kind == "term": discard posix.kill(Pid(p.processID), SIGTERM)
    let code = p.waitForExit(15000)
    let w = waitClean(bdir, engine)
    record("d. " & kind, "engine exit " & $code, "browser procs " & $before & " -> " & $w.c.live & ", engine procs: " & $w.eng & ", zombies: " & $w.c.zombies & ", cleaned in " & $w.ms & " ms",
           before > 0 and code != 0 and w.c.live == 0 and w.eng == 0)
    p.close()

  # (e) SIGTERM during a job file: the first one drains
  block:
    var lines = "[batch]\ninstances = 2\nretries = 0\n[gen.slow]\ntemplate = \"" & base & "/slow?ms=700&i={n}\"\ndomains = 1\ncount = 400\n"
    writeFile(work / "drain.cfg", lines)
    let p = startProcess(eng, args = @["run", work / "drain.cfg", "--quiet"] & common, options = {poStdErrToStdOut})
    sleep(12000)
    let before = census(bdir).live
    discard posix.kill(Pid(p.processID), SIGTERM)
    let code = p.waitForExit(30000)
    let out2 = p.outputStream.readAll()
    let w = waitClean(bdir, engine)
    record("e. SIGTERM drains", "exit " & $code & ", drained " & $("\"drained\":true" in out2),
           "browser procs " & $before & " -> " & $w.c.live & ", zombies: " & $w.c.zombies & ", cleaned in " & $w.ms & " ms; output: " & out2[max(0, out2.len - 400) .. ^1].replace("|", "/").replace("\n", " "), before > 0 and "\"drained\":true" in out2 and w.c.live == 0 and w.eng == 0)
    p.close()

  writeFile(work / "harness-table.md", "| scenario | result | what | detail |\n|---|---|---|---|\n" & rows.join("\n") & "\n")
  if failures > 0:
    echo $failures & " scenario(s) failed"
    quit(1)
  echo "no browser outlived the engine in any scenario"

main()
