## metrics.nim: what the supervisor measures. Written as JSON lines while it runs and as a
## summary at the end. Latencies are wall-clock milliseconds of a whole job (take a tab,
## navigate, extract, scrub).
import std/[json, locks, algorithm, strutils, math, monotimes, times]

type
  InstSample* = object
    pid*, live*, zombies*, procs*: int
    pssKb*, rssKb*: int
    cpuTicks*: int

  InstMetrics* = object
    jobs*, failures*, restarts*, recycles*, wedgeKills*, hardKills*: int
    busyMs*: int64
    last*: InstSample
    maxPssKb*: int
    cpuBase*: int          ## ticks of browser processes that are gone (before a restart)
    startMs*: seq[int]     ## spawn to ready, per start

  Metrics* = object
    lock: Lock
    t0: int64
    lat: seq[float]               ## successful jobs, ms
    windowLat: seq[float]
    navMs, acquireMs, extractMs, scrubMs: seq[float]
    coldLat, reusedLat: seq[float]
    ok*, failed*: int
    windowOk: int
    windowStart: int64
    inst*: array[64, InstMetrics]
    nInst*: int
    zombiePeak*: int
    pssPeakTotalKb*: int

proc monoMs(): int64 = getMonoTime().ticks div 1_000_000

proc initMetrics*(m: var Metrics, instances: int) =
  initLock m.lock
  m.t0 = monoMs()
  m.windowStart = m.t0
  m.nInst = instances

proc percentile*(sorted: seq[float], q: float): float =
  if sorted.len == 0: return 0
  let idx = min(sorted.len - 1, max(0, int(ceil(q * sorted.len.float)) - 1))
  sorted[idx]

proc quant(xs: seq[float]): JsonNode =
  var s = xs
  s.sort
  %*{"n": s.len, "p50": percentile(s, 0.50).round(2), "p95": percentile(s, 0.95).round(2),
     "p99": percentile(s, 0.99).round(2), "max": (if s.len > 0: s[^1] else: 0.0).round(2),
     "mean": (if s.len > 0: (s.sum / s.len.float) else: 0.0).round(2)}

proc recordJob*(m: var Metrics, inst: int, ok: bool, totalMs, acquireMs, navMs, extractMs, scrubMs: float, reused: bool) =
  withLock m.lock:
    inc m.inst[inst].jobs
    if ok:
      inc m.ok
      inc m.windowOk
      m.lat.add totalMs
      m.windowLat.add totalMs
      m.acquireMs.add acquireMs
      m.navMs.add navMs
      m.extractMs.add extractMs
      m.scrubMs.add scrubMs
      if reused: m.reusedLat.add totalMs else: m.coldLat.add totalMs
    else:
      inc m.failed
      inc m.inst[inst].failures
    m.inst[inst].busyMs += int64(totalMs)

proc addRestart*(m: var Metrics, inst: int) = withLock m.lock: inc m.inst[inst].restarts
proc addRecycle*(m: var Metrics, inst: int) = withLock m.lock: inc m.inst[inst].recycles
proc addHardKill*(m: var Metrics, inst: int) = withLock m.lock: inc m.inst[inst].hardKills
proc addWedgeKill*(m: var Metrics, inst: int) = withLock m.lock: inc m.inst[inst].wedgeKills
proc addStart*(m: var Metrics, inst, ms: int) = withLock m.lock: m.inst[inst].startMs.add ms

proc sample*(m: var Metrics, inst: int, s: InstSample) =
  withLock m.lock:
    var im = addr m.inst[inst]
    if s.cpuTicks < im.last.cpuTicks: im.cpuBase += im.last.cpuTicks   # the processes were replaced
    im.last = s
    im.maxPssKb = max(im.maxPssKb, s.pssKb)

proc noteZombies*(m: var Metrics, z: int) =
  withLock m.lock: m.zombiePeak = max(m.zombiePeak, z)

proc cpuMs*(im: InstMetrics): int = (im.cpuBase + im.last.cpuTicks) * 10   # 100 ticks a second

proc tick*(m: var Metrics, extra: JsonNode): JsonNode =
  ## one interval: what happened since the last tick
  withLock m.lock:
    let now = monoMs()
    let dt = max(1, now - m.windowStart).float / 1000.0
    var insts = newJArray()
    var totalPss = 0
    for i in 0 ..< m.nInst:
      let im = m.inst[i]
      totalPss += im.last.pssKb
      insts.add %*{"i": i, "pid": im.last.pid, "procs": im.last.live, "zombies": im.last.zombies,
                   "pss_kb": im.last.pssKb, "rss_kb": im.last.rssKb, "jobs": im.jobs, "fail": im.failures, "restarts": im.restarts}
    m.pssPeakTotalKb = max(m.pssPeakTotalKb, totalPss)
    result = %*{"type": "tick", "t": ((now - m.t0).float / 1000.0).round(1), "jobs_per_s": (m.windowOk.float / dt).round(2),
                "ok": m.ok, "failed": m.failed, "latency_ms": quant(m.windowLat), "pss_total_kb": totalPss, "instances": insts}
    if extra != nil:
      for k, v in extra: result[k] = v
    m.windowLat.setLen(0)
    m.windowOk = 0
    m.windowStart = now

proc summary*(m: var Metrics, extra: JsonNode): JsonNode =
  withLock m.lock:
    let secs = max(1, monoMs() - m.t0).float / 1000.0
    var insts = newJArray()
    var jobsOk = 0
    var cpu = 0
    for i in 0 ..< m.nInst:
      let im = m.inst[i]
      cpu += im.cpuMs
      var startAvg = 0.0
      if im.startMs.len > 0: startAvg = im.startMs.sum.float / im.startMs.len.float
      insts.add %*{"i": i, "jobs": im.jobs, "failures": im.failures, "restarts": im.restarts, "recycles": im.recycles, "hard_kills": im.hardKills,
                   "wedge_kills": im.wedgeKills, "busy_s": (im.busyMs.float / 1000.0).round(1), "pss_kb_last": im.last.pssKb,
                   "pss_kb_max": im.maxPssKb, "start_ms_avg": startAvg.round(0), "cpu_ms": im.cpuMs}
      jobsOk += im.jobs - im.failures
    result = %*{"type": "summary", "seconds": secs.round(2), "ok": m.ok, "failed": m.failed,
                "jobs_per_s": (m.ok.float / secs).round(2), "latency_ms": quant(m.lat), "cold_ms": quant(m.coldLat),
                "reused_ms": quant(m.reusedLat), "nav_ms": quant(m.navMs), "acquire_ms": quant(m.acquireMs),
                "extract_ms": quant(m.extractMs), "scrub_ms": quant(m.scrubMs),
                "reuse_hit_rate": (if m.coldLat.len + m.reusedLat.len > 0: (m.reusedLat.len.float / (m.coldLat.len + m.reusedLat.len).float).round(3) else: 0.0),
                "browser_cpu_ms": cpu, "cpu_ms_per_ok_job": (if m.ok > 0: (cpu.float / m.ok.float).round(2) else: 0.0),
                "pss_peak_total_kb": m.pssPeakTotalKb, "zombie_peak": m.zombiePeak, "instances": insts}
    if extra != nil:
      for k, v in extra: result[k] = v
