## jobqueue.nim: the sharded job queue of the supervisor.
##
## * one shard per browser instance; a job goes to the shard its domain hashes to, so one
##   domain keeps meeting the same instance (and its open tab)
## * an instance takes from its own shard first, preferring a job whose domain it has a tab
##   for; when its shard has nothing it may run, it steals from the fullest other shard
##   (from the back, so the owner keeps the front)
## * per-domain politeness: a domain's jobs start at least `delay` ms apart, across all instances
## * backpressure: submit blocks while the queue holds `cap` jobs
## * a failed job comes back after an exponential backoff, up to `maxRetries` times, then it
##   goes to the dead-letter list
## * drain: no new job starts; the ones running finish; what is left is handed back
import std/[locks, tables, hashes, monotimes, times, os, deques, sets, strutils]

type
  Job* = object
    id*: int
    url*: string
    domain*: string
    tries*: int              ## failures so far
    notBeforeMs*: int64
    enqueuedMs*: int64
    extract*: string         ## what to take from the page: "title,status,bytes,text,html"
    lastError*: string

  DomainRule* = object
    delayMs*: int            ## minimum time between two starts for the domain

  DeadJob* = object
    job*: Job
    error*: string

  QueueStats* = object
    submitted*, completed*, failed*, retried*, dead*, steals*, affinityHits*, ownTakes*, blocked*: int

  JobQueue* = object
    lock: Lock
    shards: seq[Deque[Job]]
    cap: int
    pending: int
    inflight: int
    closed: bool
    draining: bool
    nextAt: Table[string, int64]
    rules: Table[string, DomainRule]
    defaultDelayMs: int
    maxRetries: int
    backoffMs: int
    deadJobs: seq[DeadJob]
    stats: QueueStats

proc nowMs*(): int64 = getMonoTime().ticks div 1_000_000

proc domainOf*(url: string): string =
  ## the host of a URL ("" for about: pages, whose "domain" is the scheme)
  let i = url.find("://")
  if i < 0:
    let c = url.find(':')
    return if c > 0: url[0 ..< c] else: url
  var h = url[i + 3 .. ^1]
  let e = h.find({'/', '?', '#'})
  if e >= 0: h = h[0 ..< e]
  let at = h.rfind('@')
  if at >= 0: h = h[at + 1 .. ^1]
  let colon = h.rfind(':')
  if colon >= 0 and h.find(']') < colon: h = h[0 ..< colon]
  h.toLowerAscii

proc shardOf*(domain: string, shards: int): int = abs(hash(domain)) mod max(1, shards)

proc initQueue*(q: var JobQueue, shards, cap, maxRetries, backoffMs, defaultDelayMs: int) =
  initLock q.lock
  q.shards = newSeq[Deque[Job]](max(1, shards))
  for i in 0 ..< q.shards.len: q.shards[i] = initDeque[Job]()
  q.cap = max(1, cap)
  q.maxRetries = maxRetries
  q.backoffMs = backoffMs
  q.defaultDelayMs = defaultDelayMs
  q.nextAt = initTable[string, int64]()
  q.rules = initTable[string, DomainRule]()

proc setRule*(q: var JobQueue, domain: string, delayMs: int) =
  withLock q.lock: q.rules[domain] = DomainRule(delayMs: delayMs)

proc submit*(q: var JobQueue, j: Job): bool =
  ## Blocks while the queue is full (backpressure). False if the queue is closed or draining.
  var job = j
  job.domain = domainOf(job.url)
  var blocked = false
  while true:
    locks.acquire q.lock
    if q.closed or q.draining:
      locks.release q.lock
      return false
    if q.pending < q.cap:
      job.enqueuedMs = nowMs()
      q.shards[shardOf(job.domain, q.shards.len)].addLast job
      inc q.pending
      inc q.stats.submitted
      if blocked: inc q.stats.blocked
      locks.release q.lock
      return true
    locks.release q.lock
    blocked = true
    sleep(2)

proc close*(q: var JobQueue) =
  ## no more jobs will be submitted
  withLock q.lock: q.closed = true

proc requestDrain*(q: var JobQueue) =
  withLock q.lock: q.draining = true

proc isDraining*(q: var JobQueue): bool =
  withLock q.lock: result = q.draining

proc delayFor(q: JobQueue, domain: string): int =
  if q.rules.hasKey(domain): q.rules[domain].delayMs else: q.defaultDelayMs

proc eligible(q: JobQueue, j: Job, now: int64): bool =
  j.notBeforeMs <= now and q.nextAt.getOrDefault(j.domain, 0'i64) <= now

proc startJob(q: var JobQueue, j: Job, now: int64) =
  dec q.pending
  inc q.inflight
  let d = q.delayFor(j.domain)
  if d > 0: q.nextAt[j.domain] = now + d

type TakeResult* = enum trJob, trWait, trDone

proc take*(q: var JobQueue, inst: int, warm: seq[string], job: var Job): TakeResult =
  ## One try. trJob: `job` is set. trWait: nothing may start yet. trDone: nothing will ever come.
  let warmSet = warm.toHashSet
  locks.acquire q.lock
  defer: locks.release q.lock
  if q.draining: return trDone
  let now = nowMs()
  let own = inst mod q.shards.len
  # 1. own shard: a job for a domain this instance has a tab for, else the first that may start
  var pick = -1
  var firstOk = -1
  var scanned = 0
  for i in 0 ..< q.shards[own].len:
    if scanned >= 64: break
    inc scanned
    let j = q.shards[own][i]
    if not q.eligible(j, now): continue
    if firstOk < 0: firstOk = i
    if j.domain in warmSet:
      pick = i
      break
  if pick >= 0 or firstOk >= 0:
    let idx = if pick >= 0: pick else: firstOk
    job = q.shards[own][idx]
    q.shards[own].del(idx)
    q.startJob(job, now)
    if pick >= 0: inc q.stats.affinityHits
    inc q.stats.ownTakes
    return trJob
  # 2. steal from the fullest other shard, from the back
  var best = -1
  var bestLen = 0
  for s in 0 ..< q.shards.len:
    if s != own and q.shards[s].len > bestLen:
      best = s
      bestLen = q.shards[s].len
  if best >= 0:
    var scanned2 = 0
    var i = q.shards[best].len - 1
    while i >= 0 and scanned2 < 64:
      inc scanned2
      let j = q.shards[best][i]
      if q.eligible(j, now):
        job = j
        q.shards[best].del(i)
        q.startJob(job, now)
        inc q.stats.steals
        return trJob
      dec i
  if q.pending == 0 and q.inflight == 0 and q.closed: return trDone
  trWait

proc complete*(q: var JobQueue, j: Job, ok: bool, error = "") =
  ## A job finished. On failure it is queued again after a backoff, or dead-lettered.
  withLock q.lock:
    dec q.inflight
    if ok:
      inc q.stats.completed
      return
    inc q.stats.failed
    var r = j
    inc r.tries
    r.lastError = error
    if r.tries > q.maxRetries:
      inc q.stats.dead
      q.deadJobs.add DeadJob(job: r, error: error)
    else:
      inc q.stats.retried
      let backoff = q.backoffMs * (1 shl min(r.tries - 1, 10))
      r.notBeforeMs = nowMs() + backoff
      q.shards[shardOf(r.domain, q.shards.len)].addLast r
      inc q.pending                       # a retry may exceed the cap: it was in flight already

proc stats*(q: var JobQueue): QueueStats = withLock q.lock: result = q.stats
proc pendingCount*(q: var JobQueue): int = withLock q.lock: result = q.pending
proc inflightCount*(q: var JobQueue): int = withLock q.lock: result = q.inflight
proc dead*(q: var JobQueue): seq[DeadJob] = withLock q.lock: result = q.deadJobs

proc remaining*(q: var JobQueue): seq[Job] =
  ## what was never started (after a drain)
  withLock q.lock:
    for s in q.shards:
      for j in s: result.add j

proc shardSizes*(q: var JobQueue): seq[int] =
  withLock q.lock:
    for s in q.shards: result.add s.len
