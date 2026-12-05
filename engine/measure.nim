## measure.nim: the claims about the engine's profile, as measurements.
##
##   engine measure memory --pages http://127.0.0.1:PORT [--out FILE] [--markdown]
##       the browser with default prefs vs the engine's profile, one pref group at a time and
##       cumulatively: process count, PSS and RSS summed over every process of the browser,
##       CPU time per page load, and which page features stop working.
##   engine measure idle --pages URL --idle SECONDS
##       start, load pages, stay idle: for the no-phone-home check (run it in a network
##       namespace with the sink; see .github/workflows/engine-measure.yml)
import std/[os, json, strutils, tables, algorithm, math, sequtils]
import config, procman, marionette, supervisor, clock

const readPrefsJs = """
const out = {};
for (const n of arguments[0]) {
  const t = Services.prefs.getPrefType(n);
  let v = null;
  if (t == 32) v = Services.prefs.getStringPref(n);
  else if (t == 64) v = Services.prefs.getIntPref(n);
  else if (t == 128) v = Services.prefs.getBoolPref(n);
  out[n] = {type: t, value: v, user: Services.prefs.prefHasUserValue(n), locked: Services.prefs.prefIsLocked(n)};
}
return out;
"""

const featureWait = """
const done = arguments[arguments.length - 1];
const t = () => window.__done ? done(window.__features) : setTimeout(t, 50);
t();
"""

proc pagesFor(base: string): seq[string] =
  @[base & "/fast", base & "/big?kb=512", base & "/heavy?mb=24", base & "/img", base & "/features"]

proc sleepMs(ms: int) = sleep(ms)

proc one(name: string, groups: set[PrefGroup], base: string, minimize = false): JsonNode =
  gCfg.groups = groups
  let t0 = nowMs()
  var res = %*{"step": name, "groups": groups.toSeq.mapIt($it).join("+")}
  let ins = startOne(0)
  res["ready_ms"] = %(nowMs() - t0)
  let m = marioOf(ins)
  let pid = pmPid(0)
  sleepMs(2000)
  let idle = groupMem(pid)
  res["idle"] = %*{"procs": idle.procs, "pss_kb": idle.pssKb, "rss_kb": idle.rssKb, "kinds": idle.kindsText}
  # one tab, the pages one after the other (what a pooled tab does)
  let h = m.newTab()
  m.switchTo(h)
  let pages = pagesFor(base)
  var features = newJObject()
  for u in pages:
    try:
      m.navigate(u, 20000)
      if u.endsWith("/features"):
        features = m.executeAsync(featureWait, timeoutMs = 20000)
    except MarioError as e:
      res["error_" & u] = %e.msg
  sleepMs(2500)
  let loaded = groupMem(pid)
  res["after_pages"] = %*{"procs": loaded.procs, "pss_kb": loaded.pssKb, "rss_kb": loaded.rssKb, "kinds": loaded.kindsText}
  res["features"] = features
  # 20 more rounds through the pages: CPU per page load, and growth
  let c0 = groupMem(pid).cpuTicks
  var loads = 0
  for _ in 1 .. 20:
    for u in pages[0 .. 3]:
      try:
        m.navigate(u, 20000)
        inc loads
      except MarioError: discard
  sleepMs(1500)
  let busy = groupMem(pid)
  res["after_20_rounds"] = %*{"procs": busy.procs, "pss_kb": busy.pssKb, "rss_kb": busy.rssKb}
  res["cpu_ms_per_page_load"] = %(((busy.cpuTicks - c0) * 10).float / max(1, loads).float).round(1)
  if minimize:
    res["minimize_result"] = %m.minimizeMemory()
    sleepMs(1500)
    let mini = groupMem(pid)
    res["after_minimize"] = %*{"procs": mini.procs, "pss_kb": mini.pssKb, "rss_kb": mini.rssKb}
  discard pmKill(0)
  res

proc featureKeys(rows: seq[JsonNode]): seq[string] =
  for r in rows:
    for k in r{"features"}.keys: (if k notin result: result.add k)
  result.sort

proc markdown(rows: seq[JsonNode], title: string): string =
  result = "### " & title & "\n\n| step | procs | PSS idle (MB) | PSS after pages (MB) | PSS after 20 rounds (MB) | PSS after minimize (MB) | CPU ms per page load | ready ms |\n|---|---|---|---|---|---|---|---|\n"
  for r in rows:
    proc mb(n: JsonNode): string =
      if n == nil or n.kind == JNull: "-" else: $(n.getInt.float / 1024.0).round(1)
    result.add "| " & r["step"].getStr & " | " & $r{"after_pages"}{"procs"}.getInt & " | " & mb(r{"idle"}{"pss_kb"}) & " | " & mb(r{"after_pages"}{"pss_kb"}) &
      " | " & mb(r{"after_20_rounds"}{"pss_kb"}) & " | " & mb(r{"after_minimize"}{"pss_kb"}) & " | " & $r{"cpu_ms_per_page_load"}.getFloat & " | " & $r{"ready_ms"}.getInt & " |\n"
  result.add "\nProcesses (after pages):\n\n"
  for r in rows: result.add "- " & r["step"].getStr & ": " & r{"after_pages"}{"kinds"}.getStr & "\n"
  let keys = featureKeys(rows)
  if keys.len > 0:
    result.add "\nPage features (the local `/features` page; `ok` means it worked):\n\n| step |"
    for k in keys: result.add " " & k & " |"
    result.add "\n|---|" & "---|".repeat(keys.len) & "\n"
    for r in rows:
      result.add "| " & r["step"].getStr & " |"
      for k in keys:
        let v = r{"features"}{k}
        result.add " " & (if v == nil: "-" elif v.kind == JBool: (if v.getBool: "ok" else: "NO") else: $v) & " |"
      result.add "\n"

proc cmdMeasure*(args: seq[string], kv: Table[string, string], flags: seq[string]): int =
  if args.len == 0: quit("measure memory|idle ...", 2)
  let base = kv.getOrDefault("pages", "http://127.0.0.1:9101")
  case args[0]
  of "memory":
    let req = {pgRequired}
    var rows: seq[JsonNode]
    # cumulative: the browser's defaults, then each group added
    var acc = req
    rows.add one("defaults (headless)", acc, base)
    for g in [pgPrivacy, pgProcs, pgCaches, pgJs, pgMedia]:
      acc.incl g
      rows.add one("+ " & $g, acc, base, minimize = (g == pgMedia))
    # each memory group alone on top of the defaults
    var alone: seq[JsonNode]
    for g in [pgProcs, pgCaches, pgJs, pgMedia]:
      alone.add one($g & " alone", req + {g}, base)
    let outJ = %*{"cumulative": rows, "alone": alone}
    if kv.hasKey("out"): writeFile(kv["out"], pretty(outJ))
    if "markdown" in flags:
      echo markdown(rows, "Memory, one pref group added after the other (cumulative)")
      echo markdown(alone, "Memory, one group alone on top of the defaults")
    else: echo $outJ
    0
  of "idle":
    # the pages, then idle: the network is watched from outside
    gCfg.groups = (if kv.hasKey("groups"): gCfg.groups else: gCfg.groups)
    let ins = startOne(0)
    let m = marioOf(ins)
    echo "started pid=" & $pmPid(0)
    stdout.flushFile
    for u in pagesFor(base):
      try: m.navigate(u, 20000) except MarioError: discard
    echo "pages loaded"
    stdout.flushFile
    sleepMs(parseInt(kv.getOrDefault("idle", "60")) * 1000)
    echo "idle done"
    discard pmKill(0)
    0
  of "applied":
    # does the browser have the values of the table? (a pref the browser ignores, a policy that
    # overrides it, or a line that does not parse shows up here)
    let ins = startOne(0)
    let m = marioOf(ins)
    var names: seq[string]
    var want = initTable[string, string]()
    for pr in prefTable:
      if pr.group in gCfg.groups and not want.hasKey(pr.name):
        want[pr.name] = pr.value.replace("{port}", $gCfg.basePort)
        names.add pr.name
    m.setContext(true)
    var got: JsonNode
    try: got = m.execute(readPrefsJs, %*[names])
    finally: m.setContext(false)
    var same = 0
    var rows: seq[string]
    for n in names:
      let g = got{n}
      let w = want[n]
      var eff = "(not set)"
      var ok = false
      if g != nil and g{"type"}.getInt != 0:
        let v = g{"value"}
        case g{"type"}.getInt
        of 32:
          eff = "\"" & v.getStr & "\""
          # the table writes the value as user.js does (quotes and backslashes escaped)
          var wantText = w
          if w.len >= 2 and w[0] == '"' and w[^1] == '"':
            wantText = w[1 ..< w.len - 1].replace("\\\"", "\"").replace("\\\\", "\\")
          ok = (v.getStr == wantText)
        of 64:
          eff = $v.getInt
          ok = (eff == w)
        else:
          eff = $v.getBool
          ok = (eff == w)
        if g{"locked"}.getBool: eff.add " (locked)"
      if ok: inc same
      else: rows.add "| `" & n & "` | `" & w & "` | `" & eff & "` | " & (if g != nil and g{"user"}.getBool: "yes" else: "no") & " |"
    echo "### Prefs the browser really has\n"
    echo $same & " of " & $names.len & " prefs of the table have the value of the table in the running browser; " & $rows.len & " differ.\n"
    if rows.len > 0:
      echo "| pref | table | in the browser | set by user.js |\n|---|---|---|---|"
      for r in rows: echo r
    discard pmKill(0)
    0
  else:
    quit("measure memory|idle|applied", 2)
