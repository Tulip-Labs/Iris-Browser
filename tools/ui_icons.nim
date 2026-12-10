## Checks Iris's SVG icons (assets/ui-icons, which is linux/resources/ui-icons): every
## file is valid, small, and uses only the SVG that linux/src/svg.odin and raster.odin draw.
##
##   nim r tools/ui_icons.nim [DIR]    (default: assets/ui-icons, from the repository root)
##
## The allowed subset: one <svg> with xmlns, viewBox="0 0 24 24" and the paint on it;
## inside it only <path>, <circle> and <rect>; paths of M L H V C S Q T A Z (and their
## lower case) with numbers; no transform, style, class, href, id-only tricks, text, image,
## gradient, filter, mask, clip-path, group or script; ASCII only; under 1200 bytes.
import std/[os, strutils, sets, algorithm]

const
  MaxBytes = 1200
  Elements = ["svg", "path", "circle", "rect"].toHashSet
  Forbidden = ["transform", "style", "class", "href", "xlink", "<g", "<text", "<image", "<script",
               "<defs", "<use", "gradient", "filter", "mask", "clip", "opacity", "<style", "javascript"]
  PathChars = {'M', 'm', 'L', 'l', 'H', 'h', 'V', 'v', 'C', 'c', 'S', 's', 'Q', 'q', 'T', 't', 'A', 'a', 'Z', 'z',
               '0' .. '9', ' ', ',', '.', '-', 'e', 'E', '+', '\n'}

proc attr(tag, name: string): string =
  var rest = tag
  while true:
    let i = rest.find(name & "=\"")
    if i < 0: return ""
    if i == 0 or rest[i - 1] in {' ', '\n', '\t'}:
      let v = rest[i + name.len + 2 .. ^1]
      let e = v.find('"')
      return if e < 0: "" else: v[0 ..< e]
    rest = rest[i + name.len .. ^1]

proc check(path: string): seq[string] =
  let name = path.extractFilename
  let src = readFile(path)
  if src.len > MaxBytes: result.add name & ": " & $src.len & " bytes (more than " & $MaxBytes & ")"
  for ch in src:
    if ord(ch) > 127: result.add name & ": a letter outside ASCII"; break
  if "\xE2\x80\x94" in src: result.add name & ": an em-dash"
  let low = src.toLowerAscii
  for f in Forbidden:
    if f in low: result.add name & ": uses " & f & ", which Iris's rasterizer does not draw"
  if not src.strip.startsWith("<svg"): result.add name & ": does not start with <svg"
  if not src.strip.endsWith("</svg>"): result.add name & ": does not end with </svg>"
  var rest = src
  var shapes = 0
  var first = true
  while true:
    let i = rest.find('<')
    if i < 0: break
    rest = rest[i + 1 .. ^1]
    let e = rest.find('>')
    if e < 0:
      result.add name & ": a tag is never closed"
      break
    let tag = rest[0 ..< e]
    rest = rest[e + 1 .. ^1]
    if tag.startsWith("/"): continue
    let nameEnd = tag.find({' ', '\n', '\t', '/'})
    let el = if nameEnd < 0: tag else: tag[0 ..< nameEnd]
    if el notin Elements:
      result.add name & ": <" & el & "> is not an element Iris draws"
      continue
    if first:
      first = false
      if el != "svg": result.add name & ": the first element is not <svg>"
      if attr(tag, "viewBox") != "0 0 24 24": result.add name & ": viewBox is not \"0 0 24 24\""
      if attr(tag, "xmlns") != "http://www.w3.org/2000/svg": result.add name & ": no xmlns"
      continue
    inc shapes
    case el
    of "path":
      let d = attr(tag, "d")
      if d.len == 0: result.add name & ": a path with no d"
      for ch in d:
        if ch notin PathChars:
          result.add name & ": path data has '" & $ch & "'"
          break
      if d.len > 0 and d[0] notin {'M', 'm'}: result.add name & ": a path does not start with a move"
    of "circle":
      for a in ["cx", "cy", "r"]:
        if attr(tag, a).len == 0: result.add name & ": a circle with no " & a
    of "rect":
      for a in ["x", "y", "width", "height"]:
        if attr(tag, a).len == 0: result.add name & ": a rect with no " & a
    else: discard
  if shapes == 0: result.add name & ": draws nothing"

when isMainModule:
  let dir = if paramCount() >= 1: paramStr(1) else: "assets/ui-icons"
  var files: seq[string]
  for f in walkFiles(dir / "*.svg"): files.add f
  files.sort
  var bad: seq[string]
  for f in files: bad.add check(f)
  # only .svg files live here (no PNGs, no bitmaps)
  for f in walkFiles(dir / "*"):
    if f.splitFile.ext.toLowerAscii notin [".svg"]: bad.add f.extractFilename & ": is not an SVG (no bitmap icons)"
  echo "ui icons: ", files.len, " files in ", dir
  if files.len < 60: bad.add "fewer than 60 icons: the set is not whole"
  if bad.len > 0:
    for m in bad: echo "ui icons: ", m
    quit(1)
  echo "ui icons: all valid, small, and in the subset Iris draws"
