## procman.nim: the Nim side of libprocman.so (process_manager.odin).
## The library is linked at build time (see build.nim); rpath is $ORIGIN.
import std/[os, strutils]

proc pm_install(): cint {.importc, cdecl.}
proc pm_spawn(slot: cint, argv: cstringArray, logPath: cstring): cint {.importc, cdecl.}
proc pm_pid(slot: cint): cint {.importc, cdecl.}
proc pm_alive(slot: cint): cint {.importc, cdecl.}
proc pm_kill(slot: cint): cint {.importc, cdecl.}
proc pm_kill_all(): cint {.importc, cdecl.}
proc pm_group_stats(slot: cint, live, zombies: ptr cint, rssKb, cpuTicks: ptr clong): cint {.importc, cdecl.}
proc pm_selftest_crash(kind: cint) {.importc, cdecl.}
proc pm_set_graceful(on: cint) {.importc, cdecl.}
proc pm_drain_requested(): cint {.importc, cdecl.}
proc pm_version(): cstring {.importc, cdecl.}

type
  GroupStats* = object
    live*, zombies*: int
    rssKb*: int          ## sum of resident pages over the group (shared pages counted per process)
    cpuTicks*: int       ## utime+stime of the members, in clock ticks

var installed = false

proc pmVersion*(): string = $pm_version()

proc pmInstall*() =
  ## the fail-safe handlers (panic, fatal signals, atexit); call once, from the main thread
  if not installed:
    installed = true
    if pm_install() != 0: stderr.writeLine "procman: some handlers were not installed"

proc pmGraceful*(on: bool) = pm_set_graceful(cint(on))
proc pmDrainRequested*(): bool = pm_drain_requested() != 0

proc pmSpawn*(slot: int, argv: seq[string], logPath = ""): int =
  ## starts argv[0]; returns the pid, or a negative errno. Call it from a thread that lives
  ## as long as the engine (PR_SET_PDEATHSIG is tied to the thread that forked).
  var arr = allocCStringArray(argv)
  result = int(pm_spawn(cint(slot), arr, if logPath.len > 0: logPath.cstring else: nil))
  deallocCStringArray(arr)

proc pmPid*(slot: int): int = int(pm_pid(cint(slot)))
proc pmAlive*(slot: int): bool = pm_alive(cint(slot)) != 0

proc pmKill*(slot: int): int =
  ## SIGKILL the whole group; returns how many live processes of it remain (0 is clean)
  int(pm_kill(cint(slot)))

proc pmKillAll*(): int = int(pm_kill_all())

proc pmStats*(slot: int): GroupStats =
  var l, z: cint
  var kb, cpu: clong
  discard pm_group_stats(cint(slot), addr l, addr z, addr kb, addr cpu)
  GroupStats(live: int(l), zombies: int(z), rssKb: int(kb), cpuTicks: int(cpu))

proc pmSelftestCrash*(kind: int) = pm_selftest_crash(cint(kind))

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
