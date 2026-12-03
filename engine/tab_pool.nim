## tab_pool.nim: the registry of the tabs of one browser instance.
##
## A table maps a domain to its tabs (handle, free or busy). A request for a domain
## takes a free tab of that domain at once; if there is none and the pool is under its
## maximum a new tab is opened; if the pool is full, a free tab of another domain is
## taken over; if none is free the caller waits. When a tab is given back it is scrubbed
## (cookies, storage, caches) by the isolation callback BEFORE it is marked free, so the
## next user, of any domain, finds nothing of the last. Any failure goes to the failure
## callback (the controller hard-kills the browser and restarts it) and the registry is
## emptied: the handles belong to a browser that is gone.
##
## The pool does no I/O. What it does to a browser is in `TabOps`, plain procs, so a test
## can drive it from many threads with a fake browser.
import std/[locks, tables, strutils, sequtils, monotimes, times, os]

type
  TabState* = enum tsFree, tsBusy

  Tab* = object
    handle*: string
    domain*: string
    state*: TabState
    uses*: int
    generation*: int       ## the browser life this handle belongs to

  TabOps* = object
    ## all of these run WITHOUT the pool lock held
    openTab*: proc(ctx: pointer): string {.nimcall.}                       ## a new tab; its handle
    scrub*: proc(ctx: pointer, handle, domain: string): bool {.nimcall.}   ## false: the tab is no good
    closeTab*: proc(ctx: pointer, handle: string) {.nimcall.}
    onFailure*: proc(ctx: pointer, why: string) {.nimcall.}                ## hard-kill and restart

  PoolStats* = object
    hits*, misses*, steals*, opens*, scrubs*, failures*, waits*: int

  TabPool* = object
    lock: Lock
    cond: Cond
    tabs: Table[string, seq[Tab]]   ## domain -> tabs
    maxTabs: int
    total: int                      ## tabs that exist or are being opened
    generation: int
    ops: TabOps
    ctx: pointer
    stats: PoolStats

  Lease* = object
    handle*: string
    domain*: string
    reused*: bool                   ## a tab of the same domain was free
    generation*: int

  PoolError* = object of CatchableError

proc initPool*(p: var TabPool, maxTabs: int, ops: TabOps, ctx: pointer = nil) =
  initLock p.lock
  initCond p.cond
  p.tabs = initTable[string, seq[Tab]]()
  p.maxTabs = max(1, maxTabs)
  p.ops = ops
  p.ctx = ctx

proc nowMs(): int64 = getMonoTime().ticks div 1_000_000

proc stats*(p: var TabPool): PoolStats =
  withLock p.lock: result = p.stats

proc size*(p: var TabPool): int =
  withLock p.lock: result = p.total

proc domains*(p: var TabPool): seq[string] =
  ## the domains that have a tab (for affinity: a job for one of them hits)
  withLock p.lock:
    for d, ts in p.tabs:
      if ts.len > 0: result.add d

proc adopt*(p: var TabPool, handle: string) =
  ## a tab that exists already (the one the browser starts with), free, no domain
  withLock p.lock:
    p.tabs.mgetOrPut("", @[]).add Tab(handle: handle, domain: "", state: tsFree, generation: p.generation)
    inc p.total

proc takeFree(p: var TabPool, domain: string, lease: var Lease): bool =
  ## under the lock: a free tab of the domain, else (when full) any free tab
  if p.tabs.hasKey(domain):
    for t in p.tabs[domain].mitems:
      if t.state == tsFree:
        t.state = tsBusy
        inc t.uses
        lease = Lease(handle: t.handle, domain: domain, reused: true, generation: t.generation)
        inc p.stats.hits
        return true
  # the tab the browser started with has no domain yet: use it before opening another
  if p.tabs.hasKey(""):
    for i in 0 ..< p.tabs[""].len:
      if p.tabs[""][i].state == tsFree:
        var t = p.tabs[""][i]
        p.tabs[""].delete(i)
        if p.tabs[""].len == 0: p.tabs.del("")
        t.state = tsBusy
        t.domain = domain
        inc t.uses
        p.tabs.mgetOrPut(domain, @[]).add t
        lease = Lease(handle: t.handle, domain: domain, reused: false, generation: t.generation)
        inc p.stats.misses
        return true
  if p.total >= p.maxTabs:
    for d in p.tabs.keys.toSeq:
      for i in 0 ..< p.tabs[d].len:
        if p.tabs[d][i].state == tsFree:
          var t = p.tabs[d][i]
          p.tabs[d].delete(i)
          if p.tabs[d].len == 0: p.tabs.del(d)
          t.state = tsBusy
          t.domain = domain
          inc t.uses
          p.tabs.mgetOrPut(domain, @[]).add t
          lease = Lease(handle: t.handle, domain: domain, reused: false, generation: t.generation)
          inc p.stats.steals
          inc p.stats.misses
          return true
  false

proc acquire*(p: var TabPool, domain: string, waitMs = 30000): Lease =
  ## A tab for the domain. Raises PoolError if none frees up in waitMs; whatever
  ## openTab raises goes through (after the failure callback ran).
  let deadline = nowMs() + waitMs
  while true:
    var lease: Lease
    var mayOpen = false
    var gen = 0
    locks.acquire p.lock
    if p.takeFree(domain, lease):
      locks.release p.lock
      return lease
    if p.total < p.maxTabs:
      inc p.total                       # reserve the slot while the tab opens
      mayOpen = true
      gen = p.generation
      inc p.stats.misses
      inc p.stats.opens
    else:
      inc p.stats.waits
    locks.release p.lock
    if mayOpen:
      var handle = ""
      try:
        handle = p.ops.openTab(p.ctx)
      except CatchableError as e:
        withLock p.lock: dec p.total
        p.ops.onFailure(p.ctx, "open tab failed: " & e.msg)
        raise
      withLock p.lock:
        if gen != p.generation:
          dec p.total
          raise newException(PoolError, "the browser was restarted while a tab opened")
        p.tabs.mgetOrPut(domain, @[]).add Tab(handle: handle, domain: domain, state: tsBusy, uses: 1, generation: gen)
      return Lease(handle: handle, domain: domain, reused: false, generation: gen)
    if nowMs() > deadline:
      raise newException(PoolError, "no tab free for " & domain & " within " & $waitMs & " ms")
    sleep(1)

proc markFree(p: var TabPool, l: Lease) =
  ## under the lock
  if l.generation != p.generation: return
  if p.tabs.hasKey(l.domain):
    for t in p.tabs[l.domain].mitems:
      if t.handle == l.handle: t.state = tsFree

proc release*(p: var TabPool, l: Lease, ok = true) =
  ## Give the tab back. With ok = false the tab (and so the browser) is declared
  ## failed. Otherwise the tab is scrubbed first; if the scrub fails the browser is
  ## declared failed too, since the tab can not be trusted to be clean.
  if l.generation != p.generation: return          # a browser that is gone: nothing to give back
  if not ok:
    withLock p.lock: inc p.stats.failures
    p.ops.onFailure(p.ctx, "tab failed: " & l.handle)
    return
  var clean = false
  try:
    clean = p.ops.scrub(p.ctx, l.handle, l.domain)
  except CatchableError:
    clean = false
  withLock p.lock: inc p.stats.scrubs
  if not clean:
    withLock p.lock: inc p.stats.failures
    p.ops.onFailure(p.ctx, "scrub failed: " & l.handle)
    return
  withLock p.lock:
    p.markFree(l)
  signal p.cond

proc reset*(p: var TabPool) =
  ## the browser was killed and restarted: every handle is stale
  withLock p.lock:
    p.tabs.clear()
    p.total = 0
    inc p.generation

proc generation*(p: var TabPool): int =
  withLock p.lock: result = p.generation

proc closeAll*(p: var TabPool) =
  var handles: seq[string]
  withLock p.lock:
    for ts in p.tabs.values:
      for t in ts: handles.add t.handle
    p.tabs.clear()
    p.total = 0
  for h in handles:
    try: p.ops.closeTab(p.ctx, h) except CatchableError: discard
