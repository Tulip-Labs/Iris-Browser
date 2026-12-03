## procman.nim: the Nim side of libprocman.so (process_manager.odin).
## The library is linked at build time (see build.nim); rpath is $ORIGIN.
import std/[os, strutils, tables, algorithm]

proc x_pm_install(): cint {.importc: "pm_install", cdecl.}
proc x_pm_spawn(slot: cint, argv: cstringArray, logPath: cstring): cint {.importc: "pm_spawn", cdecl.}
proc x_pm_pid(slot: cint): cint {.importc: "pm_pid", cdecl.}
proc x_pm_alive(slot: cint): cint {.importc: "pm_alive", cdecl.}
proc x_pm_kill(slot: cint): cint {.importc: "pm_kill", cdecl.}
proc x_pm_kill_all(): cint {.importc: "pm_kill_all", cdecl.}
proc x_pm_group_stats(slot: cint, live, zombies: ptr cint, rssKb, cpuTicks: ptr clong): cint {.importc: "pm_group_stats", cdecl.}
proc x_pm_selftest_crash(kind: cint) {.importc: "pm_selftest_crash", cdecl.}
proc x_pm_set_graceful(on: cint) {.importc: "pm_set_graceful", cdecl.}
proc x_pm_drain_requested(): cint {.importc: "pm_drain_requested", cdecl.}
proc x_pm_version(): cstring {.importc: "pm_version", cdecl.}

type
  GroupStats* = object
    live*, zombies*: int
    rssKb*: int          ## sum of resident pages over the group (shared pages counted per process)
    cpuTicks*: int       ## utime+stime of the members, in clock ticks

var installed = false

proc pmVersion*(): string = $x_pm_version()

proc pmInstall*() =
  ## the fail-safe handlers (panic, fatal signals, atexit); call once, from the main thread
  if not installed:
    installed = true
    if x_pm_install() != 0: stderr.writeLine "procman: some handlers were not installed"

proc pmGraceful*(on: bool) = x_pm_set_graceful(cint(on))
proc pmDrainRequested*(): bool = x_pm_drain_requested() != 0

proc pmSpawn*(slot: int, argv: seq[string], logPath = ""): int =
  ## starts argv[0]; returns the pid, or a negative errno. Call it from a thread that lives
  ## as long as the engine (PR_SET_PDEATHSIG is tied to the thread that forked).
  var arr = allocCStringArray(argv)
  result = int(x_pm_spawn(cint(slot), arr, if logPath.len > 0: logPath.cstring else: nil))
  deallocCStringArray(arr)

proc pmPid*(slot: int): int = int(x_pm_pid(cint(slot)))
proc pmAlive*(slot: int): bool = x_pm_alive(cint(slot)) != 0

proc pmKill*(slot: int): int =
  ## SIGKILL the whole group; returns how many live processes of it remain (0 is clean)
  int(x_pm_kill(cint(slot)))

proc pmKillAll*(): int = int(x_pm_kill_all())

proc pmStats*(slot: int): GroupStats =
  var l, z: cint
  var kb, cpu: clong
  discard x_pm_group_stats(cint(slot), addr l, addr z, addr kb, addr cpu)
  GroupStats(live: int(l), zombies: int(z), rssKb: int(kb), cpuTicks: int(cpu))

proc pmSelftestCrash*(kind: int) = x_pm_selftest_crash(cint(kind))

# ---- measuring a process group from /proc (the engine's own view, also for tests)

proc procField(pid: int, file: string): string =
  try: readFile("/proc/" & $pid & "/" & file) except CatchableError: ""

proc groupMembers*(pgid: int): seq[int] =
  ## live and zombie members of a process group (pids)
  for kind, p in walkDir("/proc", relative = true):
    if kind != pcDir or p.len == 0 or not p[0].isDigit: continue
    var ok = true
    for ch in p:
      if not ch.isDigit: ok = false
    if not ok: continue
    let st = procField(parseInt(p), "stat")
    let rp = st.rfind(')')
    if rp < 0: continue
    let f = st[rp + 2 .. ^1].splitWhitespace
    if f.len > 3 and f[2] == $pgid: result.add parseInt(p)

proc smapsPssKb*(pid: int): int =
  ## the proportional set size of a process in kB (shared pages divided among their users)
  for line in procField(pid, "smaps_rollup").splitLines:
    if line.startsWith("Pss:"):
      return parseInt(line.splitWhitespace[1])
  -1

proc groupPssKb*(pgid: int): tuple[pss: int, procs: int] =
  for pid in groupMembers(pgid):
    let st = procField(pid, "stat")
    let rp = st.rfind(')')
    if rp < 0 or st[rp + 2] == 'Z': continue
    let v = smapsPssKb(pid)
    if v >= 0:
      result.pss += v
      inc result.procs

proc ownZombies*(): int =
  ## defunct children of this process (the browsers and watchdogs it did not reap)
  let me = getCurrentProcessId()
  for kind, p in walkDir("/proc", relative = true):
    if kind != pcDir or p.len == 0 or not p[0].isDigit: continue
    var ok = true
    for ch in p:
      if not ch.isDigit: ok = false
    if not ok: continue
    let st = procField(parseInt(p), "stat")
    let rp = st.rfind(')')
    if rp < 0: continue
    let f = st[rp + 2 .. ^1].splitWhitespace
    if f.len > 3 and f[0] == "Z" and f[1] == $me: inc result

proc logTail*(path: string, lines = 20): string =
  try:
    let ls = readFile(path).splitLines
    ls[max(0, ls.len - lines) .. ^1].join("\n")
  except CatchableError: ""

type GroupMem* = object
  pssKb*, rssKb*, procs*, cpuTicks*: int
  kinds*: Table[string, int]       ## process type -> count (parent, tab, gpu, rdd, socket, utility, ...)

proc procKind(pid: int): string =
  ## Firefox's helper processes are started with `-contentproc ... <type>`; the type is the last argument
  let raw = procField(pid, "cmdline")
  if raw.len == 0: return "?"
  let parts = raw.split('\0')
  if "-contentproc" in parts:
    var last = ""
    for p in parts:
      if p.len > 0: last = p
    return last
  "parent"

proc groupMem*(pgid: int): GroupMem =
  ## memory and CPU of every live process in the group; PSS divides shared pages among the processes
  ## that share them, so the sum is the memory the group really takes
  result.kinds = initTable[string, int]()
  for pid in groupMembers(pgid):
    let st = procField(pid, "stat")
    let rp = st.rfind(')')
    if rp < 0 or st[rp + 2] == 'Z': continue
    let f = st[rp + 2 .. ^1].splitWhitespace
    var pss, rss = 0
    for line in procField(pid, "smaps_rollup").splitLines:
      if line.startsWith("Pss:"): pss = parseInt(line.splitWhitespace[1])
      elif line.startsWith("Rss:"): rss = parseInt(line.splitWhitespace[1])
    result.pssKb += pss
    result.rssKb += rss
    inc result.procs
    if f.len > 12: result.cpuTicks += parseInt(f[11]) + parseInt(f[12])
    let k = procKind(pid)
    result.kinds[k] = result.kinds.getOrDefault(k, 0) + 1

proc kindsText*(g: GroupMem): string =
  var ks: seq[string]
  for k, v in g.kinds: ks.add k & " " & $v
  ks.sort
  ks.join(", ")
