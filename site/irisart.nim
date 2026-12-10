## Iris, the goddess, in characters: the rasteriser the website and the preview tool
## share. It is the Nim twin of linux/src/iris_art_grid.odin (the app's), and reads the
## same drawings: assets/iris/*.svg, embedded when this is compiled, so there is one source
## of the art. Works with the C and the JS backends (site/portrait.nim compiles it to
## JavaScript; tools/iris_art_preview.nim runs it natively).
##
## A pose is rasterised once per grid size: every shape of the SVG at 2 by 4 samples per cell
## (a cell is about half as wide as it is tall, so a sample is square), by the exact area each
## edge covers, laid over the shapes before it (a sample's ink is the paint's darkness: black
## is 1, white is 0, so a white shape cuts a hole). The ink of a cell's eight samples is its
## density, a character of " .:-=+*#%@"; where the cell holds a short stretch of one edge or
## stroke (the structure tensor of the ink says so) it is that stroke: - / \ | or _ . The colour
## slot of a cell is the <g id> of the shape that painted most of it: the body (ink, robe, skin,
## wing, flower, prop) or one of the seven bands of the rainbow (bow1 to bow7).
##
## The SVG subset is the app's: <svg viewBox>, <g id fill stroke stroke-width>, <path>,
## <circle>, <rect>, with paths of M L H V C S Q T A Z, fill and stroke colours (as a darkness),
## round caps. No transforms, no opacity, no styles.
import std/[math, strutils]
import themes
export themes

const
  ViewW* = 240.0
  ViewH* = 250.0
  CellAspect* = 0.517          ## a cell's width over its height
  Ramp* = " .:-=+*#%@"

type
  Pose* = object
    id*, svg*: string
  Mode* = enum
    mMixed, mRamp, mLine
  Cell* = object
    ch*: char                  ## ' ' for nothing
    slot*: int
    d*: int                    ## density 0..9
  Grid* = object
    cols*, rows*: int
    cells*: seq[Cell]
  Pt = tuple[x, y: float]
  Shape = object
    d: string
    fill, stroke: bool
    width: float
    group: string
    fillTone, strokeTone: float

const
  Poses* = [
    Pose(id: "standing", svg: staticRead("../assets/iris/standing.svg")),
    Pose(id: "flying", svg: staticRead("../assets/iris/flying.svg")),
    Pose(id: "kneeling", svg: staticRead("../assets/iris/kneeling.svg")),
    Pose(id: "running", svg: staticRead("../assets/iris/running.svg")),
    Pose(id: "seated", svg: staticRead("../assets/iris/seated.svg")),
    Pose(id: "reaching", svg: staticRead("../assets/iris/reaching.svg")),
    Pose(id: "arc", svg: staticRead("../assets/iris/arc.svg")),
    Pose(id: "resting", svg: staticRead("../assets/iris/resting.svg"))]

proc poseIndex*(id: string): int =
  for i in 0 ..< Poses.len:
    if Poses[i].id == id: return i
  -1

proc slotOfGroup*(g: string): int =
  ## bow1..bow7 are the rainbow's bands, the rest the body's
  if g.len >= 4 and g[0 ..< 3] == "bow" and g[3] >= '1' and g[3] <= '7': return SlotBody + int(g[3]) - int('1')
  if g.startsWith("robe"): return 1
  if g.startsWith("skin"): return 2
  if g.startsWith("wing"): return 3
  if g.startsWith("flower"): return 4
  if g.startsWith("prop"): return 5
  0

proc rowsFor*(cols: int): int =
  ## the rows that keep the figure's aspect with a cell about twice as tall as wide
  max(1, int(round(float(cols) * ViewH / ViewW * CellAspect)))

proc gridSize*(w, h: float): tuple[cols, rows: int, fitW, fitH: float] =
  ## the figure in a rect of w by h pixels: about one character per 5.2 pixels, never fewer
  ## than 24 columns or more than 200, the aspect always the figure's
  let a = ViewW / ViewH
  result.fitW = min(w, h * a)
  result.fitH = result.fitW / a
  result.cols = max(24, min(200, int(result.fitW / 5.2)))
  result.rows = rowsFor(result.cols)

# ---------------------------------------------------------------- the SVG reader

proc attr(tag, name: string): tuple[v: string, ok: bool] =
  ## an attribute's value in a tag's text
  var start = 0
  while true:
    let i = tag.find(name, start)
    if i < 0: return ("", false)
    let before = if i > 0: tag[i - 1] else: ' '
    let after = i + name.len
    if (before == ' ' or before == '\n' or before == '\t' or before == '\r') and after + 1 < tag.len and tag[after] == '=' and tag[after + 1] == '"':
      let e = tag.find('"', after + 2)
      if e < 0: return ("", false)
      return (tag[after + 2 ..< e], true)
    start = i + name.len

proc numAttr(tag, name: string, def: float): float =
  let (v, ok) = attr(tag, name)
  if not ok: return def
  try: parseFloat(v.strip())
  except ValueError: def

proc hexv(c: char): float =
  case c
  of '0' .. '9': float(ord(c) - ord('0'))
  of 'a' .. 'f': float(ord(c) - ord('a') + 10)
  of 'A' .. 'F': float(ord(c) - ord('A') + 10)
  else: 0.0

proc toneOf(v: string, def: float): float =
  ## how dark a paint is: #rgb or #rrggbb, black, white; anything else is black
  if v == "" or v == "none": return def
  if v == "white": return 0.0
  if v == "black" or v == "currentColor": return 1.0
  if v[0] != '#': return 1.0
  var r, g, b: float
  if v.len == 4:
    r = hexv(v[1]) / 15.0
    g = hexv(v[2]) / 15.0
    b = hexv(v[3]) / 15.0
  elif v.len == 7:
    r = (hexv(v[1]) * 16.0 + hexv(v[2])) / 255.0
    g = (hexv(v[3]) * 16.0 + hexv(v[4])) / 255.0
    b = (hexv(v[5]) * 16.0 + hexv(v[6])) / 255.0
  else:
    return 1.0
  1.0 - (0.299 * r + 0.587 * g + 0.114 * b)

type State = object
  fill, stroke: bool
  fillTone, strokeTone, width: float
  group: string

proc inherit(st: State, tag: string): State =
  result = st
  let f = attr(tag, "fill")
  if f.ok:
    result.fill = f.v != "none"
    result.fillTone = toneOf(f.v, st.fillTone)
  let s = attr(tag, "stroke")
  if s.ok:
    result.stroke = s.v != "none"
    result.strokeTone = toneOf(s.v, st.strokeTone)
  result.width = numAttr(tag, "stroke-width", st.width)

proc circleD(cx, cy, r: float): string =
  "M" & $(cx - r) & " " & $cy & "A" & $r & " " & $r & " 0 1 0 " & $(cx + r) & " " & $cy & "A" & $r & " " & $r & " 0 1 0 " & $(cx - r) & " " & $cy & "Z"

proc parseSvg(src: string): tuple[view: array[4, float], shapes: seq[Shape]] =
  result.view = [0.0, 0.0, 24.0, 24.0]
  var st = State(fill: true, stroke: false, fillTone: 1.0, strokeTone: 1.0, width: 1.0)
  var stack: seq[State]
  var pos = 0
  while true:
    let i = src.find('<', pos)
    if i < 0: break
    let e = src.find('>', i + 1)
    if e < 0: break
    let tag = src[i + 1 ..< e]
    pos = e + 1
    if tag.startsWith("/g"):
      if stack.len > 0: st = stack.pop()
      continue
    var ne = 0
    while ne < tag.len and tag[ne] notin {' ', '\n', '\t', '\r', '/'}: inc ne
    let name = tag[0 ..< ne]
    case name
    of "g":
      if not tag.endsWith("/"):
        stack.add st
        st = inherit(st, tag)
        let id = attr(tag, "id")
        if id.ok: st.group = id.v
    of "svg":
      let vb = attr(tag, "viewBox")
      if vb.ok:
        let parts = vb.v.splitWhitespace()
        if parts.len == 4:
          for k in 0 ..< 4:
            try: result.view[k] = parseFloat(parts[k])
            except ValueError: discard
      st = inherit(st, tag)
    of "path", "circle", "rect":
      var d = ""
      if name == "path":
        d = attr(tag, "d").v
      elif name == "circle":
        d = circleD(numAttr(tag, "cx", 0.0), numAttr(tag, "cy", 0.0), numAttr(tag, "r", 0.0))
      else:
        let (x, y) = (numAttr(tag, "x", 0.0), numAttr(tag, "y", 0.0))
        let (w, h) = (numAttr(tag, "width", 0.0), numAttr(tag, "height", 0.0))
        d = "M" & $x & " " & $y & "H" & $(x + w) & "V" & $(y + h) & "H" & $x & "Z"
      if d.len == 0: continue
      let own = inherit(st, tag)
      var group = st.group
      let id = attr(tag, "id")
      if id.ok: group = id.v
      result.shapes.add Shape(d: d, fill: own.fill, stroke: own.stroke, width: own.width, group: group,
                              fillTone: own.fillTone, strokeTone: own.strokeTone)
    else: discard

# ---------------------------------------------------------------- paths and the raster

type
  Path = seq[seq[Pt]]
  Raster = object
    w, h: int
    acc: seq[float]            ## w * h + 2 (an edge may write one past its last pixel)

proc newRaster(w, h: int): Raster =
  Raster(w: w, h: h, acc: newSeq[float](w * h + 2))

proc rasterLine(r: var Raster, p0, p1: Pt) =
  ## one edge of a closed outline, by the exact area it covers in each pixel
  if abs(p0.y - p1.y) <= 1e-6: return
  var a = p0
  var b = p1
  var dir = 1.0
  if a.y > b.y:
    swap(a, b)
    dir = -1.0
  let maxX = float(r.w) - 1.001
  a.x = max(0.0, min(maxX, a.x))
  b.x = max(0.0, min(maxX, b.x))
  let dxdy = (b.x - a.x) / (b.y - a.y)
  var x = a.x
  if a.y < 0.0: x -= a.y * dxdy
  let y0 = max(0, int(a.y))
  let y1 = min(r.h, int(ceil(b.y)))
  for y in y0 ..< y1:
    let ls = y * r.w
    let dy = min(float(y + 1), b.y) - max(float(y), a.y)
    let xnext = x + dxdy * dy
    let d = dy * dir
    var x0 = x
    var x1 = xnext
    if x0 > x1: swap(x0, x1)
    let x0f = floor(x0)
    let x0i = int(x0f)
    let x1c = ceil(x1)
    let x1i = int(x1c)
    if x1i <= x0i + 1:
      let xm = 0.5 * (x + xnext) - x0f
      r.acc[ls + x0i] += d - d * xm
      r.acc[ls + x0i + 1] += d * xm
    else:
      let s = 1.0 / (x1 - x0)
      let xf = x0 - x0f
      let a0 = 0.5 * s * (1.0 - xf) * (1.0 - xf)
      let x1f = x1 - x1c + 1.0
      let am = 0.5 * s * x1f * x1f
      r.acc[ls + x0i] += d * a0
      if x1i == x0i + 2:
        r.acc[ls + x0i + 1] += d * (1.0 - a0 - am)
      else:
        let a1 = s * (1.5 - xf)
        r.acc[ls + x0i + 1] += d * (a1 - a0)
        for xi in x0i + 2 ..< x1i - 1: r.acc[ls + xi] += d * s
        let a2 = a1 + float(x1i - x0i - 3) * s
        r.acc[ls + x1i - 1] += d * (1.0 - a2 - am)
      r.acc[ls + x1i] += d * am
    x = xnext

proc moveTo(p: var Path, pt: Pt) =
  p.add @[pt]

proc lineTo(p: var Path, pt: Pt) =
  if p.len == 0: p.moveTo(pt)
  else: p[p.len - 1].add pt

proc lastPt(p: Path): Pt =
  if p.len == 0 or p[p.len - 1].len == 0: return (0.0, 0.0)
  p[p.len - 1][p[p.len - 1].len - 1]

proc dist(a, b: Pt): float = sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y))

proc cubicTo(p: var Path, c1, c2, to: Pt, unit: float) =
  let a = lastPt(p)
  let l = dist(a, c1) + dist(c1, c2) + dist(c2, to)
  let n = max(2, min(40, int(l * unit / 2.0)))
  for i in 1 .. n:
    let t = float(i) / float(n)
    let u = 1.0 - t
    p.lineTo((u * u * u * a.x + 3.0 * u * u * t * c1.x + 3.0 * u * t * t * c2.x + t * t * t * to.x,
              u * u * u * a.y + 3.0 * u * u * t * c1.y + 3.0 * u * t * t * c2.y + t * t * t * to.y))

proc quadTo(p: var Path, c, to: Pt, unit: float) =
  let a = lastPt(p)
  let l = dist(a, c) + dist(c, to)
  let n = max(2, min(40, int(l * unit / 2.0)))
  for i in 1 .. n:
    let t = float(i) / float(n)
    let u = 1.0 - t
    p.lineTo((u * u * a.x + 2.0 * u * t * c.x + t * t * to.x, u * u * a.y + 2.0 * u * t * c.y + t * t * to.y))

proc angleOf(ux, uy, vx, vy: float): float = arctan2(ux * vy - uy * vx, ux * vx + uy * vy)

proc arcTo(p: var Path, rx0, ry0, rot: float, large, sweep: bool, to: Pt, unit: float) =
  ## an SVG elliptical arc (endpoint form) as lines
  let a = lastPt(p)
  var rx = abs(rx0)
  var ry = abs(ry0)
  if rx < 1e-6 or ry < 1e-6:
    p.lineTo(to)
    return
  let phi = rot * PI / 180.0
  let cp = cos(phi)
  let sp = sin(phi)
  let dx = (a.x - to.x) / 2.0
  let dy = (a.y - to.y) / 2.0
  let x1 = cp * dx + sp * dy
  let y1 = -sp * dx + cp * dy
  let l = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
  if l > 1.0:
    rx *= sqrt(l)
    ry *= sqrt(l)
  let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
  let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
  var k = sqrt(max(0.0, num / den))
  if large == sweep: k = -k
  let cx1 = k * rx * y1 / ry
  let cy1 = -k * ry * x1 / rx
  let cx = cp * cx1 - sp * cy1 + (a.x + to.x) / 2.0
  let cy = sp * cx1 + cp * cy1 + (a.y + to.y) / 2.0
  let t1 = angleOf(1.0, 0.0, (x1 - cx1) / rx, (y1 - cy1) / ry)
  var dt = angleOf((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
  if not sweep and dt > 0.0: dt -= 2.0 * PI
  if sweep and dt < 0.0: dt += 2.0 * PI
  let n = max(4, min(64, int(abs(dt) * max(rx, ry) * unit / 2.0)))
  for i in 1 .. n:
    let t = t1 + dt * float(i) / float(n)
    let x = rx * cos(t)
    let y = ry * sin(t)
    p.lineTo((cp * x - sp * y + cx, sp * x + cp * y + cy))

proc parsePath(d: string, unit: float): Path =
  ## SVG path data (M L H V C S Q T A Z, and their relative forms) as closed polygons
  var i = 0
  var cmd = 'M'
  var cur, start, prevC: Pt
  var prevCmd = ' '
  proc skip() =
    while i < d.len and d[i] in {' ', ',', '\n', '\t', '\r'}: inc i
  proc isNumStart(c: char): bool = c in {'0' .. '9', '-', '+', '.'}
  proc num(): float =
    skip()
    let s = i
    if i < d.len and d[i] in {'-', '+'}: inc i
    var dot = false
    while i < d.len:
      let c = d[i]
      if c in {'0' .. '9'}: inc i
      elif c == '.' and not dot:
        dot = true
        inc i
      elif (c == 'e' or c == 'E') and i + 1 < d.len:
        inc i
        if d[i] in {'-', '+'}: inc i
      else: break
    try: parseFloat(d[s ..< i])
    except ValueError: 0.0
  proc flag(): bool =
    skip()
    if i < d.len and (d[i] == '0' or d[i] == '1'):
      let v = d[i] == '1'
      inc i
      return v
    num() != 0.0
  while true:
    skip()
    if i >= d.len: break
    let c = d[i]
    if not isNumStart(c):
      cmd = c
      inc i
      if cmd == 'Z' or cmd == 'z':
        result.lineTo(start)
        cur = start
        prevCmd = cmd
        continue
    let rel = cmd in {'a' .. 'z'}
    let o: Pt = if rel: cur else: (0.0, 0.0)
    case cmd
    of 'M', 'm':
      let x = num()
      let y = num()
      cur = (o.x + x, o.y + y)
      result.moveTo(cur)
      start = cur
      cmd = if rel: 'l' else: 'L'
    of 'L', 'l':
      let x = num()
      let y = num()
      cur = (o.x + x, o.y + y)
      result.lineTo(cur)
    of 'H', 'h':
      cur.x = (if rel: cur.x else: 0.0) + num()
      result.lineTo(cur)
    of 'V', 'v':
      cur.y = (if rel: cur.y else: 0.0) + num()
      result.lineTo(cur)
    of 'C', 'c':
      let a1 = num()
      let a2 = num()
      let b1 = num()
      let b2 = num()
      let e1 = num()
      let e2 = num()
      let c1: Pt = (o.x + a1, o.y + a2)
      let c2: Pt = (o.x + b1, o.y + b2)
      let to: Pt = (o.x + e1, o.y + e2)
      result.cubicTo(c1, c2, to, unit)
      prevC = c2
      cur = to
    of 'S', 's':
      let c1: Pt = if prevCmd in {'C', 'c', 'S', 's'}: (2.0 * cur.x - prevC.x, 2.0 * cur.y - prevC.y) else: cur
      let b1 = num()
      let b2 = num()
      let e1 = num()
      let e2 = num()
      let c2: Pt = (o.x + b1, o.y + b2)
      let to: Pt = (o.x + e1, o.y + e2)
      result.cubicTo(c1, c2, to, unit)
      prevC = c2
      cur = to
    of 'Q', 'q':
      let a1 = num()
      let a2 = num()
      let e1 = num()
      let e2 = num()
      let c1: Pt = (o.x + a1, o.y + a2)
      let to: Pt = (o.x + e1, o.y + e2)
      result.quadTo(c1, to, unit)
      prevC = c1
      cur = to
    of 'T', 't':
      let c1: Pt = if prevCmd in {'Q', 'q', 'T', 't'}: (2.0 * cur.x - prevC.x, 2.0 * cur.y - prevC.y) else: cur
      let e1 = num()
      let e2 = num()
      let to: Pt = (o.x + e1, o.y + e2)
      result.quadTo(c1, to, unit)
      prevC = c1
      cur = to
    of 'A', 'a':
      let rx = num()
      let ry = num()
      let rot = num()
      let large = flag()
      let sweep = flag()
      let e1 = num()
      let e2 = num()
      let to: Pt = (o.x + e1, o.y + e2)
      result.arcTo(rx, ry, rot, large, sweep, to, unit)
      cur = to
    else:
      return # not path data
    prevCmd = cmd

proc rasterFill(r: var Raster, p: Path, k: float) =
  for poly in p:
    if poly.len < 2: continue
    for j in 0 ..< poly.len:
      let a: Pt = (poly[j].x * k, poly[j].y * k)
      let q = poly[(j + 1) mod poly.len]
      rasterLine(r, a, (q.x * k, q.y * k))

proc disc(r: var Raster, c: Pt, rad: float) =
  let n = max(8, min(32, int(rad * 2.5)))
  var prev: Pt = (c.x + rad, c.y)
  for i in 1 .. n:
    let t = float(i) / float(n) * 2.0 * PI
    let q: Pt = (c.x + rad * cos(t), c.y + rad * sin(t))
    rasterLine(r, prev, q)
    prev = q

proc rasterStroke(r: var Raster, p: Path, k: float, width: float) =
  ## round caps and joins: each segment a rectangle and each point a disc, all wound the same
  ## way so they join without seams
  let hw = width / 2.0
  for poly in p:
    for j in 0 ..< poly.len:
      let a: Pt = (poly[j].x * k, poly[j].y * k)
      disc(r, a, hw)
      if j + 1 >= poly.len: continue
      let b: Pt = (poly[j + 1].x * k, poly[j + 1].y * k)
      let dx = b.x - a.x
      let dy = b.y - a.y
      let l = sqrt(dx * dx + dy * dy)
      if l < 1e-4: continue
      let nx = -dy / l * hw
      let ny = dx / l * hw
      let q = [(a.x - nx, a.y - ny), (b.x - nx, b.y - ny), (b.x + nx, b.y + ny), (a.x + nx, a.y + ny)]
      for m in 0 ..< 4: rasterLine(r, q[m], q[(m + 1) mod 4])

# ---------------------------------------------------------------- a pose into a grid

proc rasterise*(pose, cols: int, mode: Mode = mMixed): Grid =
  ## the grid of a pose at cols by rowsFor(cols) cells (a new one each call: the caller caches)
  let rows = rowsFor(cols)
  let W = cols * 2
  let H = rows * 4
  let sv = parseSvg(Poses[pose].svg)
  let vw = max(sv.view[2], 1.0)
  let vh = max(sv.view[3], 1.0)
  let kx = float(W) / vw
  let ky = float(H) / vh
  let stretch = ky / kx        # path points are stretched in y, so the samples are square on screen
  var ink = newSeq[float](W * H)
  var slot = newSeq[int](W * H)
  var r = newRaster(W, H)

  proc paint(r: var Raster, ink: var seq[float], slot: var seq[int], tone: float, sl: int, y0, y1: int) =
    ## a shape only touches the rows of its own box: those are what is summed and cleared
    let W = r.w
    for y in y0 .. y1:
      var acc = 0.0
      let row = y * W
      for x in 0 ..< W:
        acc += r.acc[row + x]
        let c = min(abs(acc), 1.0)
        if c < 0.004: continue
        let i = row + x
        ink[i] = ink[i] * (1.0 - c) + tone * c
        if c >= 0.5 and tone > 0.15: slot[i] = sl
    for i in y0 * W ..< min((y1 + 1) * W + 2, r.acc.len): r.acc[i] = 0.0

  for sh in sv.shapes:
    var p = parsePath(sh.d, kx)
    var ymin = 1e9
    var ymax = -1e9
    for poly in p.mitems:
      for pt in poly.mitems:
        pt.y = pt.y * stretch
        ymin = min(ymin, pt.y * kx)
        ymax = max(ymax, pt.y * kx)
    if ymin > ymax: continue
    let sl = slotOfGroup(sh.group)
    if sh.fill:
      let y0 = max(0, min(H - 1, int(ymin) - 2))
      let y1 = max(0, min(H - 1, int(ymax) + 2))
      rasterFill(r, p, kx)
      paint(r, ink, slot, sh.fillTone, sl, y0, y1)
    if sh.stroke:
      let hw = max(sh.width * kx, 0.6)
      let y0 = max(0, min(H - 1, int(ymin - hw) - 2))
      let y1 = max(0, min(H - 1, int(ymax + hw) + 2))
      rasterStroke(r, p, kx, hw)
      paint(r, ink, slot, sh.strokeTone, sl, y0, y1)

  result.cols = cols
  result.rows = rows
  result.cells = newSeq[Cell](cols * rows)
  proc at(ink: seq[float], W, H, x, y: int): float =
    ink[max(0, min(H - 1, y)) * W + max(0, min(W - 1, x))]
  for cy in 0 ..< rows:
    for cx in 0 ..< cols:
      var sum = 0.0
      var ysum = 0.0
      var weight: array[Slots, float]
      var jxx, jyy, jxy = 0.0
      for sy in 0 ..< 4:
        for sx in 0 ..< 2:
          let x = cx * 2 + sx
          let y = cy * 4 + sy
          let v = ink[y * W + x]
          sum += v
          ysum += v * (float(sy) + 0.5)
          weight[slot[y * W + x]] += v
      # the structure tensor over the cell and a sample around it
      for y in cy * 4 - 1 .. cy * 4 + 4:
        for x in cx * 2 - 1 .. cx * 2 + 2:
          let gx = (at(ink, W, H, x + 1, y - 1) + 2.0 * at(ink, W, H, x + 1, y) + at(ink, W, H, x + 1, y + 1)) -
                   (at(ink, W, H, x - 1, y - 1) + 2.0 * at(ink, W, H, x - 1, y) + at(ink, W, H, x - 1, y + 1))
          let gy = (at(ink, W, H, x - 1, y + 1) + 2.0 * at(ink, W, H, x, y + 1) + at(ink, W, H, x + 1, y + 1)) -
                   (at(ink, W, H, x - 1, y - 1) + 2.0 * at(ink, W, H, x, y - 1) + at(ink, W, H, x + 1, y - 1))
          jxx += gx * gx
          jyy += gy * gy
          jxy += gx * gy
      let m = sum / 8.0
      var best = 0
      for s in 1 ..< Slots:
        if weight[s] > weight[best]: best = s
      var cell = Cell(ch: ' ', slot: best, d: 0)
      if m >= 0.045:
        let idx = max(1, min(9, int(pow(m, 0.8) * 10.0)))
        cell.d = idx
        cell.ch = Ramp[idx]
        if mode != mRamp:
          var lo = 0.16
          var hi = 0.66
          if mode == mLine:
            lo = 0.08
            hi = 0.92
          let tr = jxx + jyy
          if m >= lo and m <= hi and tr > 1.2:
            let coh = sqrt((jxx - jyy) * (jxx - jyy) + 4.0 * jxy * jxy) / tr
            if coh >= 0.55:
              let tg = 0.5 * arctan2(2.0 * jxy, jxx - jyy)   # the gradient's direction
              var phi = tg + PI / 2.0                          # the stroke's
              while phi < 0.0: phi += PI
              while phi >= PI: phi -= PI
              let q = int(phi / (PI / 4.0) + 0.5) mod 4        # 0 horizontal, 1 down-right, 2 vertical, 3 up-right
              case q
              of 0:
                let yFrac = (ysum / sum) / 4.0                 # where the ink sits in the cell
                cell.ch = if yFrac > 0.68: '_' else: '-'
              of 1: cell.ch = '\\'
              of 2: cell.ch = '|'
              else: cell.ch = '/'
      result.cells[cy * cols + cx] = cell

proc toText*(g: Grid): string =
  ## the grid as lines of text (what the site and the checks read)
  for y in 0 ..< g.rows:
    for x in 0 ..< g.cols: result.add g.cells[y * g.cols + x].ch
    result.add '\n'
