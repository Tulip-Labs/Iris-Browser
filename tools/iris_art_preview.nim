## Contact sheets of Iris's eight poses, in characters, for review (CI keeps them on the
## ci-shots branch under art/<sha7>/).
##
##   nim r -d:release tools/iris_art_preview.nim OUTDIR [COLS_S COLS_M COLS_L]
##
## writes into OUTDIR: art-S.png, art-M.png, art-L.png (the eight poses, each in the colours of
## its own theme, on the white-to-colour gradient, in the order of the themes: dawn, mist, mint,
## citrus on the first row, lilac, sand, sky, peach on the second), pose-SIZE.txt (the grids as
## text) and times.txt (the cost of the first draw of each size: min, median, p90, max of
## repeated rasterisations). Rasterising is site/irisart.nim, the code the website runs.
## The glyphs are drawn here from a few strokes each (no font is needed), so the sheets show
## the density and the shapes, not DejaVu's own outlines.
import std/[algorithm, math, monotimes, os, strformat, strutils, times]
import ../site/irisart

# ---------------------------------------------------------------- PNG, stored (no compression)

var crcTable: array[256, uint32]
for n in 0 ..< 256:
  var c = uint32(n)
  for k in 0 ..< 8:
    c = if (c and 1'u32) != 0: 0xEDB88320'u32 xor (c shr 1) else: c shr 1
  crcTable[n] = c

proc crc32(data: string): uint32 =
  var c = 0xFFFFFFFF'u32
  for ch in data: c = crcTable[int((c xor uint32(ord(ch))) and 0xFF'u32)] xor (c shr 8)
  c xor 0xFFFFFFFF'u32

proc be32(v: uint32): string =
  result = newString(4)
  result[0] = char((v shr 24) and 0xFF'u32)
  result[1] = char((v shr 16) and 0xFF'u32)
  result[2] = char((v shr 8) and 0xFF'u32)
  result[3] = char(v and 0xFF'u32)

proc chunk(kind, data: string): string =
  be32(uint32(data.len)) & kind & data & be32(crc32(kind & data))

proc adler32(data: string): uint32 =
  var a = 1'u32
  var b = 0'u32
  for ch in data:
    a = (a + uint32(ord(ch))) mod 65521'u32
    b = (b + a) mod 65521'u32
  (b shl 16) or a

proc encodePng(w, h: int, rgb: string): string =
  ## rgb: w * h * 3 bytes. The deflate stream is stored blocks: big, but plain and certain.
  var raw = newStringOfCap(h * (w * 3 + 1))
  for y in 0 ..< h:
    raw.add '\0'
    raw.add rgb[y * w * 3 ..< (y + 1) * w * 3]
  var z = "\x78\x01"
  var pos = 0
  while pos < raw.len:
    let n = min(65535, raw.len - pos)
    z.add(if pos + n >= raw.len: '\x01' else: '\x00')
    z.add char(n and 0xFF)
    z.add char((n shr 8) and 0xFF)
    z.add char((not n) and 0xFF)
    z.add char(((not n) shr 8) and 0xFF)
    z.add raw[pos ..< pos + n]
    pos += n
  z.add be32(adler32(raw))
  "\x89PNG\r\n\x1a\n" & chunk("IHDR", be32(uint32(w)) & be32(uint32(h)) & "\x08\x02\x00\x00\x00") & chunk("IDAT", z) & chunk("IEND", "")

# ---------------------------------------------------------------- glyphs from strokes

type Seg = tuple[x0, y0, x1, y1: float]   # in a cell's unit box, y down

proc circleSegs(cx, cy, rx, ry: float, n = 14): seq[Seg] =
  for i in 0 ..< n:
    let a0 = 2.0 * 3.14159265 * float(i) / float(n)
    let a1 = 2.0 * 3.14159265 * float(i + 1) / float(n)
    result.add (cx + rx * cos(a0), cy + ry * sin(a0), cx + rx * cos(a1), cy + ry * sin(a1))

proc glyphSegs(c: char): seq[Seg] =
  case c
  of '.': @[(0.5, 0.85, 0.5, 0.85)]
  of ':': @[(0.5, 0.45, 0.5, 0.45), (0.5, 0.85, 0.5, 0.85)]
  of '-': @[(0.18, 0.55, 0.82, 0.55)]
  of '=': @[(0.18, 0.42, 0.82, 0.42), (0.18, 0.68, 0.82, 0.68)]
  of '+': @[(0.18, 0.55, 0.82, 0.55), (0.5, 0.25, 0.5, 0.85)]
  of '*': @[(0.18, 0.45, 0.82, 0.45), (0.28, 0.22, 0.72, 0.68), (0.72, 0.22, 0.28, 0.68)]
  of '#': @[(0.38, 0.15, 0.30, 0.92), (0.72, 0.15, 0.64, 0.92), (0.14, 0.38, 0.88, 0.38), (0.12, 0.70, 0.86, 0.70)]
  of '%': circleSegs(0.27, 0.3, 0.17, 0.14, 10) & circleSegs(0.73, 0.76, 0.17, 0.14, 10) & @[(0.82, 0.1, 0.18, 0.94)]
  of '@': circleSegs(0.5, 0.56, 0.38, 0.36) & circleSegs(0.52, 0.56, 0.16, 0.16, 10) & @[(0.68, 0.4, 0.68, 0.78), (0.68, 0.78, 0.86, 0.7)]
  of '/': @[(0.8, 0.06, 0.2, 0.96)]
  of '\\': @[(0.2, 0.06, 0.8, 0.96)]
  of '|': @[(0.5, 0.02, 0.5, 0.98)]
  of '_': @[(0.08, 0.95, 0.92, 0.95)]
  else: @[]

proc glyphBitmap(c: char, cw, ch: int): seq[float] =
  ## coverage 0..1 of each pixel of a cell cw by ch: a stroke's distance to the pixel's centre
  result = newSeq[float](cw * ch)
  let segs = glyphSegs(c)
  let hw = max(0.55, 0.085 * float(cw))   # half the stroke width, in pixels
  for y in 0 ..< ch:
    for x in 0 ..< cw:
      let (px, py) = ((float(x) + 0.5), (float(y) + 0.5))
      var best = 1e9
      for s in segs:
        let (ax, ay, bx, by) = (s.x0 * float(cw), s.y0 * float(ch), s.x1 * float(cw), s.y1 * float(ch))
        let (dx, dy) = (bx - ax, by - ay)
        let l2 = dx * dx + dy * dy
        let t = if l2 < 1e-9: 0.0 else: max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / l2))
        let (qx, qy) = (ax + dx * t - px, ay + dy * t - py)
        best = min(best, sqrt(qx * qx + qy * qy))
      result[y * cw + x] = max(0.0, min(1.0, hw + 0.5 - best))

# ---------------------------------------------------------------- the sheets

proc median(a: seq[float]): float = a[a.len div 2]

proc main() =
  let args = commandLineParams()
  if args.len < 1: quit("usage: iris_art_preview OUTDIR [COLS_S COLS_M COLS_L]", 2)
  let outDir = args[0]
  createDir outDir
  var sizes = [("S", 36, 10, 19), ("M", 64, 6, 12), ("L", 110, 6, 12)]   # name, columns, cell width, cell height in pixels
  if args.len >= 4:
    for i in 0 ..< 3: sizes[i][1] = parseInt(args[1 + i])
  var times = "raster time of the first draw (the grid is cached after it), Nim native, " & $Poses.len & " poses x 9 runs each, microseconds\n"
  var failures = 0
  for (name, cols, cw, ch) in sizes:
    let rows = rowsFor(cols)
    let tileW = cols * cw
    let tileH = rows * ch
    let gap = 12
    let perRow = 4
    let sheetW = perRow * tileW + (perRow + 1) * gap
    let sheetH = 2 * tileH + 3 * gap
    var img = newString(sheetW * sheetH * 3)
    for i in 0 ..< img.len: img[i] = '\xFF'
    var bitmaps: array[256, seq[float]]
    for c in Ramp & "/\\|_-": bitmaps[ord(c)] = glyphBitmap(c, cw, ch)
    var runs: seq[float]
    for pi in 0 ..< Poses.len:
      # the theme whose pose it is
      var th = Themes[0]
      for t in Themes:
        if t.pose == Poses[pi].id: th = t
      let cols3 = slotColours(th.name)
      var samples: seq[float]
      var g: Grid
      for rep in 0 ..< 9:
        let t0 = getMonoTime()
        g = rasterise(pi, cols, mMixed)
        samples.add float((getMonoTime() - t0).inMicroseconds)
      samples.sort()
      runs.add samples
      times.add &"{name} {cols} x {rows} {Poses[pi].id:9} min {samples[0]:8.0f} median {median(samples):8.0f} max {samples[^1]:8.0f}\n"
      writeFile(outDir / (Poses[pi].id & "-" & name & ".txt"), toText(g))
      # the invariants a sheet must not hide: pure ASCII, the right size, something drawn but not a block
      var ink, dense = 0
      for c in g.cells:
        if ord(c.ch) > 126 or (ord(c.ch) < 32): inc failures
        if c.ch != ' ': inc ink
        if c.d >= 8: inc dense
      if g.cells.len != cols * rows or ink * 100 < g.cells.len * 4 or dense * 2 > g.cells.len:
        echo &"FAIL: {Poses[pi].id} at {cols}: {ink} cells with a character of {g.cells.len}, {dense} dense"
        inc failures
      # the tile: white to a tint of the theme, then the glyphs
      let tx = gap + (pi mod perRow) * (tileW + gap)
      let ty = gap + (pi div perRow) * (tileH + gap)
      let tint = hsv(th.hue, 0.20, 1.0)
      let (tr, tg, tb) = (float((tint shr 16) and 255), float((tint shr 8) and 255), float(tint and 255))
      for y in 0 ..< tileH:
        let f = float(y) / float(tileH)
        let (r, gg, b) = (255.0 + (tr - 255.0) * f, 255.0 + (tg - 255.0) * f, 255.0 + (tb - 255.0) * f)
        for x in 0 ..< tileW:
          let o = ((ty + y) * sheetW + tx + x) * 3
          img[o] = char(int(r)); img[o + 1] = char(int(gg)); img[o + 2] = char(int(b))
      for cy in 0 ..< rows:
        for cx in 0 ..< cols:
          let cell = g.cells[cy * cols + cx]
          if cell.ch == ' ': continue
          let col = cols3[cell.slot]
          let (fr, fg, fb) = (float((col shr 16) and 255), float((col shr 8) and 255), float(col and 255))
          let bm = bitmaps[ord(cell.ch)]
          for y in 0 ..< ch:
            for x in 0 ..< cw:
              let a = bm[y * cw + x]
              if a <= 0.0: continue
              let o = ((ty + cy * ch + y) * sheetW + tx + cx * cw + x) * 3
              img[o] = char(int(float(ord(img[o])) * (1.0 - a) + fr * a))
              img[o + 1] = char(int(float(ord(img[o + 1])) * (1.0 - a) + fg * a))
              img[o + 2] = char(int(float(ord(img[o + 2])) * (1.0 - a) + fb * a))
    writeFile(outDir / ("art-" & name & ".png"), encodePng(sheetW, sheetH, img))
    runs.sort()
    times.add &"{name}: all poses together: min {runs[0]:.0f}, median {median(runs):.0f}, p90 {runs[runs.len * 9 div 10]:.0f}, max {runs[^1]:.0f} microseconds\n"
  writeFile(outDir / "times.txt", times)
  echo times
  if failures > 0:
    echo failures, " invariant(s) broken"
    quit(1)
  echo "sheets written to ", outDir

main()
