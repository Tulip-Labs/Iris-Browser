## The portrait on the home page: Iris, drawn in characters, moving. Compiled to
## JavaScript by site/build.nim (nim js); p5.js comes from a CDN, pinned by its hash.
##
##   the rainbow   a band of the spectrum drifts across the picture, diagonally
##   the pointer   characters near it are pushed away and turn gold
##   a click       a ring runs out and scrambles the characters it crosses
##   the stars     a few cells flash and fade
##
## The art is linux/resources/ascii-hero-{light,dark}.{txt,map,pal}, the same files
## the app draws: 230 by 124 cells, a character for the density and one of eight
## colours for each cell. They are read when this file is compiled, so nothing
## generated is committed.
##
## Responsive: the picture is drawn with as many cells as fit the box it lives in
## (from 56 columns up to the art's own 230), each cell standing for a block of the
## art, and drawn again when the window changes. The aspect never changes.
## It sleeps while it is off screen, and holds still for people who ask for less motion.
##
## For the CI check, the box carries data-cols, data-rows, data-frame (p5's frame count, which
## stops while the picture sleeps), data-gold and data-ring (how many cells the pointer and the
## click's ring are acting on) and data-ink (how many of the sampled pixels of the canvas
## are not the background, per thousand).
import std/[dom, jsffi, math, strutils]

const
  SrcCols = 230
  SrcRows = 124
  Ramp = " .:-=+*#%@"   # density 0 (nothing) to 9
  Offset = 40           # a cell is one character: Offset + density * 8 + colour
  Cell = 0.517          # a character's width over its height

proc pack(txt, map: string): string {.compileTime.} =
  let t = txt.splitLines()
  let m = map.splitLines()
  doAssert t.len >= SrcRows and m.len >= SrcRows, "ascii-hero: fewer than " & $SrcRows & " rows"
  for y in 0 ..< SrcRows:
    doAssert t[y].len <= SrcCols, "ascii-hero: a row is wider than " & $SrcCols
    doAssert m[y].len >= t[y].len, "ascii-hero: the colour map is shorter than the text on row " & $y
    for x in 0 ..< SrcCols:
      if x >= t[y].len or t[y][x] == ' ':
        result.add ' '
      else:
        let d = Ramp.find(t[y][x])
        let k = ord(m[y][x]) - ord('0')
        doAssert d > 0, "ascii-hero: a character that is not in the ramp, row " & $y
        doAssert k >= 0 and k < 8, "ascii-hero: a colour outside 0..7, row " & $y
        result.add chr(Offset + d * 8 + k)

proc palette(s: string): array[8, int] {.compileTime.} =
  let w = s.splitWhitespace()
  doAssert w.len >= 8, "ascii-hero: the palette has fewer than 8 colours"
  for i in 0 ..< 8: result[i] = parseHexInt(w[i])

const
  Art = [pack(staticRead("../linux/resources/ascii-hero-light.txt"), staticRead("../linux/resources/ascii-hero-light.map")),
         pack(staticRead("../linux/resources/ascii-hero-dark.txt"), staticRead("../linux/resources/ascii-hero-dark.map"))]
  Pal = [palette(staticRead("../linux/resources/ascii-hero-light.pal")),
         palette(staticRead("../linux/resources/ascii-hero-dark.pal"))]

type
  Theme = object
    bg, gold, ink: int   # 0xRRGGBB
    v: float             # the rainbow's brightness
  Ring = object
    x, y, t: float
  Star = object
    i: int
    t0, life: float

const
  Themes = [Theme(bg: 0xF8F3E8, gold: 0xA9761F, ink: 0x3B0409, v: 85.0),
            Theme(bg: 0x110607, gold: 0xD8AA6C, ink: 0xF1D4C4, v: 100.0)]
  Glyphs = [cstring" ", cstring".", cstring":", cstring"-", cstring"=", cstring"+", cstring"*", cstring"#", cstring"%", cstring"@"]
  Scramble = [cstring"0", cstring"1", cstring"#", cstring"@", cstring"%", cstring"&", cstring"*", cstring"+", cstring"=", cstring"<", cstring">", cstring"/", cstring("\\"), cstring"|"]

# ---------------------------------------------------------------- p5, as little of it as is used

type P5 = ref object of JsRoot

proc hasP5(): bool {.importjs: "(typeof p5 === 'function')".}
proc newP5(sk: proc (p: P5), host: Element): P5 {.importjs: "new p5(#, #)".}
proc onSetup(p: P5, f: proc ()) {.importjs: "#.setup = #".}
proc onDraw(p: P5, f: proc ()) {.importjs: "#.draw = #".}
proc onResized(p: P5, f: proc ()) {.importjs: "#.windowResized = #".}
proc onPressed(p: P5, f: proc ()) {.importjs: "#.mousePressed = #".}
proc pCreateCanvas(p: P5, w, h: int) {.importjs: "#.createCanvas(#, #)".}
proc pResizeCanvas(p: P5, w, h: int) {.importjs: "#.resizeCanvas(#, #, true)".}
proc pCreateGraphics(p: P5, w, h: int): P5 {.importjs: "#.createGraphics(#, #)".}
proc pRemove(g: P5) {.importjs: "#.remove()".}
proc pSetDensity(p: P5, d: float) {.importjs: "#.pixelDensity(#)".}
proc pBackgroundRgb(p: P5, r, g, b: int) {.importjs: "#.background(#, #, #)".}
proc pFillRgb(p: P5, r, g, b: int) {.importjs: "#.fill(#, #, #)".}
proc pNoStroke(p: P5) {.importjs: "#.noStroke()".}
proc pMono(p: P5) {.importjs: "#.textFont('monospace')".}
proc pSize(p: P5, size: float) {.importjs: "#.textSize(#)".}
proc pAlignTopLeft(p: P5) {.importjs: "#.textAlign('left', 'top')".}
proc pText(p: P5, s: cstring, x, y: float) {.importjs: "#.text(#, #, #)".}
proc pRect(p: P5, x, y, w, h: float) {.importjs: "#.rect(#, #, #, #)".}
proc pCircle(p: P5, x, y, d: float) {.importjs: "#.circle(#, #, #)".}
proc pImage(p: P5, g: P5, x, y, w, h: float) {.importjs: "#.image(#, #, #, #, #)".}
proc pMillis(p: P5): float {.importjs: "#.millis()".}
proc pFrames(p: P5): int {.importjs: "#.frameCount".}
proc pMouseX(p: P5): float {.importjs: "#.mouseX".}
proc pMouseY(p: P5): float {.importjs: "#.mouseY".}
proc pWidth(p: P5): float {.importjs: "#.width".}
proc pHeight(p: P5): float {.importjs: "#.height".}
proc pLoop(p: P5) {.importjs: "#.loop()".}
proc pNoLoop(p: P5) {.importjs: "#.noLoop()".}
proc pRedraw(p: P5) {.importjs: "#.redraw()".}

# how many of the sampled pixels of the canvas are not the background, per thousand
proc pInk(p: P5, bg: int): int {.importjs: "(function (p, bg) { var c = p.drawingContext, d = c.getImageData(0, 0, c.canvas.width, c.canvas.height).data, r = (bg >> 16) & 255, g = (bg >> 8) & 255, b = bg & 255, n = 0, m = 0; for (var i = 0; i < d.length; i += 16) { m++; if (Math.abs(d[i] - r) + Math.abs(d[i + 1] - g) + Math.abs(d[i + 2] - b) > 40) n++; } return m ? Math.round(n * 1000 / m) : 0; })(#, #)".}

# ---------------------------------------------------------------- the page

proc boxWidth(e: Element): int {.importjs: "#.clientWidth".}
proc addClass(e: Element, c: cstring) {.importjs: "#.classList.add(#)".}
proc observeVisible(cb: proc (v: bool), e: Element) {.importjs: "new IntersectionObserver(function (e) { #(e[0].isIntersecting); }, { threshold: 0 }).observe(#)".}
proc viewWidth(): float {.importjs: "(window.innerWidth)".}
proc pixelRatio(): float {.importjs: "(window.devicePixelRatio || 1)".}
proc prefersCalm(): bool {.importjs: "matchMedia('(prefers-reduced-motion: reduce)').matches".}
proc rnd(): float {.importjs: "Math.random()".}
proc hasObserver(): bool {.importjs: "('IntersectionObserver' in window)".}

# ---------------------------------------------------------------- state

var
  P, base: P5
  box: Element
  dark, calm, awake, dirty, probe: bool
  cols, rows: int
  cw, ch, fs: float
  # the cells that have a character, as parallel lists
  cx, cy, cd, ck: seq[int]    # column, row, density (1..9), colour (0..7)
  cu: seq[float]              # how far along the diagonal, 0..1
  rings: seq[Ring]
  stars: seq[Star]
  nGold, nRing: int           # cells under the pointer and under rings, in the last frame (for the CI check)

proc theme(): Theme = Themes[if dark: 1 else: 0]
proc red(c: int): int = (c shr 16) and 255
proc green(c: int): int = (c shr 8) and 255
proc blue(c: int): int = c and 255
proc pFill(p: P5, c: int) = p.pFillRgb(red(c), green(c), blue(c))
proc pBackground(p: P5, c: int) = p.pBackgroundRgb(red(c), green(c), blue(c))
proc pFont(p: P5, size: float) =
  p.pMono()
  p.pSize(size)
  p.pAlignTopLeft()

proc hsv(h, s, v: float): int =
  ## h in 0..360, s and v in 0..1, as 0xRRGGBB
  let c = v * s
  let hh = h / 60.0
  let x = c * (1.0 - abs(hh - 2.0 * floor(hh / 2.0) - 1.0))
  var (r, g, b) = (0.0, 0.0, 0.0)
  if hh < 1.0: (r, g, b) = (c, x, 0.0)
  elif hh < 2.0: (r, g, b) = (x, c, 0.0)
  elif hh < 3.0: (r, g, b) = (0.0, c, x)
  elif hh < 4.0: (r, g, b) = (0.0, x, c)
  elif hh < 5.0: (r, g, b) = (x, 0.0, c)
  else: (r, g, b) = (c, 0.0, x)
  let m = v - c
  (int(round((r + m) * 255.0)) shl 16) or (int(round((g + m) * 255.0)) shl 8) or int(round((b + m) * 255.0))

proc resample() =
  ## the art in cols by rows cells: each cell takes the mean density of the block of
  ## art it covers and the colour that weighs most in it
  cx.setLen(0); cy.setLen(0); cd.setLen(0); ck.setLen(0); cu.setLen(0)
  let art = Art[if dark: 1 else: 0]
  let fx = SrcCols / cols
  let fy = SrcRows / rows
  let gain = 1.0 + 0.3 * (1.0 - 1.0 / max(1.0, fx))   # a mean is paler than its strokes
  for y in 0 ..< rows:
    let y0 = int(floor(y.float * fy))
    let y1 = min(SrcRows, max(y0 + 1, int(floor((y + 1).float * fy))))
    for x in 0 ..< cols:
      let x0 = int(floor(x.float * fx))
      let x1 = min(SrcCols, max(x0 + 1, int(floor((x + 1).float * fx))))
      var sum = 0
      var weight: array[8, int]
      for sy in y0 ..< y1:
        for sx in x0 ..< x1:
          let code = ord(art[sy * SrcCols + sx])
          if code != 32:
            let v = code - Offset
            sum += v div 8
            weight[v mod 8] += v div 8
      let mean = sum.float / ((y1 - y0) * (x1 - x0)).float
      var lv = int(round(min(9.0, mean * gain)))
      if lv == 0 and mean >= 0.3: lv = 1
      if lv == 0: continue
      var best = 0
      for k in 1 ..< 8:
        if weight[k] > weight[best]: best = k
      cx.add x; cy.add y; cd.add lv; ck.add best
      cu.add x.float / cols.float * 0.75 + y.float / rows.float * 0.25

proc layout() =
  dirty = false
  let t = theme()
  var w = boxWidth(box)
  if w < 120: w = 120
  # smaller characters on a bigger screen: more of the art shows
  let big = max(0.0, min(1.0, (viewWidth() - 360.0) / 1560.0))
  let want = 5.2 - 0.8 * big
  cols = max(56, min(SrcCols, int(w.float / want)))
  rows = max(1, int(round(cols.float * SrcRows.float / SrcCols.float)))
  cw = w.float / cols.float
  ch = cw / Cell
  fs = cw / 0.602
  resample()
  P.pResizeCanvas(w, int(round(ch * rows.float)))
  if not base.isNil: base.pRemove()
  base = P.pCreateGraphics(w, int(round(ch * rows.float)))
  base.pBackground(t.bg)
  base.pFont(fs)
  base.pNoStroke()
  for i in 0 ..< cx.len:
    base.pFill(Pal[if dark: 1 else: 0][ck[i]])
    base.pText(Glyphs[cd[i]], cx[i].float * cw, cy[i].float * ch)
  box.setAttribute(cstring"data-cols", cstring($cols))
  box.setAttribute(cstring"data-rows", cstring($rows))
  probe = true

proc put(i: int, col: int, g: cstring, dx = 0.0, dy = 0.0) =
  ## rub the cell out and write it again
  P.pFill(theme().bg)
  P.pRect(cx[i].float * cw, cy[i].float * ch, cw, ch)
  P.pFill(col)
  P.pText(g, cx[i].float * cw + dx, cy[i].float * ch + dy)

proc overlay(t: float) =
  nGold = 0
  nRing = 0
  let th = theme()
  let w = P.pWidth()
  let h = P.pHeight()

  # the rainbow
  let k = t * 0.07
  let u0 = (k - floor(k / 1.5) * 1.5) - 0.25
  let bw = 0.07
  for i in 0 ..< cx.len:
    let d = cu[i] - u0
    if d > -bw and d < bw:
      put(i, hsv(((d + bw) / (2.0 * bw)) * 300.0, 0.7, th.v / 100.0), Glyphs[cd[i]])

  # the pointer: push away, and turn gold
  let mx = P.pMouseX()
  let my = P.pMouseY()
  if mx > 0 and my > 0 and mx < w and my < h:
    let r = w * 0.07
    let px = mx / cw
    let py = my / ch
    let rx = r / cw
    let ry = r / ch
    P.pFill(th.bg)
    P.pCircle(mx, my, r * 2.1)
    P.pFill(th.gold)
    for i in 0 ..< cx.len:
      if abs(cx[i].float - px) > rx or abs(cy[i].float - py) > ry: continue
      let dx = (cx[i].float + 0.5) * cw - mx
      let dy = (cy[i].float + 0.5) * ch - my
      let d = sqrt(dx * dx + dy * dy)
      if d > r: continue
      let f = 1.0 - d / r
      let push = f * f * r * 0.5
      inc nGold
      P.pText(Glyphs[cd[i]], cx[i].float * cw + dx / (d + 1.0) * push, cy[i].float * ch + dy / (d + 1.0) * push)

  # a click: a ring that scrambles what it crosses
  var live: seq[Ring]
  for r in rings:
    if t - r.t < 2.2: live.add r
  rings = live
  for r in rings:
    let rad = (t - r.t) * max(w, h) * 0.45
    let band = 12.0 + (t - r.t) * 6.0
    for i in 0 ..< cx.len:
      let dx = (cx[i].float + 0.5) * cw - r.x
      let dy = (cy[i].float + 0.5) * ch - r.y
      let d = abs(sqrt(dx * dx + dy * dy) - rad)
      if d < band:
        inc nRing
        put(i, if d < band / 3.0: th.gold else: th.ink, Scramble[(cx[i] * 7 + cy[i] * 13 + int(floor(t * 18.0))) mod Scramble.len])

  # the stars: a few cells flash and fade
  if cx.len > 0 and P.pFrames() mod 3 == 0 and stars.len < 24:
    stars.add Star(i: int(floor(rnd() * cx.len.float)), t0: t, life: 0.7 + rnd() * 0.8)
  var left: seq[Star]
  for s in stars:
    if t - s.t0 < s.life: left.add s
  stars = left
  for s in stars:
    put(s.i, th.gold, if 1.0 - (t - s.t0) / s.life > 0.5: cstring"*" else: cstring"+")

proc draw() =
  box.setAttribute(cstring"data-frame", cstring($P.pFrames()))
  if dirty: layout()
  P.pFont(fs)
  P.pNoStroke()
  P.pImage(base, 0.0, 0.0, P.pWidth(), P.pHeight())
  if not calm:
    overlay(P.pMillis() / 1000.0)
    box.setAttribute(cstring"data-gold", cstring($nGold))
    box.setAttribute(cstring"data-ring", cstring($nRing))
  if probe:
    probe = false
    box.setAttribute(cstring"data-ink", cstring($P.pInk(theme().bg)))

proc setup() =
  P.pSetDensity(min(2.0, pixelRatio()))
  P.pCreateCanvas(max(120, boxWidth(box)), 400)
  layout()
  if calm: P.pNoLoop()

proc resized() =
  dirty = true
  if calm: P.pRedraw()

proc pressed() =
  let x = P.pMouseX()
  let y = P.pMouseY()
  if calm or x < 0 or y < 0 or x >= P.pWidth() or y >= P.pHeight(): return
  rings.add Ring(x: x, y: y, t: P.pMillis() / 1000.0)

proc sketch(p: P5) =
  P = p
  p.onSetup(setup)
  p.onDraw(draw)
  p.onResized(resized)
  p.onPressed(pressed)

proc isDark(): bool =
  document.documentElement.getAttribute(cstring"data-theme") == cstring"dark"

proc themeChanged(e: Event) =
  ## the theme button changes the picture
  dark = isDark()
  dirty = true
  if calm: P.pRedraw()

proc visibleChanged(v: bool) =
  awake = v
  if calm: return
  if v: P.pLoop() else: P.pNoLoop()

proc main() =
  box = document.getElementById(cstring"portrait")
  if box.isNil or not hasP5(): return
  dark = isDark()
  calm = prefersCalm()
  awake = true
  discard newP5(sketch, box)
  box.addClass(cstring"is-live")
  document.addEventListener(cstring"iris-theme", themeChanged)
  if hasObserver(): observeVisible(visibleChanged, box)

main()
