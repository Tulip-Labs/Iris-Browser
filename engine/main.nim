## main.nim: the engine's command line.
##
##   engine fetch URL...            fetch pages (one JSON line each)
##   engine batch urls.txt          fetch the URLs of a file
##   engine run jobs.cfg            run a job file (see jobfile.nim)
##   engine bench URL N             time N fetches of one domain: cold tab vs reused tab vs a new tab each time
##   engine hold                    start the browser and wait (for the kill tests)
##   engine probe                   start, check Marionette, report, stop
##   engine selftest KIND           start the browser, then fail on purpose (see below)
##   engine prefs                   print the user.js table as Markdown
##   engine measure ...             memory by pref group, features that break (measure.nim)
##
## options: --zen PATH  --config FILE.ini  --instances N  --tabs N  --parser PATH  --port N
##          --profile-root DIR  --nav-timeout MS  --retries N  --delay MS  --scrub none|content|full
##          --metrics FILE  --results FILE  --dead FILE  --verify  --safe-mode  --private  --no-system-access
##          --minimize-every N  --recycle-mb N  --recycle-jobs N  --wedge MS  --quiet
import std/[os, strutils, json, tables, times, monotimes, algorithm, math, sequtils, random]
import config, procman, marionette, tab_pool, jobqueue, jobfile, supervisor, metrics, measure, clock

type Opts = object
  cmd: string
  args: seq[string]
  kv: Table[string, string]
  flags: seq[string]

const valueOpts = ["zen", "config", "instances", "tabs", "parser", "port", "profile-root", "nav-timeout", "retries", "delay",
                   "scrub", "metrics", "results", "dead", "minimize-every", "recycle-mb", "recycle-jobs", "wedge", "groups", "interval", "out", "pages",
                   "log-dir", "idle", "kind", "stage", "start-timeout", "duration"]

proc parseArgs(): Opts =
  var i = 1
  let n = paramCount()
  while i <= n:
    let a = paramStr(i)
    if a.startsWith("--"):
      var key = a[2 .. ^1]
      var val = ""
      let eq = key.find('=')
      if eq >= 0:
        val = key[eq + 1 .. ^1]
        key = key[0 ..< eq]
        result.kv[key] = val
      elif key in valueOpts:
        inc i
        if i > n: quit("option --" & key & " needs a value", 2)
        result.kv[key] = paramStr(i)
      else:
        result.flags.add key
    elif result.cmd.len == 0: result.cmd = a
    else: result.args.add a
    inc i

proc geti(o: Opts, k: string, d: int): int =
  if o.kv.hasKey(k): parseInt(o.kv[k]) else: d

proc applyOpts(o: Opts) =
  if o.kv.hasKey("config"): gCfg.loadIni(o.kv["config"])
  if o.kv.hasKey("zen"): gCfg.zen = o.kv["zen"]
  elif gCfg.zen.len == 0: gCfg.zen = getEnv("ENGINE_ZEN")
  gCfg.instances = o.geti("instances", gCfg.instances)
  gCfg.maxTabs = o.geti("tabs", gCfg.maxTabs)
  gCfg.basePort = o.geti("port", gCfg.basePort)
  gCfg.navTimeoutMs = o.geti("nav-timeout", gCfg.navTimeoutMs)
  gCfg.startTimeoutMs = o.geti("start-timeout", gCfg.startTimeoutMs)
  gCfg.maxRetries = o.geti("retries", gCfg.maxRetries)
  gCfg.defaultDelayMs = o.geti("delay", gCfg.defaultDelayMs)
  gCfg.minimizeEvery = o.geti("minimize-every", gCfg.minimizeEvery)
  gCfg.wedgeMs = o.geti("wedge", gCfg.wedgeMs)
  gCfg.recycleMb = o.geti("recycle-mb", gCfg.recycleMb)
  gCfg.recycleJobs = o.geti("recycle-jobs", gCfg.recycleJobs)
  if o.kv.hasKey("parser"): gCfg.parserPath = o.kv["parser"]
  elif gCfg.parserPath.len == 0 and getEnv("ENGINE_PARSER").len > 0: gCfg.parserPath = getEnv("ENGINE_PARSER")
  if o.kv.hasKey("profile-root"): gCfg.profileRoot = o.kv["profile-root"]
  if o.kv.hasKey("log-dir"): gCfg.logDir = o.kv["log-dir"]
  if o.kv.hasKey("metrics"): gCfg.metricsFile = o.kv["metrics"]
  if o.kv.hasKey("dead"): gCfg.deadFile = o.kv["dead"]
  if o.kv.hasKey("groups"):
    gCfg.groups = {}
    for g in o.kv["groups"].split(','):
      for pg in PrefGroup:
        if $pg == g.strip: gCfg.groups.incl pg
  if o.kv.hasKey("scrub"):
    case o.kv["scrub"]
    of "none": gCfg.scrub = slNone
    of "content": gCfg.scrub = slContent
    of "full": gCfg.scrub = slFull
    else: quit("--scrub: none, content or full", 2)
  if "verify" in o.flags: gCfg.verifyParser = true
  if "safe-mode" in o.flags: gCfg.flags.safeMode = true
  if "private" in o.flags: gCfg.flags.privateWindow = true
  if "no-system-access" in o.flags: gCfg.flags.allowSystemAccess = false
  if "quiet" in o.flags: gQuiet = true
  if o.cmd in ["fetch", "batch", "run", "bench", "hold", "probe", "selftest", "measure", "scrubtest"] and gCfg.zen.len == 0:
    quit("no browser: give --zen PATH (or set ENGINE_ZEN)", 2)

proc jobsOf(urls: seq[string], extract: string): seq[Job] =
  for u in urls: result.add Job(url: u, extract: extract)

proc exitFor(summary: JsonNode): int =
  let failed = summary{"failed"}.getInt
  let ok = summary{"ok"}.getInt
  let dead = summary{"dead"}.getInt
  # failed counts attempts; dead jobs are the ones that never worked
  if dead > 0 or (ok == 0 and failed > 0): 3 else: 0

proc runAndReport(jobs: seq[Job], rules: seq[tuple[domain: string, delayMs: int]], o: Opts): int =
  let s = runJobs(jobs, rules, o.kv.getOrDefault("results", ""), o.geti("interval", 5), o.geti("duration", 0))
  echo $s
  if mismatchCount() > 0:
    stderr.writeLine "parser mismatches: " & $mismatchCount()
    return 4
  exitFor(s)

proc cmdHold(o: Opts): int =
  let ins = startOne(0)
  echo "ready pid=" & $pmPid(0) & " port=" & $gCfg.basePort
  stdout.flushFile
  let idle = o.geti("idle", 3600)
  for _ in 0 ..< idle * 10: sleep(100)
  discard pmKillAll()
  0

proc cmdProbe(o: Opts): int =
  let t0 = nowMs()
  var info = %*{"flags": launchArgs(gCfg.flags, "<profile>").join(" ")}
  try:
    let ins = startOne(0)
    info["ready_ms"] = %(nowMs() - t0)
    let m = marioOf(ins)
    let r = m.execute("return navigator.userAgent")
    info["user_agent"] = r
    info["port_pref_honoured"] = %true
    try:
      m.setContext(true)
      let v = m.executeAsync("const d = arguments[arguments.length-1]; d(typeof Services + ':' + (Services.appinfo ? Services.appinfo.version : '?'))")
      m.setContext(false)
      info["chrome_context"] = v
    except MarioError as e:
      info["chrome_context"] = %("not available: " & e.msg)
      try: m.setContext(false) except CatchableError: discard
    info["processes"] = %pmStats(0).live
    info["ok"] = %true
  except CatchableError as e:
    info["ok"] = %false
    info["error"] = %e.msg
    info["log_tail"] = %logTail((if gCfg.logDir.len > 0: gCfg.logDir else: gCfg.profileRoot) / "browser0.log", 15)
  discard pmKillAll()
  echo $info
  if info["ok"].getBool: 0 else: 1

proc cmdSelftest(o: Opts): int =
  ## start a browser, then die on purpose. The CI harness counts the browser's processes afterwards.
  let kind = if o.args.len > 0: o.args[0] else: o.kv.getOrDefault("kind", "")
  discard startOne(0)
  echo "ready pid=" & $pmPid(0)
  stdout.flushFile
  sleep(300)
  case kind
  of "odin-panic": pmSelftestCrash(1)
  of "odin-assert": pmSelftestCrash(2)
  of "segv": pmSelftestCrash(3)
  of "abort": pmSelftestCrash(4)
  of "nim-raise": raise newException(ValueError, "selftest: an unhandled exception")
  of "nim-defect":
    var a: seq[int]
    echo a[3]
  of "quit": quit(5)
  of "term": discard
  else: quit("selftest kinds: odin-panic odin-assert segv abort nim-raise nim-defect quit", 2)
  0

proc cmdBench(o: Opts): int =
  ## cold vs reused vs a fresh tab each time, on one browser
  if o.args.len < 1: quit("bench URL [N]", 2)
  let url = o.args[0]
  let n = if o.args.len > 1: parseInt(o.args[1]) else: 50
  let t0 = nowMs()
  let ins = startOne(0)
  let startMs = nowMs() - t0
  var cold = runOne(ins, url)
  var reused: seq[JobResult]
  for i in 1 .. n: reused.add runOne(ins, url, i)
  # a fresh tab each time: open, navigate, extract, close (no pool, no scrub)
  let m = marioOf(ins)
  var fresh: seq[float]
  var freshNav: seq[float]
  for i in 1 .. n:
    let a = nowMs()
    let h = m.newTab()
    let b = nowMs()
    m.navigate(url, gCfg.navTimeoutMs)
    let c = nowMs()
    discard m.title()
    m.closeTab()
    # back to the pool's tab so the next command has a window
    let hs = m.windowHandles()
    if hs.len > 0: m.switchTo(hs[0])
    fresh.add float(nowMs() - a)
    freshNav.add float(c - b)
    discard h
  proc q(xs: seq[float]): JsonNode =
    var s = xs
    s.sort
    %*{"n": s.len, "min": (if s.len > 0: s[0] else: 0.0).round(2), "p50": percentile(s, 0.5).round(2), "p95": percentile(s, 0.95).round(2),
       "mean": (if s.len > 0: s.sum / s.len.float else: 0.0).round(2)}
  var tot, nav, scrub, acq, ext: seq[float]
  for r in reused:
    tot.add r.totalMs; nav.add r.navMs; scrub.add r.scrubMs; acq.add r.acquireMs; ext.add r.extractMs
  let report = %*{"type": "bench", "url": url, "n": n, "startup_ms": startMs,
    "cold_first_fetch_ms": {"total": cold.totalMs.round(1), "acquire_open_tab": cold.acquireMs.round(1), "navigate": cold.navMs.round(1), "extract": cold.extractMs.round(1), "scrub": cold.scrubMs.round(1)},
    "reused": {"total_ms": q(tot), "acquire_ms": q(acq), "navigate_ms": q(nav), "extract_ms": q(ext), "scrub_ms": q(scrub)},
    "fresh_tab_each_time": {"total_ms": q(fresh), "navigate_ms": q(freshNav)},
    "pool": %*{"hits": poolOf(ins)[].stats.hits, "misses": poolOf(ins)[].stats.misses, "opens": poolOf(ins)[].stats.opens},
    "parser": (if gCfg.parserPath.len > 0: "mojo worker" else: "std/json"), "parser_micros_total": m.parserMicros, "commands": m.commands}
  echo $report
  discard pmKillAll()
  0

proc cmdScrubtest(o: Opts): int =
  ## a page sets a cookie and storage; after the tab is given back and taken again, none of it is left
  if o.args.len < 1: quit("scrubtest PAGES_BASE", 2)
  let base = o.args[0]
  let domain = domainOf(base)
  let ins = startOne(0)
  let m = marioOf(ins)
  let pool = poolOf(ins)
  var res = %*{"type": "scrubtest", "scrub": $gCfg.scrub}
  var pass = true
  proc probe(m: ref Mario): JsonNode =
    m.executeAsync("""const done = arguments[arguments.length - 1];
      (async () => {
        let dbs = 0;
        try { dbs = (await indexedDB.databases()).filter(d => d.name === 'scrubdb').length; } catch (e) {}
        done({cookie: document.cookie, local: localStorage.length, session: sessionStorage.length, idb: dbs});
      })();""", timeoutMs = 10000)
  let l1 = pool[].acquire(domain)
  m.switchTo(l1.handle)
  m.navigate(base & "/cookie", 10000)
  # the page's database is made after it loads: it is waited for (3 s at most),
  # else a scrub that runs first would leave one made a moment later
  var before = probe(m)
  for _ in 0 ..< 30:
    if before{"idb"}.getInt > 0: break
    sleep(100)
    before = probe(m)
  res["before"] = before
  if before{"cookie"}.getStr.len == 0 or before{"local"}.getInt == 0 or before{"session"}.getInt == 0 or before{"idb"}.getInt == 0:
    pass = false
    res["error"] = %"the test page did not set what it should"
  pool[].release(l1)          # the isolation callback runs here
  let l2 = pool[].acquire(domain)
  res["same_tab_reused"] = %(l2.reused and l2.handle == l1.handle)
  m.switchTo(l2.handle)
  m.navigate(base & "/whoami", 10000)
  # a deletion the old page's connection held back ends once that page is gone:
  # given 3 s, what is still there then was left behind
  var after = probe(m)
  for _ in 0 ..< 30:
    if after{"idb"}.getInt == 0: break
    sleep(100)
    after = probe(m)
  res["after"] = after
  let seenByServer = m.execute("return document.getElementById('c').textContent").getStr
  res["server_saw"] = %seenByServer
  if after{"cookie"}.getStr.len != 0 or after{"local"}.getInt != 0 or after{"session"}.getInt != 0 or after{"idb"}.getInt != 0: pass = false
  if "sid=" in seenByServer: pass = false
  if not (l2.reused and l2.handle == l1.handle): pass = false
  pool[].release(l2)
  res["pass"] = %pass
  echo $res
  discard pmKillAll()
  if pass: 0 else: 1

proc main(): int =
  var o = parseArgs()
  gCfg = defaultConfig()
  if o.cmd == "" or o.cmd in ["help", "-h"]:
    echo "engine fetch|batch|run|bench|hold|probe|selftest|prefs|measure  (see engine/README.md)"
    return 2
  applyOpts(o)
  case o.cmd
  of "prefs":
    echo prefTableMarkdown()
    0
  of "userjs":
    echo userJs(gCfg.basePort, gCfg.groups)
    0
  of "fetch":
    if o.args.len == 0: quit("fetch URL...", 2)
    runAndReport(jobsOf(o.args, "title,status,bytes"), @[], o)
  of "batch":
    if o.args.len != 1: quit("batch FILE", 2)
    var urls: seq[string]
    for line in readFile(o.args[0]).splitLines:
      let u = line.strip
      if u.len > 0 and not u.startsWith("#"): urls.add u
    runAndReport(jobsOf(urls, "title,status,bytes"), @[], o)
  of "run":
    if o.args.len != 1: quit("run JOBFILE", 2)
    let jf = loadJobFile(o.args[0])
    gCfg.instances = o.geti("instances", jf.setting("instances", gCfg.instances))
    gCfg.maxTabs = o.geti("tabs", jf.setting("tabs", gCfg.maxTabs))
    gCfg.maxRetries = o.geti("retries", jf.setting("retries", gCfg.maxRetries))
    gCfg.backoffMs = jf.setting("backoffMs", gCfg.backoffMs)
    gCfg.defaultDelayMs = o.geti("delay", jf.setting("delayMs", gCfg.defaultDelayMs))
    gCfg.navTimeoutMs = o.geti("nav-timeout", jf.setting("navTimeoutMs", gCfg.navTimeoutMs))
    gCfg.queueCap = jf.setting("queueCap", gCfg.queueCap)
    gCfg.wedgeMs = o.geti("wedge", jf.setting("wedgeMs", gCfg.wedgeMs))
    var jobs: seq[Job]
    for u in jf.allUrls: jobs.add Job(url: u, extract: jf.extract)
    if jf.setting("shuffle", 0) == 1:
      var rng = initRand(jf.setting("seed", 1))
      rng.shuffle(jobs)
    runAndReport(jobs, jf.rules, o)
  of "bench": cmdBench(o)
  of "scrubtest": cmdScrubtest(o)
  of "hold": cmdHold(o)
  of "probe": cmdProbe(o)
  of "selftest": cmdSelftest(o)
  of "measure": cmdMeasure(o.args, o.kv, o.flags)
  else:
    stderr.writeLine "unknown command: " & o.cmd
    2

quit main()
