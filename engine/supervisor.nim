## supervisor.nim: N browser instances (each its own profile, Marionette port and process
## group), one thread per instance, one sharded queue, a monitor that restarts wedged
## instances (hard kill first) and writes metrics.
##
## Marionette runs one command at a time per connection, so the parallelism is between
## instances; the tabs of an instance are for reuse (a warm tab per domain), not for
## concurrency.
import std/[os, json, strutils, tables, locks, atomics, math, sequtils]
import config, procman, marionette, tab_pool, jobqueue, metrics, parserclient, clock

const MaxInst* = 64

type
  Instance = object
    idx: int
    pool: TabPool
    mario: ref Mario
    current: string                  ## the window handle Marionette is on
    needRestart: Atomic[bool]
    busySince: Atomic[int64]         ## 0: idle; else when the current job started (monotonic ms)
    alive: Atomic[bool]
    logPath: string
    jobsSinceMinimize: int
    jobsSinceStart: int
    recyclePending: bool
    lastCmdMs: int64

  JobResult* = object
    job*: Job
    ok*: bool
    inst*: int
    totalMs*, acquireMs*, navMs*, extractMs*, scrubMs*: float
    reused*: bool
    status*: int
    bytes*: int
    title*, finalUrl*, text*, error*: string

var
  gCfg*: EngineConfig
  gQueue*: JobQueue
  gMetrics*: Metrics
  gInst: array[MaxInst, Instance]
  gThreads: array[MaxInst, Thread[int]]
  gStop: Atomic[bool]
  gOutLock: Lock
  gResultsFile: File
  gHaveResults: bool
  gMetricsFile: File
  gHaveMetricsFile: bool
  gQuiet*: bool
  gResultsCount: Atomic[int]
  gStarted: Atomic[int]      ## instance threads that finished their first start (well or not)

proc logLine(s: string) =
  withLock gOutLock:
    stderr.writeLine s
    stderr.flushFile

proc event(inst: int, name, why: string) =
  let j = %*{"type": "event", "event": name, "inst": inst, "why": why, "t": nowMs()}
  withLock gOutLock:
    if gHaveMetricsFile:
      gMetricsFile.writeLine $j
      gMetricsFile.flushFile
    if not gQuiet: stderr.writeLine "event " & $j

proc emitMetric(j: JsonNode) =
  withLock gOutLock:
    if gHaveMetricsFile:
      gMetricsFile.writeLine $j
      gMetricsFile.flushFile

proc emitResult(r: JobResult) =
  let j = %*{"id": r.job.id, "url": r.job.url, "ok": r.ok, "inst": r.inst, "ms": r.totalMs.round(1), "acquire_ms": r.acquireMs.round(1),
             "nav_ms": r.navMs.round(1), "extract_ms": r.extractMs.round(1), "scrub_ms": r.scrubMs.round(1), "reused": r.reused,
             "tries": r.job.tries, "status": r.status, "bytes": r.bytes, "title": r.title, "error": r.error}
  withLock gOutLock:
    if gHaveResults:
      gResultsFile.writeLine $j
      gResultsFile.flushFile
    elif not gQuiet:
      stdout.writeLine $j
      stdout.flushFile
  discard gResultsCount.fetchAdd(1)

# ---- tab operations (run by the instance's thread)

proc isTabFailure(e: ref MarioError): bool =
  ## Which errors mean the tab (or the browser) can not be trusted any more. A page that is
  ## unreachable or has a bad certificate is the job's failure, not the tab's.
  case e.kind
  of ekTransport, ekTimeout, ekProtocol: true
  of ekCommand:
    let msg = e.msg.toLowerAscii
    if e.errName == "unknown error" and ("reached error page" in msg or "neterror" in msg or "certerror" in msg): false
    elif e.errName in ["insecure certificate", "invalid argument", "unsupported operation"]: false
    elif e.errName == "javascript error": false
    else: true

proc opOpen(ctx: pointer): string {.nimcall.} =
  let ins = cast[ptr Instance](ctx)
  result = ins.mario.newTab()
  ins.current = result

proc opScrub(ctx: pointer, handle, domain: string): bool {.nimcall.} =
  let ins = cast[ptr Instance](ctx)
  if gCfg.scrub == slNone: return true
  try:
    if ins.current != handle:
      ins.mario.switchTo(handle)
      ins.current = handle
    ins.mario.scrubContent()
    if gCfg.scrub == slFull and gCfg.flags.allowSystemAccess and domain.len > 0 and domain != "about":
      discard ins.mario.scrubChrome(domain)
    result = true
  except MarioError as e:
    logLine "scrub failed on instance " & $ins.idx & ": " & e.msg
    result = false

proc opClose(ctx: pointer, handle: string) {.nimcall.} =
  let ins = cast[ptr Instance](ctx)
  try:
    ins.mario.switchTo(handle)
    ins.mario.closeTab()
    ins.current = ""
  except MarioError: discard

proc opFail(ctx: pointer, why: string) {.nimcall.} =
  ## the controller's answer to any tab failure: hard-kill the browser, restart it later
  let ins = cast[ptr Instance](ctx)
  let left = pmKill(ins.idx)
  gMetrics.addHardKill(ins.idx)
  event(ins.idx, "hardkill", why & " (left " & $left & ")")
  ins.pool.reset()
  ins.current = ""
  ins.needRestart.store(true)

proc ops(): TabOps =
  TabOps(openTab: opOpen, scrub: opScrub, closeTab: opClose, onFailure: opFail)

# ---- starting and restarting an instance

proc browserEnv() =
  putEnv("MOZ_CRASHREPORTER_DISABLE", "1")
  putEnv("MOZ_CRASHREPORTER_NO_REPORT", "1")
  putEnv("MOZ_DISABLE_AUTO_SAFE_MODE", "1")
  putEnv("MOZ_DISABLE_CONTENT_SANDBOX", getEnv("MOZ_DISABLE_CONTENT_SANDBOX", ""))
  if gCfg.flags.headless: putEnv("MOZ_HEADLESS", "1")
  # Firefox 138 and later (and Zen) want this variable for chrome-context scripts; the flag alone is not enough
  if gCfg.flags.allowSystemAccess: putEnv("MOZ_REMOTE_ALLOW_SYSTEM_ACCESS", "1")

proc startInstance(ins: ptr Instance) =
  ## spawn the browser, connect, open the session, adopt its first tab. Raises on failure.
  let t0 = nowMs()
  writeProfile(gCfg, ins.idx)
  browserEnv()
  let args = @[gCfg.zen] & launchArgs(gCfg.flags, gCfg.profileDir(ins.idx))
  let logPath = (if gCfg.logDir.len > 0: gCfg.logDir else: gCfg.profileRoot) / ("browser" & $ins.idx & ".log")
  ins.logPath = logPath
  let pid = pmSpawn(ins.idx, args, logPath)
  if pid < 0: raise newException(IOError, "spawn failed: " & $pid)
  ins.alive.store(true)
  let port = gCfg.basePort + ins.idx
  if ins.mario == nil:
    ins.mario = newMario(port, gCfg.parserPath, gCfg.verifyParser, gCfg.cmdTimeoutMs)
  while true:
    try:
      ins.mario.connect(2500)
      break
    except MarioError as e:
      if not pmAlive(ins.idx):
        raise newException(IOError, "the browser exited during start: " & logTail(logPath, 12))
      if nowMs() - t0 > gCfg.startTimeoutMs: raise newException(IOError, "no Marionette on port " & $port & " after " & $gCfg.startTimeoutMs & " ms: " & e.msg)
      ins.mario.disconnect()
  ins.mario.newSession()
  ins.mario.setTimeouts(gCfg.navTimeoutMs, 15000)
  let handles = ins.mario.windowHandles()
  ins.pool.reset()
  if handles.len > 0:
    ins.current = handles[0]
    ins.mario.switchTo(handles[0])
    ins.pool.adopt(handles[0])
  ins.needRestart.store(false)
  gMetrics.addStart(ins.idx, int(nowMs() - t0))

proc restartInstance(ins: ptr Instance, recycle = false) =
  ## the browser is dead or was killed (or is recycled on purpose): start a new one (a few tries)
  discard pmKill(ins.idx)
  ins.mario.disconnect()
  if recycle: gMetrics.addRecycle(ins.idx) else: gMetrics.addRestart(ins.idx)
  ins.jobsSinceStart = 0
  ins.jobsSinceMinimize = 0
  ins.recyclePending = false
  var lastErr = ""
  for attempt in 1 .. 3:
    try:
      startInstance(ins)
      event(ins.idx, "restarted", "attempt " & $attempt)
      return
    except CatchableError as e:
      lastErr = e.msg
      discard pmKill(ins.idx)
      sleep(200 * attempt)
  raise newException(IOError, "could not restart instance " & $ins.idx & ": " & lastErr)

# ---- one job

const extractJs = """
const nav = (performance.getEntriesByType('navigation')[0] || {});
const want = arguments[0] || '';
const out = {title: document.title, status: nav.responseStatus || 0, url: location.href,
             bytes: document.documentElement ? document.documentElement.outerHTML.length : 0};
if (want.indexOf('text') >= 0) out.text = document.body ? document.body.innerText.slice(0, 4000) : '';
return out;
"""

proc runJob(ins: ptr Instance, job: Job): JobResult =
  result.job = job
  result.inst = ins.idx
  let t0 = nowMs()
  var lease: Lease
  var haveLease = false
  var tabFailed = false
  try:
    lease = ins.pool.acquire(job.domain)
    haveLease = true
    result.reused = lease.reused
    result.acquireMs = float(nowMs() - t0)
    if ins.current != lease.handle:
      ins.mario.switchTo(lease.handle)
      ins.current = lease.handle
    let t1 = nowMs()
    ins.mario.navigate(job.url, gCfg.navTimeoutMs)
    result.navMs = float(nowMs() - t1)
    let t2 = nowMs()
    let info = ins.mario.execute(extractJs, %*[job.extract])
    result.extractMs = float(nowMs() - t2)
    result.title = info{"title"}.getStr
    result.status = info{"status"}.getInt
    result.bytes = info{"bytes"}.getInt
    result.finalUrl = info{"url"}.getStr
    result.text = info{"text"}.getStr
    result.ok = true
  except MarioError as e:
    result.error = e.msg
    tabFailed = isTabFailure(e)
  except PoolError as e:
    result.error = e.msg
  except CatchableError as e:
    result.error = e.msg
    tabFailed = true
  if haveLease:
    let t3 = nowMs()
    ins.pool.release(lease, ok = not tabFailed)      # scrub, or the hard kill on a failed tab
    result.scrubMs = float(nowMs() - t3)
    if ins.needRestart.load:
      result.ok = false
      if result.error.len == 0: result.error = "the browser failed while the tab was scrubbed"
  result.totalMs = float(nowMs() - t0)

# ---- the thread of an instance

proc snapshot(ins: ptr Instance) =
  let st = pmStats(ins.idx)
  let pid = pmPid(ins.idx)
  var pss = 0
  var procs = 0
  if pid > 0:
    let g = groupPssKb(pid)    # the group id is the pid: the browser calls setsid
    pss = g.pss
    procs = g.procs
  gMetrics.sample(ins.idx, InstSample(pid: pid, live: st.live, zombies: st.zombies, procs: procs, pssKb: pss, rssKb: st.rssKb, cpuTicks: st.cpuTicks))

proc instanceMain(idx: int) {.thread.} =
  {.cast(gcsafe).}:
    let ins = addr gInst[idx]
    try:
      startInstance(ins)
      discard gStarted.fetchAdd(1)
    except CatchableError as e:
      logLine "instance " & $idx & " could not start: " & e.msg
      event(idx, "start-failed", e.msg)
      ins.alive.store(false)
      discard gStarted.fetchAdd(1)
      return
    var idleSince = nowMs()
    while not gStop.load:
      if ins.needRestart.load or not pmAlive(idx):
        try: restartInstance(ins, recycle = ins.recyclePending and pmAlive(idx))
        except CatchableError as e:
          logLine e.msg
          event(idx, "dead", e.msg)
          ins.alive.store(false)
          break
      var job: Job
      case gQueue.take(idx, ins.pool.domains(), job)
      of trDone: break
      of trWait:
        sleep(2)
        if nowMs() - idleSince > 5000:
          idleSince = nowMs()
          try: discard ins.mario.title()
          except CatchableError as e:
            event(idx, "ping-failed", e.msg)
            ins.needRestart.store(true)
        continue
      of trJob:
        ins.busySince.store(nowMs())
        let r = runJob(ins, job)
        ins.busySince.store(0)
        idleSince = nowMs()
        gMetrics.recordJob(idx, r.ok, r.totalMs, r.acquireMs, r.navMs, r.extractMs, r.scrubMs, r.reused)
        emitResult(r)
        gQueue.complete(job, r.ok, r.error)
        if gCfg.minimizeEvery > 0 and r.ok:
          inc ins.jobsSinceMinimize
          if ins.jobsSinceMinimize >= gCfg.minimizeEvery:
            ins.jobsSinceMinimize = 0
            try: discard ins.mario.minimizeMemory()
            except CatchableError as e: logLine "minimize: " & e.msg
        # recycle policy: a browser that grows is replaced between two jobs
        inc ins.jobsSinceStart
        if not ins.needRestart.load:
          var why = ""
          if gCfg.recycleJobs > 0 and ins.jobsSinceStart >= gCfg.recycleJobs:
            why = "after " & $ins.jobsSinceStart & " jobs"
          elif gCfg.recycleMb > 0 and ins.jobsSinceStart mod 10 == 0:
            let pid = pmPid(idx)
            if pid > 0 and groupPssKb(pid).pss div 1024 > gCfg.recycleMb:
              try: discard ins.mario.minimizeMemory()      # one memory-pressure first
              except CatchableError as e: logLine "minimize: " & e.msg
              let after = groupPssKb(pid).pss div 1024
              if after > gCfg.recycleMb: why = "PSS " & $after & " MB after a memory-pressure notification"
          if why.len > 0:
            event(idx, "recycle", why)
            ins.recyclePending = true
            ins.needRestart.store(true)
    # the end: the browser goes with the thread
    snapshot(ins)
    discard pmKill(idx)
    ins.alive.store(false)

# ---- running a batch

proc openOutputs() =
  if gCfg.metricsFile.len > 0:
    gMetricsFile = open(gCfg.metricsFile, fmWrite)
    gHaveMetricsFile = true

proc runJobs*(jobs: seq[Job], rules: seq[tuple[domain: string, delayMs: int]], resultsPath = "", intervalS = 5, durationS = 0): JsonNode =
  ## Run the jobs on gCfg.instances browsers. Returns the summary. The jobs may be many: they are
  ## submitted from here, one by one, while the instances work (backpressure).
  initLock gOutLock
  gStop.store(false)
  gStarted.store(0)
  let n = min(gCfg.instances, MaxInst)
  initQueue(gQueue, n, gCfg.queueCap, gCfg.maxRetries, gCfg.backoffMs, gCfg.defaultDelayMs)
  for r in rules: gQueue.setRule(r.domain, r.delayMs)
  initMetrics(gMetrics, n)
  createDir(gCfg.profileRoot)
  openOutputs()
  if resultsPath.len > 0:
    gResultsFile = open(resultsPath, fmWrite)
    gHaveResults = true
  pmInstall()
  pmGraceful(true)
  for i in 0 ..< n:
    gInst[i].idx = i
    initPool(gInst[i].pool, gCfg.maxTabs, ops(), addr gInst[i])
    createThread(gThreads[i], instanceMain, i)
  var submitted = 0
  var lastTick = nowMs()
  var lastWedgeCheck = nowMs()
  # submit from a separate thread of control: here, between monitor rounds
  var next = 0
  var allSubmitted = false
  let startMs = nowMs()
  var drained = false
  while true:
    # feed the queue without blocking the monitor for long: submit blocks only when full
    var fed = 0
    while next < jobs.len and fed < 64 and gQueue.pendingCount() < gCfg.queueCap:
      var j = jobs[next]
      j.id = next
      if not gQueue.submit(j): break
      inc next
      inc fed
    if durationS > 0 and not allSubmitted and nowMs() - startMs > durationS * 1000:
      next = jobs.len                      # time is up: stop submitting, let the queue run dry
    if next >= jobs.len and not allSubmitted:
      allSubmitted = true
      gQueue.close()
    if pmDrainRequested() and not drained:
      drained = true
      gQueue.requestDrain()
      event(-1, "drain", "signal received: running jobs finish, the rest is written to the remaining file")
    let now = nowMs()
    # the monitor: a wedged instance is hard-killed; its thread sees the socket close and restarts it
    if now - lastWedgeCheck > 500:
      lastWedgeCheck = now
      for i in 0 ..< n:
        let b = gInst[i].busySince.load
        if b > 0 and now - b > gCfg.wedgeMs:
          let left = pmKill(i)
          gMetrics.addWedgeKill(i)
          event(i, "wedged", "job running for " & $(now - b) & " ms; hard kill, left " & $left)
          gInst[i].busySince.store(0)
    if now - lastTick > intervalS * 1000:
      lastTick = now
      for i in 0 ..< n: snapshot(addr gInst[i])
      let z = ownZombies()
      gMetrics.noteZombies(z)
      let t = gMetrics.tick(%*{"queue_pending": gQueue.pendingCount(), "inflight": gQueue.inflightCount(), "own_zombies": z})
      emitMetric(t)
      if not gQuiet: stderr.writeLine "tick " & $t{"t"} & " s  " & $t{"jobs_per_s"} & " jobs/s  p95 " & $t{"latency_ms"}{"p95"} & " ms  ok " & $t{"ok"} & " failed " & $t{"failed"} & " pss " & $t{"pss_total_kb"} & " kB"
    var running = 0
    for i in 0 ..< n:
      if gInst[i].alive.load: inc running
    # done when every thread ended
    var allDone = true
    for i in 0 ..< n:
      if gThreads[i].running: allDone = false
    if allDone: break
    if running == 0 and gStarted.load >= n and next < jobs.len:
      # every instance is dead: nothing will take the rest
      gStop.store(true)
      event(-1, "all-dead", "no instance left; " & $(jobs.len - next) & " jobs not run")
      break
    sleep(5)
  for i in 0 ..< n: joinThread(gThreads[i])
  for i in 0 ..< n: snapshot(addr gInst[i])
  let left = pmKillAll()
  let z = ownZombies()
  gMetrics.noteZombies(z)
  let st = gQueue.stats()
  let dead = gQueue.dead()
  var deadJ = newJArray()
  for d in dead: deadJ.add %*{"url": d.job.url, "tries": d.job.tries, "error": d.error}
  let remaining = gQueue.remaining()
  var pRestarts, pFallbacks = 0
  for i in 0 ..< n:
    if gInst[i].mario != nil:
      pRestarts += gInst[i].mario.parserRestarts
      pFallbacks += gInst[i].mario.parserFallbacks
  result = gMetrics.summary(%*{"wall_s": ((nowMs() - startMs).float / 1000.0).round(2), "instances_n": n, "tabs": gCfg.maxTabs,
    "submitted": st.submitted, "retried": st.retried, "dead": st.dead, "steals": st.steals, "affinity_hits": st.affinityHits,
    "own_takes": st.ownTakes, "backpressure_waits": st.blocked, "left_after_kill": left, "own_zombies_end": z,
    "dead_letter": deadJ, "not_started": remaining.len, "drained": drained, "parser_restarts": pRestarts, "parser_fallbacks": pFallbacks,
    "parser": (if gCfg.parserPath.len > 0: "mojo worker" else: "std/json")})
  emitMetric(result)
  if gCfg.deadFile.len > 0 and dead.len > 0:
    let f = open(gCfg.deadFile, fmWrite)
    for d in dead: f.writeLine $(%*{"url": d.job.url, "tries": d.job.tries, "error": d.error})
    f.close()
  if drained and remaining.len > 0:
    let f = open(gCfg.profileRoot / "remaining.txt", fmWrite)
    for j in remaining: f.writeLine j.url
    f.close()
  if gHaveResults: gResultsFile.close()
  if gHaveMetricsFile: gMetricsFile.close()
  for i in 0 ..< n:
    if gInst[i].mario != nil: gInst[i].mario.shutdown()

proc mismatchCount*(): int =
  for i in 0 ..< MaxInst:
    if gInst[i].mario != nil: result += gInst[i].mario.mismatches

# ---- single-instance helpers for the CLI (hold, bench, probe)

proc startOne*(idx = 0): ptr Instance =
  ## start instance idx on the calling thread (which must live as long as the engine)
  initLock gOutLock
  createDir(gCfg.profileRoot)
  gInst[idx].idx = idx
  initPool(gInst[idx].pool, gCfg.maxTabs, ops(), addr gInst[idx])
  initMetrics(gMetrics, max(1, idx + 1))
  pmInstall()
  result = addr gInst[idx]
  startInstance(result)

proc runOne*(ins: ptr Instance, url: string, id = 0): JobResult =
  runJob(ins, Job(id: id, url: url, domain: domainOf(url), extract: "title,status,bytes"))

proc marioOf*(ins: ptr Instance): ref Mario = ins.mario
proc poolOf*(ins: ptr Instance): ptr TabPool = addr ins.pool
proc restartOne*(ins: ptr Instance) = restartInstance(ins)
proc needsRestart*(ins: ptr Instance): bool = ins.needRestart.load
