## pool_test.nim: the tab pool against a fake browser, from many threads.
## nim c --threads:on -r engine/tests/pool_test.nim
import std/[locks, tables, strutils, os, atomics, random, sets]
import ../tab_pool

var
  fakeLock: Lock
  nextHandle = 0
  dirty = initTable[string, bool]()       # handle -> used since its last scrub
  leased = initHashSet[string]()          # handles in use right now
  violations = 0
  scrubs = 0
  opens = 0
  failuresSeen = 0
  scrubFailEvery = 0
  openFailAt = -1
  restarts = 0
  gen = 0

proc fakeOpen(ctx: pointer): string =
  withLock fakeLock:
    inc opens
    if opens == openFailAt: raise newException(IOError, "fake: could not open a tab")
    inc nextHandle
    result = "h" & $nextHandle & "g" & $gen
    dirty[result] = false

proc fakeScrub(ctx: pointer, handle, domain: string): bool =
  withLock fakeLock:
    inc scrubs
    if scrubFailEvery > 0 and scrubs mod scrubFailEvery == 0: return false
    dirty[handle] = false
    result = true

proc fakeClose(ctx: pointer, handle: string) = discard

var poolPtr: ptr TabPool

proc fakeFail(ctx: pointer, why: string) =
  # what the controller does: the browser is killed, a new one starts: every handle is gone
  withLock fakeLock:
    inc failuresSeen
    inc restarts
    inc gen
    leased.clear()
    dirty.clear()
  poolPtr[].reset()

proc worker(id: int) {.thread.} =
  {.cast(gcsafe).}:
    var rng = initRand(id + 1)
    let domains = ["a.test", "b.test", "c.test", "d.test", "e.test", "f.test"]
    for i in 0 ..< 1500:
      let d = domains[rng.rand(domains.high)]
      var lease: Lease
      try:
        lease = poolPtr[].acquire(d, 20000)
      except CatchableError:
        continue                                     # an open that failed, or a restart in between
      var bad = false
      withLock fakeLock:
        # a tab is never in two hands, and never comes back dirty
        if lease.handle in leased: bad = true
        leased.incl lease.handle
        if dirty.getOrDefault(lease.handle, false): bad = true
        dirty[lease.handle] = true
        if bad: inc violations
      if rng.rand(100) < 1:
        withLock fakeLock: leased.excl lease.handle
        poolPtr[].release(lease, ok = false)          # the tab failed
      else:
        sleep(rng.rand(2))
        withLock fakeLock: leased.excl lease.handle
        poolPtr[].release(lease)

proc run(name: string, threads, maxTabs: int): int =
  var pool: TabPool
  poolPtr = addr pool
  nextHandle = 0; opens = 0; scrubs = 0; failuresSeen = 0; violations = 0; restarts = 0
  dirty.clear(); leased.clear()
  initPool(pool, maxTabs, TabOps(openTab: fakeOpen, scrub: fakeScrub, closeTab: fakeClose, onFailure: fakeFail))
  var ths = newSeq[Thread[int]](threads)
  for i in 0 ..< threads: createThread(ths[i], worker, i)
  for i in 0 ..< threads: joinThread(ths[i])
  let st = pool.stats
  let total = pool.size
  echo name & ": threads " & $threads & ", max tabs " & $maxTabs & ", opened " & $opens & ", hits " & $st.hits & ", steals " & $st.steals & ", misses " & $st.misses &
    ", scrubs " & $scrubs & ", failures " & $failuresSeen & ", violations " & $violations & ", tabs at the end " & $total
  if violations > 0: (echo "FAIL: a tab was in two hands or came back dirty"; return 1)
  if total > maxTabs: (echo "FAIL: more tabs than the maximum"; return 1)
  0

proc main() =
  initLock fakeLock
  var bad = 0
  bad += run("one thread", 1, 3)
  bad += run("8 threads, 4 tabs", 8, 4)
  bad += run("16 threads, 2 tabs", 16, 2)
  scrubFailEvery = 37
  bad += run("8 threads, scrub fails now and then", 8, 4)
  scrubFailEvery = 0
  openFailAt = 50
  bad += run("8 threads, one open fails", 8, 4)
  # a lease from before a restart is ignored, not an error
  block:
    var pool: TabPool
    poolPtr = addr pool
    initPool(pool, 2, TabOps(openTab: fakeOpen, scrub: fakeScrub, closeTab: fakeClose, onFailure: fakeFail))
    let l = pool.acquire("x.test")
    pool.reset()
    pool.release(l)
    if pool.size != 0: (echo "FAIL: a stale lease changed the pool"; inc bad)
    let l2 = pool.acquire("x.test")
    pool.release(l2)
    let l3 = pool.acquire("x.test")
    if not l3.reused: (echo "FAIL: a free tab of the same domain was not reused"; inc bad)
    echo "stale lease and reuse: ok"
  if bad > 0: quit(1)
  echo "tab pool: all passed"

main()
