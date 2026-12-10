## The eight light themes of Iris and the pose of the goddess in each: the table the website's
## stylesheet, its theme switcher, its portrait and the preview tool all read (the app's twin is
## the table in linux/src/iris_art_grid.odin). No dark theme exists: the white-to-colour gradient
## of a theme is its only background. Nothing here draws; it works with the C and JS backends.
import std/[math, strutils]

const
  SlotBody* = 6
  Slots* = 13                  ## the colour slots of a cell: six of the body, then the rainbow's seven bands

type
  Theme* = object
    name*, pose*: string
    hue*, sat*: float          ## the body's tint: its hue (degrees) and how much colour it has
  Palette* = object
    ## the colours of a page, 0xRRGGBB
    wash*, paper2*, ink*, ink2*, ink3*, accent*, accent2*, gold*, edge*: int

const Themes* = [
  Theme(name: "dawn", pose: "standing", hue: 350.0, sat: 0.55),     # rose
  Theme(name: "mist", pose: "flying", hue: 215.0, sat: 0.55),       # blue
  Theme(name: "mint", pose: "kneeling", hue: 150.0, sat: 0.55),     # green, a pitcher (hydria)
  Theme(name: "citrus", pose: "running", hue: 48.0, sat: 0.70),     # yellow
  Theme(name: "lilac", pose: "seated", hue: 270.0, sat: 0.45),      # violet
  Theme(name: "sand", pose: "reaching", hue: 34.0, sat: 0.30),      # warm grey
  Theme(name: "sky", pose: "arc", hue: 190.0, sat: 0.60),           # cyan, a rainbow she spans
  Theme(name: "peach", pose: "resting", hue: 20.0, sat: 0.60)]      # orange

proc themeIndex*(name: string): int =
  ## the theme's place in the table (the first, dawn, for a name that is not one)
  for i in 0 ..< Themes.len:
    if Themes[i].name == name: return i
  0

proc isTheme*(name: string): bool =
  for t in Themes:
    if t.name == name: return true
  false

proc poseForTheme*(name: string): string =
  ## the pose of a theme ("standing" for a name that is not one)
  for t in Themes:
    if t.name == name: return t.pose
  "standing"

proc hsv*(h, s, v: float): int =
  ## h in degrees, s and v in 0..1, as 0xRRGGBB
  let hh = h - 360.0 * floor(h / 360.0)
  let c = v * s
  let x = c * (1.0 - abs((hh / 60.0) - 2.0 * floor(hh / 120.0) - 1.0))
  let m = v - c
  var r, g, b: float
  case int(hh / 60.0)
  of 0: (r, g, b) = (c, x, 0.0)
  of 1: (r, g, b) = (x, c, 0.0)
  of 2: (r, g, b) = (0.0, c, x)
  of 3: (r, g, b) = (0.0, x, c)
  of 4: (r, g, b) = (x, 0.0, c)
  else: (r, g, b) = (c, 0.0, x)
  (int(round((r + m) * 255.0)) shl 16) or (int(round((g + m) * 255.0)) shl 8) or int(round((b + m) * 255.0))

proc slotColours*(themeName: string): array[Slots, int] =
  ## what each slot is drawn in, 0xRRGGBB: the body in shades of the theme's hue (ink, robe, skin,
  ## wing, flower, prop), then the rainbow a gradient from the hue through its neighbours
  let t = Themes[themeIndex(themeName)]
  let (h, s) = (t.hue, t.sat)
  result[0] = hsv(h, s, 0.30)
  result[1] = hsv(h + 6.0, s * 0.9, 0.42)
  result[2] = hsv(h, s * 0.65, 0.62)
  result[3] = hsv(h - 8.0, s * 0.55, 0.70)
  result[4] = hsv(h + 22.0, s * 0.95, 0.52)
  result[5] = hsv(h, s * 0.5, 0.50)
  for i in 0 ..< 7: result[SlotBody + i] = hsv(h + (float(i) - 3.0) * 15.0, 0.72, 0.88)

proc paletteOf*(themeName: string): Palette =
  ## the page's colours for a theme: ink dark enough to read on white, a wash (the gradient's
  ## far end) that is a pale tint of the hue
  let t = Themes[themeIndex(themeName)]
  let (h, s) = (t.hue, t.sat)
  result.wash = hsv(h, 0.05 + 0.20 * s, 1.0)
  result.paper2 = hsv(h, 0.03 + 0.07 * s, 0.985)
  result.ink = hsv(h, 0.30 + 0.35 * s, 0.20)
  result.ink2 = hsv(h, 0.20 + 0.25 * s, 0.34)
  result.ink3 = hsv(h, 0.15 + 0.2 * s, 0.46)
  result.accent = hsv(h, 0.45 + 0.5 * s, 0.50)
  result.accent2 = hsv(h, 0.45 + 0.5 * s, 0.64)
  result.gold = hsv(h + 28.0, 0.50 + 0.3 * s, 0.50)
  result.edge = hsv(h, 0.05 + 0.20 * s, 0.84)

proc hex6*(c: int): string =
  "#" & toHex(c, 6)
