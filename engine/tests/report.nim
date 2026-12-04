## report.nim: turns the engine's measurements into Markdown for the job summary, and compares
## a run with an earlier one.
##
##   report load FILE...                     one table row per summary file (see engine run's last line)
##   report bench FILE                       the bench output (cold, reused, fresh tab)
##   report phone SINKLOG [TCPDUMP]          the endpoints the browser tried to reach
##   report compare PREVIOUS CURRENT PCT     fails (exit 1) if jobs/s fell, or p95 latency rose, by more than PCT percent
import std/[json, os, strutils, tables, algorithm, math, sequtils, sets]

proc f(n: JsonNode, d = 1): string =
  if n == nil or n.kind == JNull: return "-"
  case n.kind
  of JInt: $n.getInt
  of JFloat: formatFloat(n.getFloat, ffDecimal, d)
  else: $n

proc lastSummary(path: string): JsonNode =
  for line in readFile(path).splitLines:
    if line.startsWith("{") and "\"type\":\"summary\"" in line.replace(" ", ""):
      result = parseJson(line)
  if result == nil:
    # a file with the summary alone, pretty printed
    try: result = parseJson(readFile(path)) except CatchableError: discard

proc load(files: seq[string]) =
  echo "| run | instances | tabs | jobs ok | failed | dead | jobs/s | p50 ms | p95 ms | p99 ms | reuse hit rate | nav p50 ms | scrub p50 ms | PSS peak (MB) | PSS/instance (MB) | CPU ms/job | restarts | recycles | zombie peak |"
  echo "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"
  for p in files:
    let s = lastSummary(p)
    if s == nil: continue
    var restarts = 0
    var recycles = 0
    var pssMax = 0
    for i in s["instances"]: restarts += i{"restarts"}.getInt; recycles += i{"recycles"}.getInt; pssMax = max(pssMax, i{"pss_kb_max"}.getInt)
    let n = max(1, s{"instances_n"}.getInt)
    echo "| " & p.extractFilename.replace(".json", "") & " | " & $n & " | " & $s{"tabs"}.getInt & " | " & $s{"ok"}.getInt & " | " & $s{"failed"}.getInt & " | " & $s{"dead"}.getInt &
      " | " & f(s["jobs_per_s"], 1) & " | " & f(s{"latency_ms"}{"p50"}) & " | " & f(s{"latency_ms"}{"p95"}) & " | " & f(s{"latency_ms"}{"p99"}) &
      " | " & f(s{"reuse_hit_rate"}, 2) & " | " & f(s{"nav_ms"}{"p50"}) & " | " & f(s{"scrub_ms"}{"p50"}) &
      " | " & f(%(s{"pss_peak_total_kb"}.getInt.float / 1024.0)) & " | " & f(%(pssMax.float / 1024.0)) & " | " & f(s{"cpu_ms_per_ok_job"}) & " | " & $restarts & " | " & $recycles & " | " & $s{"zombie_peak"}.getInt & " |"

proc bench(path: string) =
  let b = parseJson(readFile(path))
  echo "Startup (spawn to a Marionette session): **" & $b["startup_ms"].getInt & " ms**; parser: " & b["parser"].getStr & "\n"
  echo "| fetch of one page, " & $b["n"].getInt & " times | total p50 ms | total p95 ms | total min ms | navigate p50 ms | scrub p50 ms |"
  echo "|---|---|---|---|---|---|"
  let c = b["cold_first_fetch_ms"]
  echo "| cold (first fetch: opens the tab) | " & f(c["total"]) & " | | | " & f(c["navigate"]) & " | " & f(c["scrub"]) & " |"
  let r = b["reused"]
  echo "| reused tab (pool: same domain) | " & f(r["total_ms"]["p50"]) & " | " & f(r["total_ms"]["p95"]) & " | " & f(r["total_ms"]["min"]) & " | " & f(r["navigate_ms"]["p50"]) & " | " & f(r["scrub_ms"]["p50"]) & " |"
  let n = b["fresh_tab_each_time"]
  echo "| a new tab each time (open, navigate, close) | " & f(n["total_ms"]["p50"]) & " | " & f(n["total_ms"]["p95"]) & " | " & f(n["total_ms"]["min"]) & " | " & f(n["navigate_ms"]["p50"]) & " | |"
  echo "\nPool: " & $b["pool"] & "; Marionette commands: " & $b["commands"].getInt & "; time in the parser: " & $b["parser_micros_total"].getInt & " us"

proc phone(sinkLog: string, dump: string) =
  var dns = initCountTable[string]()
  var tcp = initCountTable[string]()
  var firstSeen = initTable[string, float]()
  for line in readFile(sinkLog).splitLines:
    if line.len == 0: continue
    let j = parseJson(line)
    case j["kind"].getStr
    of "dns":
      let k = j["name"].getStr & (if j["qtype"].getInt == 1: " (A)" elif j["qtype"].getInt == 28: " (AAAA)" else: " (type " & $j["qtype"].getInt & ")")
      dns.inc k
      if k notin firstSeen: firstSeen[k] = j["t"].getFloat
    of "tcp":
      let k = j["dst"].getStr & (if j.hasKey("sni"): " sni=" & j["sni"].getStr elif j.hasKey("host"): " host=" & j["host"].getStr else: "")
      tcp.inc k
      if k notin firstSeen: firstSeen[k] = j["t"].getFloat
    else: discard
  echo "DNS names the browser looked up (the page servers are local and not listed):\n"
  echo "| name | queries | first at (s) |\n|---|---|---|"
  var names = toSeq(dns.keys)
  names.sort
  for n in names:
    if n.startsWith("site") or n.startsWith("localhost"): continue
    echo "| `" & n & "` | " & $dns[n] & " | " & f(%firstSeen[n]) & " |"
  echo "\nTCP connections that reached the sink:\n"
  echo "| destination | connections | first at (s) |\n|---|---|---|"
  var dsts = toSeq(tcp.keys)
  dsts.sort
  for d in dsts: echo "| `" & d & "` | " & $tcp[d] & " | " & f(%firstSeen[d]) & " |"
  if dump.len > 0 and fileExists(dump):
    var syn = initCountTable[string]()
    for line in readFile(dump).splitLines:
      # "IP 127.0.0.1.45678 > 192.0.2.1.443: Flags [S], ..."
      let i = line.find(" > ")
      if i < 0 or "Flags [S]" notin line: continue
      let rest = line[i + 3 .. ^1]
      let c = rest.find(':')
      if c > 0: syn.inc rest[0 ..< c]
    echo "\nTCP connection attempts seen on the wire (any port; includes the local test servers):\n"
    echo "| destination | SYNs |\n|---|---|"
    var ks = toSeq(syn.keys)
    ks.sort
    for k in ks: echo "| `" & k & "` | " & $syn[k] & " |"

proc compare(prev, cur: string, pct: float): int =
  let a = lastSummary(prev)
  let b = lastSummary(cur)
  if a == nil or b == nil:
    echo "no earlier result to compare with"
    return 0
  var bad = 0
  proc row(name: string, was, now: float, higherIsBetter: bool) =
    let change = if was > 0: (now - was) / was * 100.0 else: 0.0
    let worse = if higherIsBetter: change < -pct else: change > pct
    if worse: inc bad
    echo "| " & name & " | " & formatFloat(was, ffDecimal, 2) & " | " & formatFloat(now, ffDecimal, 2) & " | " & formatFloat(change, ffDecimal, 1) & " % | " & (if worse: "REGRESSION" else: "ok") & " |"
  echo "| metric | previous | now | change | |\n|---|---|---|---|---|"
  row("jobs/s", a["jobs_per_s"].getFloat, b["jobs_per_s"].getFloat, true)
  row("p50 ms", a["latency_ms"]["p50"].getFloat, b["latency_ms"]["p50"].getFloat, false)
  row("p95 ms", a["latency_ms"]["p95"].getFloat, b["latency_ms"]["p95"].getFloat, false)
  row("PSS peak MB", a["pss_peak_total_kb"].getInt.float / 1024, b["pss_peak_total_kb"].getInt.float / 1024, false)
  if bad > 0: 1 else: 0

proc main() =
  if paramCount() < 1: quit("report load|bench|phone|compare ...", 2)
  case paramStr(1)
  of "load": load(commandLineParams()[1 .. ^1])
  of "bench": bench(paramStr(2))
  of "phone": phone(paramStr(2), if paramCount() > 2: paramStr(3) else: "")
  of "compare": quit(compare(paramStr(2), paramStr(3), parseFloat(paramStr(4))))
  else: quit("report load|bench|phone|compare ...", 2)

main()
