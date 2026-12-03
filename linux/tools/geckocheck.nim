## Measurements for the Gecko page engine's CI (.github/workflows/gecko-view.yml):
## pixel tests on grim's PPM screenshots and CPU use from /proc.
##
##   geckocheck stat FILE X Y W H                   mean colour and how much of the crop is not white
##   geckocheck color FILE X Y W H R G B TOL MIN    exit 0 when at least MIN (0..1) of the crop is within TOL of the colour
##   geckocheck changed A B X Y W H                 the fraction of the crop that differs between two screenshots
##   geckocheck compare A AX AY B BX BY W H         A's crop against B's: mean difference and the fraction exactly equal
##   geckocheck edges FILE X Y W H                  across each row of the crop: hard black/white steps and soft ones
##   geckocheck cpu PID SECONDS [PID...]            CPU use of PID, everything under it and the extra PIDs
##   geckocheck zombies PATTERN                     lists processes whose command line has PATTERN, and zombies
import std/[os, strutils, tables, sets, algorithm]

type Image = object
  w, h: int
  px: seq[uint8] # RGB

proc readPpm(path: string): Image =
  let s = readFile(path)
  var i = 0
  proc token(): string =
    while i < s.len and s[i] in {' ', '\n', '\r', '\t'}: inc i
    if i < s.len and s[i] == '#':
      while i < s.len and s[i] != '\n': inc i
      return token()
    while i < s.len and s[i] notin {' ', '\n', '\r', '\t'}:
      result.add s[i]
      inc i
  if token() != "P6": quit("not a P6 PPM: " & path, 2)
  result.w = parseInt(token())
  result.h = parseInt(token())
  discard token() # 255
  inc i # the one whitespace after the maximum
  result.px = newSeq[uint8](result.w * result.h * 3)
  for k in 0 ..< min(result.px.len, s.len - i): result.px[k] = uint8(s[i + k])

proc at(im: Image, x, y: int): (int, int, int) =
  let k = (y * im.w + x) * 3
  (int(im.px[k]), int(im.px[k + 1]), int(im.px[k + 2]))

proc num(a: seq[string], i: int): int =
  if i >= a.len: quit("a number is missing", 2)
  parseInt(a[i])

proc clip(im: Image, x, y, w, h: int) =
  if x < 0 or y < 0 or w <= 0 or h <= 0 or x + w > im.w or y + h > im.h:
    quit("the crop " & $x & "," & $y & " " & $w & "x" & $h & " is outside the " & $im.w & "x" & $im.h & " image", 2)

proc cmdStat(a: seq[string]) =
  let im = readPpm(a[0])
  let (x, y, w, h) = (num(a, 1), num(a, 2), num(a, 3), num(a, 4))
  clip(im, x, y, w, h)
  var sr, sg, sb, nonwhite = 0
  var seen = initHashSet[int]()
  for yy in y ..< y + h:
    for xx in x ..< x + w:
      let (r, g, b) = im.at(xx, yy)
      sr += r; sg += g; sb += b
      if r < 240 or g < 240 or b < 240: inc nonwhite
      seen.incl((r shl 16) or (g shl 8) or b)
  let n = w * h
  echo "mean=", sr div n, ",", sg div n, ",", sb div n, " nonwhite=", formatFloat(nonwhite / n, ffDecimal, 4), " colours=", seen.len

proc cmdColor(a: seq[string]) =
  let im = readPpm(a[0])
  let (x, y, w, h) = (num(a, 1), num(a, 2), num(a, 3), num(a, 4))
  clip(im, x, y, w, h)
  let (cr, cg, cb, tol) = (num(a, 5), num(a, 6), num(a, 7), num(a, 8))
  let minFrac = parseFloat(a[9])
  var hit = 0
  for yy in y ..< y + h:
    for xx in x ..< x + w:
      let (r, g, b) = im.at(xx, yy)
      if abs(r - cr) <= tol and abs(g - cg) <= tol and abs(b - cb) <= tol: inc hit
  let f = hit / (w * h)
  echo "fraction=", formatFloat(f, ffDecimal, 4)
  if f < minFrac: quit(1)

proc cmdChanged(a: seq[string]) =
  let ia = readPpm(a[0])
  let ib = readPpm(a[1])
  let (x, y, w, h) = (num(a, 2), num(a, 3), num(a, 4), num(a, 5))
  clip(ia, x, y, w, h)
  clip(ib, x, y, w, h)
  var d = 0
  for yy in y ..< y + h:
    for xx in x ..< x + w:
      let (r1, g1, b1) = ia.at(xx, yy)
      let (r2, g2, b2) = ib.at(xx, yy)
      if abs(r1 - r2) + abs(g1 - g2) + abs(b1 - b2) > 48: inc d
  echo "changed=", formatFloat(d / (w * h), ffDecimal, 4)

proc cmdCompare(a: seq[string]) =
  let ia = readPpm(a[0])
  let (ax, ay) = (num(a, 1), num(a, 2))
  let ib = readPpm(a[3])
  let (bx, by) = (num(a, 4), num(a, 5))
  let (w, h) = (num(a, 6), num(a, 7))
  clip(ia, ax, ay, w, h)
  clip(ib, bx, by, w, h)
  var sum, equal, big = 0
  for yy in 0 ..< h:
    for xx in 0 ..< w:
      let (r1, g1, b1) = ia.at(ax + xx, ay + yy)
      let (r2, g2, b2) = ib.at(bx + xx, by + yy)
      let d = abs(r1 - r2) + abs(g1 - g2) + abs(b1 - b2)
      sum += d
      if d == 0: inc equal
      if d > 96: inc big
  let n = w * h
  echo "mean_abs_diff=", formatFloat(sum / (3 * n), ffDecimal, 3), " exactly_equal=", formatFloat(equal / n, ffDecimal, 4), " strongly_different=", formatFloat(big / n, ffDecimal, 4)

proc cmdEdges(a: seq[string]) =
  # a hard step goes from black to white (or back) in one pixel; a soft one
  # takes a pixel or more in between (what scaling or filtering makes)
  let im = readPpm(a[0])
  let (x, y, w, h) = (num(a, 1), num(a, 2), num(a, 3), num(a, 4))
  clip(im, x, y, w, h)
  var hard, soft = 0
  for yy in y ..< y + h:
    var prev = -1
    for xx in x ..< x + w:
      let (r, g, b) = im.at(xx, yy)
      let l = (r + g + b) div 3
      let cls = if l < 40: 0 elif l > 215: 2 else: 1
      if prev != -1 and cls != prev:
        if (prev == 0 and cls == 2) or (prev == 2 and cls == 0): inc hard
        else: inc soft
      prev = cls
  # soft counts every step into or out of grey: two per soft edge
  let edges = hard + soft div 2
  echo "hard=", hard, " soft=", soft, " hard_share=", formatFloat(if edges == 0: 0.0 else: hard / edges, ffDecimal, 4)

proc ticks(pid: int): (int, string, int) =
  # utime + stime, the name, the parent
  try:
    let s = readFile("/proc/" & $pid & "/stat")
    let l = s.find('(')
    let r = s.rfind(')')
    let name = s[l + 1 ..< r]
    let f = s[r + 2 .. ^1].splitWhitespace
    (parseInt(f[11]) + parseInt(f[12]), name, parseInt(f[1]))
  except CatchableError:
    (-1, "", 0)

proc family(root: int, extra: seq[int]): seq[int] =
  var kids = initTable[int, seq[int]]()
  for k, p in walkDir("/proc"):
    let n = extractFilename(p)
    if n.len == 0 or not n[0].isDigit: continue
    let pid = parseInt(n)
    let (t, _, ppid) = ticks(pid)
    if t >= 0: kids.mgetOrPut(ppid, @[]).add pid
  var todo = @[root]
  while todo.len > 0:
    let p = todo.pop
    result.add p
    for c in kids.getOrDefault(p): todo.add c
  for e in extra:
    if e notin result: result.add e

proc cmdCpu(a: seq[string]) =
  let root = num(a, 0)
  let secs = parseFloat(a[1])
  var extra: seq[int]
  for i in 2 ..< a.len: extra.add parseInt(a[i])
  let pids = family(root, extra)
  var before = initTable[int, int]()
  var names = initTable[int, string]()
  for p in pids:
    let (t, n, _) = ticks(p)
    if t >= 0:
      before[p] = t
      names[p] = n
  sleep(int(secs * 1000))
  let hz = 100.0 # sysconf(_SC_CLK_TCK) is 100 on Linux
  var total = 0.0
  var lines: seq[(float, string)]
  for p in pids:
    if p notin before: continue
    let (t, _, _) = ticks(p)
    if t < 0: continue
    let pct = float(t - before[p]) / hz / secs * 100.0
    total += pct
    lines.add((pct, names[p] & "(" & $p & ")"))
  lines.sort(proc (x, y: (float, string)): int = cmp(y[0], x[0]))
  for (pct, n) in lines[0 ..< min(lines.len, 8)]: echo "  ", formatFloat(pct, ffDecimal, 1), "% ", n
  echo "total_cpu_percent=", formatFloat(total, ffDecimal, 2), " over ", secs, "s, ", pids.len, " processes"

proc cmdZombies(a: seq[string]) =
  var found = 0
  for k, p in walkDir("/proc"):
    let n = extractFilename(p)
    if n.len == 0 or not n[0].isDigit: continue
    if parseInt(n) == getCurrentProcessId(): continue
    try:
      let cmd = readFile(p & "/cmdline").replace('\0', ' ').strip
      let st = readFile(p & "/stat")
      let state = st[st.rfind(')') + 2]
      if (a.len > 0 and cmd.contains(a[0])) or state == 'Z':
        echo n, " state=", state, " ", cmd[0 ..< min(cmd.len, 120)]
        inc found
    except CatchableError:
      discard
  echo "found=", found
  if found > 0: quit(1)

when isMainModule:
  let a = commandLineParams()
  if a.len == 0: quit("usage: geckocheck stat|color|changed|compare|edges|cpu|zombies ...", 2)
  let rest = a[1 .. ^1]
  case a[0]
  of "stat": cmdStat(rest)
  of "color": cmdColor(rest)
  of "changed": cmdChanged(rest)
  of "compare": cmdCompare(rest)
  of "edges": cmdEdges(rest)
  of "cpu": cmdCpu(rest)
  of "zombies": cmdZombies(rest)
  else: quit("no such command: " & a[0], 2)
