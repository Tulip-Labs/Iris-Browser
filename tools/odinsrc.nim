## Just enough of Odin's syntax to read the hand-written C bindings: type
## aliases, `/// struct NAME` marked structs, constants and `foreign` blocks.
## (Line and text scanners: the sources follow the style of this repository.)
import std/[os, strutils, tables]
import cparse

type
  Proc* = object
    cname*: string
    params*: seq[string]
    ret*: string       ## "" for none
    file*: string
  OStruct* = object
    cname*: string
    fields*: seq[string]
    dir*: string
  Odin* = object
    aliases*: Table[string, string]
    structs*: Table[string, OStruct]
    procs*: seq[Proc]
    consts*: seq[(string, string)]   ## name, package dir

proc stripComments*(s: string): string =
  for l in s.split('\n'):
    let i = l.find("//")
    result.add(if i >= 0: l[0 ..< i] else: l)
    result.add '\n'
  result.setLen result.len - 1

proc skipWs(s: string, i: int): int =
  result = i
  while result < s.len and s[result] in Whitespace: inc result

proc identAt(s: string, i: int): string =
  var j = i
  while j < s.len and isIdent(s[j]): inc j
  s[i ..< j]

proc word(s: string, i: int, w: string): bool =
  ## w at i as a whole word
  s.continuesWith(w, i) and (i + w.len >= s.len or not isIdent(s[i + w.len]))

proc declAt(line: string): (string, string) =
  ## "  Name :: rest" -> (Name, rest) after an optional "distinct", else ("", "")
  var i = skipWs(line, 0)
  let n = identAt(line, i)
  if n.len == 0: return
  i = skipWs(line, i + n.len)
  if not line.continuesWith("::", i): return
  i = skipWs(line, i + 2)
  if word(line, i, "distinct"): i = skipWs(line, i + 8)
  (n, line[i .. ^1].strip(leading = false))

proc params(text: string): seq[string] =
  ## the type of each parameter: `a, b: i32` gives two
  var parts: seq[string]
  var depth = 0
  var cur = ""
  for ch in text:
    if ch in {'(', '[', '{'}: inc depth
    elif ch in {')', ']', '}'}: dec depth
    if ch == ',' and depth == 0:
      parts.add cur
      cur = ""
    else: cur.add ch
  if cur.strip.len > 0: parts.add cur
  var pending = 0
  for p0 in parts:
    let p = p0.strip
    if p.len == 0: continue
    let c = p.find(':')
    if c >= 0:
      var t = p[c + 1 .. ^1].strip
      t = t.split('=')[0].strip
      for _ in 0 .. pending: result.add t
      pending = 0
    else: inc pending

proc afterProc(body: string, start: int): (bool, string, string, int) =
  ## the parameters, the result and the end of `proc "c" (...) -> R ---` whose
  ## "(" is at `start`; the first ")" after which the declaration ends
  var e = start + 1
  while e < body.len:
    if body[e] == ')':
      var k = skipWs(body, e + 1)
      if body.continuesWith("---", k): return (true, body[start + 1 ..< e], "", k + 3)
      if body.continuesWith("->", k):
        let d = body.find('-', k + 2)
        if d > k + 2 and body.continuesWith("---", d) and body[k + 2 ..< d].strip.len > 0:
          return (true, body[start + 1 ..< e], body[k + 2 ..< d].strip, d + 3)
    inc e
  (false, "", "", 0)

proc readFile*(o: var Odin, path: string) =
  let src = system.readFile(path)
  let plain = stripComments(src)
  let dir = absolutePath(path).parentDir.normalizedPath
  # aliases, enums, bit_sets, procedure types
  for l in plain.split('\n'):
    let (n, rest) = declAt(l)
    if n.len == 0 or rest.len == 0: continue
    var simple = true
    for c in rest:
      if not (isIdent(c) or c in {'.', '^', '[', ']'}): simple = false
    if simple and rest notin ["struct", "enum", "union", "proc"]: o.aliases[n] = rest
  for l in src.split('\n'):
    let (n, rest) = declAt(l)
    if n.len == 0: continue
    if word(rest, 0, "enum"):
      let b = identAt(rest, skipWs(rest, 4))
      if b.len > 0: o.aliases[n] = b
    elif rest.startsWith("bit_set["):
      let semi = rest.find(';')
      let rb = rest.find(']', semi + 1)
      if semi > 0 and rb > semi and rest.find(']') == rb:
        let b = rest[semi + 1 ..< rb].strip
        if b.len > 0 and b.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '_'}): o.aliases[n] = b
    elif word(rest, 0, "proc"): o.aliases[n] = "rawptr"
  # structs marked with the C name
  var pos = 0
  while true:
    let m = src.find("///", pos)
    if m < 0: break
    pos = m + 3
    var i = skipWs(src, m + 3)
    var kw = ""
    for w in ["struct", "typedef", "union"]:
      if word(src, i, w): kw = w
    if kw.len == 0: continue
    i = i + kw.len
    if i >= src.len or src[i] notin Whitespace: continue
    i = skipWs(src, i)
    var cname = identAt(src, i)
    if cname.len == 0: continue
    let eol = src.find('\n', i)
    if eol < 0: continue
    i = skipWs(src, eol)
    let oname = identAt(src, i)
    if oname.len == 0: continue
    i = skipWs(src, i + oname.len)
    if not src.continuesWith("::", i): continue
    i = skipWs(src, i + 2)
    if not word(src, i, "struct"): continue
    let ob = src.find('{', i + 6)
    if ob < 0: continue
    # the body ends at the first line that starts (after spaces) with }
    var e = ob + 1
    var closed = -1
    while e < src.len:
      let nl = src.find('\n', e)
      if nl < 0: break
      let k = skipWs(src, nl + 1)
      if k < src.len and src[k] == '}':
        closed = nl
        break
      e = nl + 1
    if closed < 0: continue
    let body = src[ob + 1 ..< closed]
    var fields: seq[string]
    for l0 in stripComments(body).split('\n'):
      let line = l0.strip.strip(leading = false, chars = {','})
      if line.len == 0 or ':' notin line or line.startsWith("using"): continue
      for nme in line[0 ..< line.find(':')].split(','):
        let n2 = nme.strip
        if n2.len > 0 and not n2.startsWith("_"): fields.add n2
    o.structs[oname] = OStruct(cname: (if kw == "typedef": cname else: kw & " " & cname), fields: fields, dir: dir)
    pos = closed
  # constants named as C names them (checked by value)
  for l in plain.split('\n'):
    if l.len == 0 or not isIdent(l[0]): continue
    let n = identAt(l, 0)
    var i = skipWs(l, n.len)
    if not l.continuesWith("::", i): continue
    i = skipWs(l, i + 2)
    let w = identAt(l, i)
    if w.len > 0 and l.continuesWith("(", i + w.len): i = skipWs(l, i + w.len + 1)
    if i >= l.len or l[i] notin {'-', '(', '0'..'9'}: continue
    for pre in ["G_", "DRM_", "XDG_", "WL_", "EGL_", "GL_", "XKB_", "SOUP_"]:
      if n.startsWith(pre) and n.len > pre.len and n[pre.len .. ^1].allCharsInSet({'A'..'Z', '0'..'9', '_'}):
        o.consts.add (n, dir)
  # foreign procedures
  pos = 0
  while true:
    let f = src.find("foreign", pos)
    if f < 0: break
    pos = f + 7
    if f > 0 and isIdent(src[f - 1]): continue
    var i = f + 7
    if i >= src.len or src[i] notin Whitespace: continue
    i = skipWs(src, i)
    let lib = identAt(src, i)
    if lib.len == 0: continue
    i = skipWs(src, i + lib.len)
    if i >= src.len or src[i] != '{': continue
    let close = src.find("\n}", i)
    if close < 0: continue
    let body = stripComments(src[i + 1 ..< close])
    pos = close
    var p = 0
    while true:
      let c = body.find("::", p)
      if c < 0: break
      p = c + 2
      var k = skipWs(body, c + 2)
      if not word(body, k, "proc"): continue
      k = skipWs(body, k + 4)
      if k < body.len and body[k] == '"':
        let q = body.find('"', k + 1)
        if q < 0: continue
        k = skipWs(body, q + 1)
      if k >= body.len or body[k] != '(': continue
      # the name before ::, and an optional @(link_name = "x") before it
      var b = c - 1
      while b >= 0 and body[b] in Whitespace: dec b
      var a = b
      while a >= 0 and isIdent(body[a]): dec a
      let name = body[a + 1 .. b]
      if name.len == 0: continue
      var link = ""
      var q = a
      while q >= 0 and body[q] in Whitespace: dec q
      if q >= 0 and body[q] == ')':
        let at = body.rfind("@(link_name", 0, q)
        if at >= 0:
          let s1 = body.find('"', at)
          let s2 = body.find('"', s1 + 1)
          if s1 > 0 and s2 > s1: link = body[s1 + 1 ..< s2]
      let (ok, ps, ret, _) = afterProc(body, k)
      if not ok: continue
      o.procs.add Proc(cname: if link.len > 0: link else: name, params: params(ps), ret: ret, file: path)
