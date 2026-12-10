## The portrait on the home page: Iris, drawn in characters, moving. Compiled to
## JavaScript by site/build.nim (nim js); p5.js comes from a CDN, pinned by its hash.
##
##   the rainbow   a band of the spectrum drifts across the picture, diagonally
##   the pointer   characters near it are pushed away and turn gold
##   a click       a ring runs out and scrambles the characters it crosses
##   the stars     a few cells flash and fade
##
## The art is Iris herself, in the pose of the page's theme (dawn standing, mist flying, mint
## kneeling with a pitcher, citrus running, lilac seated, sand reaching up, sky as the arc of the
## rainbow she spans, peach resting): the drawings are assets/iris/*.svg, rasterised into
## characters by site/irisart.nim (the Nim twin of the app's linux/src/iris_art_grid.odin) when the
## page loads, once per size and pose (cached; a theme change draws the new pose, it does not
## rasterise again for a size already seen). Colours come from the theme (site/themes.nim).
##
## Responsive: the picture is drawn with as many cells as fit the box it lives in
## (from 56 columns up to 200), the rows keeping the figure's aspect, and drawn again when the
## window changes. The canvas is transparent: the page's gradient shows through.
## It sleeps while it is off screen, and holds still for people who ask for less motion.
##
## For the CI check, the box carries data-pose, data-cols, data-rows, data-frame (p5's frame count, which
## stops while the picture sleeps), data-gold and data-ring (how many cells the pointer and the
## click's ring are acting on) and data-ink (how many of the sampled pixels of the canvas
## are drawn on, per thousand).
import std/[dom, jsffi, math, strutils, tables]
import themes, irisart

type
  Ring = object
    x, y, t: float
  Star = object
    i: int
    t0, life: float

const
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
proc pClear(p: P5) {.importjs: "#.clear()".}
proc pClearRect(p: P5, x, y, w, h: float) {.importjs: "#.drawingContext.clearRect(#, #, #, #)".}
proc pClearCircle(p: P5, x, y, r: float) {.importjs: "(function (c, x, y, r) { c.save(); c.beginPath(); c.arc(x, y, r, 0, 6.283185307179586); c.clip(); c.clearRect(x - r, y - r, 2 * r, 2 * r); c.restore(); })(#.drawingContext, #, #, #)".}
proc pFillRgb(p: P5, r, g, b: int) {.importjs: "#.fill(#, #, #)".}
proc pNoStroke(p: P5) {.importjs: "#.noStroke()".}
proc pMono(p: P5) {.importjs: "#.textFont('monospace')".}
proc pSize(p: P5, size: float) {.importjs: "#.textSize(#)".}
proc pAlignTopLeft(p: P5) {.importjs: "#.textAlign('left', 'top')".}
proc pText(p: P5, s: cstring, x, y: float) {.importjs: "#.text(#, #, #)".}
proc pRect(p: P5, x, y, w, h: float) {.importjs: "#.rect(#, #, #, #)".}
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

# how many of the sampled pixels of the canvas are drawn on (not transparent), per thousand
proc pInk(p: P5): int {.importjs: "(function (p) { var c = p.drawingContext, d = c.getImageData(0, 0, c.canvas.width, c.canvas.height).data, n = 0, m = 0; for (var i = 3; i < d.length; i += 16) { m++; if (d[i] > 40) n++; } return m ? Math.round(n * 1000 / m) : 0; })(#)".}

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
  calm, awake, dirty, probe: bool
  cols, rows: int
  cw, ch, fs: float
  themeName: string
  poseIdx: int
  palette: Palette
  slotCol: array[Slots, int]
  grids: Table[string, Grid]  # the rasterised poses, one per (pose, columns): made once
  # the cells that have a character, as parallel lists
  cx, cy, ck: seq[int]        # column, row, colour (0xRRGGBB)
  cg: seq[cstring]            # the character
  cu: seq[float]              # how far along the diagonal, 0..1
  rings: seq[Ring]
  stars: seq[Star]
  nGold, nRing: int           # cells under the pointer and under rings, in the last frame (for the CI check)

proc red(c: int): int = (c shr 16) and 255
proc green(c: int): int = (c shr 8) and 255
proc blue(c: int): int = c and 255
proc pFill(p: P5, c: int) = p.pFillRgb(red(c), green(c), blue(c))
proc pFont(p: P5, size: float) =
  p.pMono()
  p.pSize(size)
  p.pAlignTopLeft()

proc gridFor(): Grid =
  ## the pose at this many columns, from the cache when it was made before
  let key = Poses[poseIdx].id & "/" & $cols
  if not grids.hasKey(key): grids[key] = rasterise(poseIdx, cols, mMixed)
  grids[key]

proc resample() =
  ## the cells that have a character, with the colour of their slot in this theme
  cx.setLen(0); cy.setLen(0); ck.setLen(0); cg.setLen(0); cu.setLen(0)
  let g = gridFor()
  for y in 0 ..< rows:
    for x in 0 ..< cols:
      let c = g.cells[y * cols + x]
      if c.ch == ' ': continue
      cx.add x; cy.add y; ck.add slotCol[c.slot]; cg.add cstring($c.ch)
      cu.add x.float / cols.float * 0.75 + y.float / rows.float * 0.25

proc layout() =
  dirty = false
  var w = boxWidth(box)
  if w < 120: w = 120
  # smaller characters on a bigger screen: more of the art shows
  let big = max(0.0, min(1.0, (viewWidth() - 360.0) / 1560.0))
  let want = 5.2 - 0.8 * big
  cols = max(56, min(200, int(w.float / want)))
  rows = rowsFor(cols)
  cw = w.float / cols.float
  ch = cw / CellAspect
  fs = cw / 0.602
  resample()
  P.pResizeCanvas(w, int(round(ch * rows.float)))
  if not base.isNil: base.pRemove()
  base = P.pCreateGraphics(w, int(round(ch * rows.float)))
  base.pClear()
  base.pFont(fs)
  base.pNoStroke()
  for i in 0 ..< cx.len:
    base.pFill(ck[i])
    base.pText(cg[i], cx[i].float * cw, cy[i].float * ch)
  box.setAttribute(cstring"data-pose", cstring(Poses[poseIdx].id))
  box.setAttribute(cstring"data-theme-of", cstring(themeName))
  box.setAttribute(cstring"data-cols", cstring($cols))
  box.setAttribute(cstring"data-rows", cstring($rows))
  probe = true

proc put(i: int, col: int, g: cstring, dx = 0.0, dy = 0.0) =
  ## rub the cell out and write it again
  P.pClearRect(cx[i].float * cw, cy[i].float * ch, cw, ch)
  P.pFill(col)
  P.pText(g, cx[i].float * cw + dx, cy[i].float * ch + dy)

proc overlay(t: float) =
  nGold = 0
  nRing = 0
  let w = P.pWidth()
  let h = P.pHeight()

  # the rainbow
  let k = t * 0.07
  let u0 = (k - floor(k / 1.5) * 1.5) - 0.25
  let bw = 0.07
  for i in 0 ..< cx.len:
    let d = cu[i] - u0
    if d > -bw and d < bw:
      put(i, hsv(((d + bw) / (2.0 * bw)) * 300.0, 0.7, 0.88), cg[i])

  # the pointer: push away, and turn gold
  let mx = P.pMouseX()
  let my = P.pMouseY()
  if mx > 0 and my > 0 and mx < w and my < h:
    let r = w * 0.07
    let px = mx / cw
    let py = my / ch
    let rx = r / cw
    let ry = r / ch
    P.pClearCircle(mx, my, r * 1.05)
    P.pFill(palette.gold)
    for i in 0 ..< cx.len:
      if abs(cx[i].float - px) > rx or abs(cy[i].float - py) > ry: continue
      let dx = (cx[i].float + 0.5) * cw - mx
      let dy = (cy[i].float + 0.5) * ch - my
      let d = sqrt(dx * dx + dy * dy)
      if d > r: continue
      let f = 1.0 - d / r
      let push = f * f * r * 0.5
      inc nGold
      P.pText(cg[i], cx[i].float * cw + dx / (d + 1.0) * push, cy[i].float * ch + dy / (d + 1.0) * push)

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
        put(i, if d < band / 3.0: palette.gold else: palette.ink, Scramble[(cx[i] * 7 + cy[i] * 13 + int(floor(t * 18.0))) mod Scramble.len])

  # the stars: a few cells flash and fade
  if cx.len > 0 and P.pFrames() mod 3 == 0 and stars.len < 24:
    stars.add Star(i: int(floor(rnd() * cx.len.float)), t0: t, life: 0.7 + rnd() * 0.8)
  var left: seq[Star]
  for s in stars:
    if t - s.t0 < s.life: left.add s
  stars = left
  for s in stars:
    put(s.i, palette.gold, if 1.0 - (t - s.t0) / s.life > 0.5: cstring"*" else: cstring"+")

proc draw() =
  box.setAttribute(cstring"data-frame", cstring($P.pFrames()))
  if dirty: layout()
  P.pClear()
  P.pFont(fs)
  P.pNoStroke()
  P.pImage(base, 0.0, 0.0, P.pWidth(), P.pHeight())
  if not calm:
    overlay(P.pMillis() / 1000.0)
    box.setAttribute(cstring"data-gold", cstring($nGold))
    box.setAttribute(cstring"data-ring", cstring($nRing))
  if probe:
    probe = false
    box.setAttribute(cstring"data-ink", cstring($P.pInk()))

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

proc pageTheme(): string =
  ## the theme the page is in (themes.nim, the buttons: site/theme.nim)
  let t = $document.documentElement.getAttribute(cstring"data-theme")
  if isTheme(t): t else: "dawn"

proc takeTheme() =
  themeName = pageTheme()
  poseIdx = max(0, poseIndex(poseForTheme(themeName)))
  palette = paletteOf(themeName)
  slotCol = slotColours(themeName)

proc themeChanged(e: Event) =
  ## a theme button: the pose and the colours of the new theme
  takeTheme()
  dirty = true
  if calm: P.pRedraw()

proc visibleChanged(v: bool) =
  awake = v
  if calm: return
  if v: P.pLoop() else: P.pNoLoop()

proc main() =
  box = document.getElementById(cstring"portrait")
  if box.isNil or not hasP5(): return
  grids = initTable[string, Grid]()
  takeTheme()
  calm = prefersCalm()
  awake = true
  discard newP5(sketch, box)
  box.addClass(cstring"is-live")
  document.addEventListener(cstring"iris-theme", themeChanged)
  if hasObserver(): observeVisible(visibleChanged, box)

main()
