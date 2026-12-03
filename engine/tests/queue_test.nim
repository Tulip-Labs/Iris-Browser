## queue_test.nim: the sharded job queue, and the job-file format.
## nim c --threads:on -r engine/tests/queue_test.nim
import std/[strutils, os, locks, sets, tables]
import ../jobqueue, ../jobfile

var bad = 0
proc check(ok: bool, what: string) =
  if not ok:
    echo "FAIL: " & what
    inc bad

proc job(url: string): Job = Job(url: url)

proc main() =
  check(domainOf("http://Site1.test:9101/a?b=c") == "site1.test", "domainOf host and port")
  check(domainOf("https://user:pw@x.org/p") == "x.org", "domainOf userinfo")
  check(domainOf("about:crashcontent") == "about", "domainOf about:")
  check(domainOf("http://[::1]:80/") == "[::1]", "domainOf ipv6")

  # sharding keeps a domain on one shard
  var q: JobQueue
  initQueue(q, 4, 100, 2, 10, 0)
  for i in 0 ..< 40: check(q.submit(job("http://s" & $(i mod 5) & ".test/p" & $i)), "submit")
  let sizes = q.shardSizes
  check(sizes.len == 4 and sizes[0] + sizes[1] + sizes[2] + sizes[3] == 40, "40 jobs in 4 shards")
  var taken = 0
  var j0: Job
  for s in 0 ..< 4:
    while q.take(s, @[], j0) == trJob:
      inc taken
      q.complete(j0, true)
  check(taken == 40, "all 40 jobs came out")
  check(q.stats.completed == 40, "completed counted")

  # affinity: a warm domain is preferred inside the shard
  var q2: JobQueue
  initQueue(q2, 1, 100, 0, 10, 0)
  for u in ["http://a.test/1", "http://b.test/1", "http://c.test/1"]: discard q2.submit(job(u))
  var j: Job
  check(q2.take(0, @["c.test"], j) == trJob and j.domain == "c.test", "warm domain first")
  check(q2.take(0, @[], j) == trJob and j.domain == "a.test", "else the oldest")

  # stealing
  var q3: JobQueue
  initQueue(q3, 3, 100, 0, 10, 0)
  for i in 0 ..< 12: discard q3.submit(job("http://only.test/" & $i))   # all on one shard
  let owner = shardOf("only.test", 3)
  let thief = (owner + 1) mod 3
  check(q3.take(thief, @[], j) == trJob, "a thief gets a job from the full shard")
  check(q3.stats.steals == 1, "a steal was counted")

  # retry with backoff, then dead letter
  var q4: JobQueue
  initQueue(q4, 1, 10, 2, 50, 0)
  discard q4.submit(job("http://r.test/x"))
  q4.close()
  check(q4.take(0, @[], j) == trJob, "take")
  q4.complete(j, false, "boom 1")
  check(q4.take(0, @[], j) == trWait, "a retry waits for its backoff")
  sleep(70)
  check(q4.take(0, @[], j) == trJob and j.tries == 1, "the retry comes back")
  q4.complete(j, false, "boom 2")
  sleep(130)
  check(q4.take(0, @[], j) == trJob and j.tries == 2, "second retry")
  q4.complete(j, false, "boom 3")
  check(q4.dead.len == 1 and q4.dead[0].error == "boom 3", "dead-lettered after the retries")
  check(q4.take(0, @[], j) == trDone, "closed and empty is done")

  # per-domain politeness
  var q5: JobQueue
  initQueue(q5, 1, 10, 0, 10, 0)
  q5.setRule("slowsite.test", 120)
  discard q5.submit(job("http://slowsite.test/1"))
  discard q5.submit(job("http://slowsite.test/2"))
  discard q5.submit(job("http://other.test/1"))
  check(q5.take(0, @[], j) == trJob and j.domain == "slowsite.test", "first start")
  q5.complete(j, true)
  check(q5.take(0, @[], j) == trJob and j.domain == "other.test", "another domain goes first while the delay runs")
  q5.complete(j, true)
  check(q5.take(0, @[], j) == trWait, "the delayed domain must wait")
  sleep(140)
  check(q5.take(0, @[], j) == trJob and j.url.endsWith("/2"), "after the delay")

  # backpressure: submit blocks at the cap
  var q6: JobQueue
  initQueue(q6, 1, 3, 0, 10, 0)
  for i in 0 ..< 3: discard q6.submit(job("http://bp.test/" & $i))
  var thr: Thread[ptr JobQueue]
  proc producer(qq: ptr JobQueue) {.thread.} =
    discard qq[].submit(Job(url: "http://bp.test/late"))
  createThread(thr, producer, addr q6)
  sleep(100)
  check(q6.pendingCount == 3, "the producer is held at the cap")
  check(q6.take(0, @[], j) == trJob, "take frees a slot")
  joinThread(thr)
  check(q6.pendingCount == 3 and q6.stats.blocked == 1, "the producer went on, and was counted as blocked")

  # drain
  var q7: JobQueue
  initQueue(q7, 1, 10, 0, 10, 0)
  for i in 0 ..< 5: discard q7.submit(job("http://d.test/" & $i))
  q7.requestDrain()
  check(q7.take(0, @[], j) == trDone, "after a drain nothing starts")
  check(q7.remaining.len == 5, "what was not started is handed back")
  check(not q7.submit(job("http://d.test/x")), "no submit while draining")

  # the job-file format
  let text = """
[batch]
instances = 4
tabs = 3
retries = 1
extract = "title,text"

[domain.Site1.test]
delayMs = 250

[urls]
home = "http://site1.test:9101/fast"
two = "http://site2.test:9102/slow?ms=10"

[gen.fast]
template = "http://site{d}.test:{p}/fast?i={n}"
domains = 3
ports = "9101,9102"
count = 6
"""
  let jf = parseJobFile(text, "test.cfg")
  check(jf.setting("instances", 1) == 4 and jf.setting("tabs", 1) == 3 and jf.setting("nope", 7) == 7, "settings")
  check(jf.extract == "title,text", "extract")
  check(jf.rules.len == 1 and jf.rules[0].domain == "site1.test" and jf.rules[0].delayMs == 250, "domain rule")
  check(jf.urls.len == 2 and jf.totalJobs == 8, "urls and generated count")
  var all: seq[string]
  for u in jf.allUrls: all.add u
  check(all[2] == "http://site1.test:9101/fast?i=0" and all[3] == "http://site2.test:9102/fast?i=1" and all[4] == "http://site3.test:9101/fast?i=2", "template expansion: " & all[2 .. 4].join(" "))
  var raised = false
  try: discard parseJobFile("[nonsense]\na = 1\n", "x.cfg")
  except ValueError: raised = true
  check(raised, "an unknown section is an error")

  if bad > 0: quit(1)
  echo "queue and job file: all passed"

main()
