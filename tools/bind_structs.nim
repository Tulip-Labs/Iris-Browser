## Odin structs and enum values for a C API made of structs of function
## pointers (CEF's C API), from clang's reading of the headers.
##
##   bind_structs OUT.odin NAMES.txt --headers '...' --cflags '...' [--package iris]
##
## NAMES.txt lists, one per line (# for comments):
##   struct cef_browser_t      a struct, every field in C's order; a function
##                             pointer becomes a typed `proc "c"`, its
##                             parameter names read from the header's text
##   enum cef_paint_element_type_t   the enum's values, as constants
## Pointers to structs listed here are typed (^cef_frame_t); pointers to any
## other struct become rawptr. Each struct is marked `/// struct _name` so
## tools/abi_check.nim holds its size and offsets to C's. The output is committed.
import std/[json, os, sequtils, sets, strutils, tables]
import cparse

const Ints = {"char": "u8", "signed char": "i8", "unsigned char": "u8", "_Bool": "b8",
  "short": "i16", "unsigned short": "u16", "int": "i32", "unsigned int": "u32",
  "long": "int", "unsigned long": "uint", "long long": "i64", "unsigned long long": "u64",
  "float": "f32", "double": "f64",
  "int8_t": "i8", "uint8_t": "u8", "int16_t": "i16", "uint16_t": "u16", "char16_t": "u16",
  "int32_t": "i32", "uint32_t": "u32", "int64_t": "i64", "uint64_t": "u64", "size_t": "uint"}.toTable
# CEF's own typedefs kept by name (declared in the output)
const Keep = {"cef_string_t": "cef_string_utf16_t", "cef_char_t": "u16"}.toTable
const Keywords = ["proc", "map", "context", "struct", "union", "enum", "in", "not_in", "where",
  "when", "defer", "using", "package", "import", "foreign", "return", "for", "if", "else", "switch",
  "case", "cast", "matrix", "distinct", "dynamic", "transmute", "auto_cast", "or_else",
  "or_return", "bit_set", "bit_field", "fallthrough", "break", "continue", "do"]

type
  Unlisted = object of CatchableError
  Gen = object
    typedefs: Table[string, string]
    enums, wanted: HashSet[string]

proc structName(g: Gen, t: string): string =
  ## "struct _cef_x_t" or "cef_x_t" -> "cef_x_t" when it is one of ours, else ""
  var n = t
  if t.startsWith("struct _") and t.len > 8 and t[8 .. ^1].allIt(isIdent(it)): n = t[8 .. ^1]
  if n in g.wanted: n else: ""

proc allDigits(s: string): bool = s.len > 0 and s.allIt(it in {'0'..'9'})

proc odin(g: Gen, qt: string, depth = 0): string =
  ## "" is void
  let t = clean(qt)
  if t in Keep: return if t == "cef_string_t": "cef_string_t" else: Keep[t]
  if t in Ints: return Ints[t]
  if t == "void": return ""
  if "(*)" in t: return "rawptr"  # a callback inside a callback's parameters
  if t.endsWith("]"):
    let lb = t.rfind('[')
    if lb >= 0 and allDigits(t[lb + 1 ..< t.len - 1]):
      return "[" & t[lb + 1 ..< t.len - 1] & "]" & g.odin(t[0 ..< lb], depth + 1)
  if t.endsWith("*"):
    let base = clean(t[0 ..< t.len - 1])
    if base == "char": return "cstring"
    if base == "void": return "rawptr"
    var inner: string
    try:
      inner = g.odin(base, depth + 1)
    except Unlisted:
      return "rawptr"  # a struct Iris does not use: opaque
    if inner.len == 0 or (inner == "rawptr" and not base.endsWith("*")): return "rawptr"
    return "^" & inner
  let n = g.structName(t)
  if n.len > 0: return n
  if t.startsWith("enum ") or t in g.enums: return "i32"
  if t in g.typedefs and depth < 20:
    let r = g.odin(g.typedefs[t], depth + 1)
    if r.len > 0: return r
  if t.startsWith("struct "): raise newException(Unlisted, t)
  quit("no Odin type for C '" & qt & "'", 1)

proc stripLineComments(s: string): string =
  for l in s.split('\n'):
    let i = l.find("//")
    result.add(if i >= 0: l[0 ..< i] else: l)
    result.add '\n'
  result.setLen result.len - 1

proc idents(s: string): seq[string] =
  var i = 0
  while i < s.len:
    if isIdent(s[i]):
      var j = i
      while j < s.len and isIdent(s[j]): inc j
      result.add s[i ..< j]
      i = j
    else: inc i

proc structBody(text, s: string): string =
  ## what lies between "typedef struct _S {" and "\n} S;"
  let head = "typedef struct _" & s & " {"
  let a = text.find(head)
  if a < 0: return ""
  let b = text.find("\n} " & s & ";", a + head.len)
  if b < 0: return ""
  text[a + head.len ..< b]

proc skipWs(s: string, i: int): int =
  result = i
  while result < s.len and s[result] in Whitespace: inc result

proc callbackParams(body, name: string): (bool, string) =
  ## the text inside (...) of "( CEF_CALLBACK * name ) ( ... ) ;"
  var start = 0
  while true:
    let c = body.find("CEF_CALLBACK", start)
    if c < 0: return (false, "")
    start = c + 1
    # a "(" before, ws allowed
    var k = c - 1
    while k >= 0 and body[k] in Whitespace: dec k
    if k < 0 or body[k] != '(': continue
    var i = skipWs(body, c + 12)
    if i >= body.len or body[i] != '*': continue
    i = skipWs(body, i + 1)
    if not body.continuesWith(name, i): continue
    i = skipWs(body, i + name.len)
    if i >= body.len or body[i] != ')': continue
    i = skipWs(body, i + 1)
    if i >= body.len or body[i] != '(': continue
    let p0 = i + 1
    # the first ")" that is followed by optional ws and ";"
    var e = p0
    while e < body.len:
      if body[e] == ')':
        let n = skipWs(body, e + 1)
        if n < body.len and body[n] == ';': return (true, body[p0 ..< e])
      inc e

proc main() =
  let a = parseArgs(["headers", "cflags", "package"])
  if a.pos.len != 2 or "headers" notin a.opts:
    quit("usage: bind_structs OUT.odin NAMES.txt --headers '...' --cflags '...' [--package P]", 2)
  let (outFile, namesFile) = (a.pos[0], a.pos[1])
  let cflags = a.opts.getOrDefault("cflags")
  var structs, enums: seq[string]
  for l in lines(namesFile):
    let w = l.split('#')[0].splitWhitespace
    if w.len == 2:
      if w[0] == "struct": structs.add w[1] else: enums.add w[1]
  let ast = astOf(a.opts["headers"].splitWhitespace, true, cflags.splitWhitespace)
  var typedefs: Table[string, string]
  var enumNames: HashSet[string]
  var records, declsById: Table[string, JsonNode]
  var declIdByName: Table[string, string]
  for n in inner(ast):
    let k = n.str("kind")
    if k == "TypedefDecl":
      let name = n["name"].getStr
      typedefs[name] = qualType(n)
      let inn = inner(n)
      var innerJson = newJArray()
      for x in inn: innerJson.add x
      if "\"kind\":\"EnumType\"" in $innerJson or typedefs[name].startsWith("enum "):
        enumNames.incl name
        if inn.len > 0:
          var decl = if inn[0].hasKey("ownedTagDecl"): inn[0]["ownedTagDecl"] else: newJNull()
          if decl.kind != JObject and inn[0].hasKey("decl"): decl = inn[0]["decl"]
          if decl.kind == JObject and decl.hasKey("id") and name notin declIdByName:
            declIdByName[name] = decl["id"].getStr
    elif k == "RecordDecl" and n.hasKey("completeDefinition") and n["completeDefinition"].getBool and n.str("name").len > 0:
      records[n["name"].getStr] = n
    elif k == "EnumDecl":
      declsById[n.str("id")] = n
  # header text, for parameter names
  var text = ""
  for f in cflags.splitWhitespace:
    if f.startsWith("-I") and f.len > 2:
      let root = f[2 .. ^1] / "include"
      if dirExists(root):
        for p in walkDirRec(root):
          if p.endsWith(".h"): text.add readFile(p) & "\n"
  var g = Gen(typedefs: typedefs, enums: enumNames, wanted: structs.toHashSet)
  var o = @["// Generated by tools/bind_structs.nim from the C headers (" & extractFilename(namesFile) & ").",
            "// Do not edit: list a struct or enum there and run: nim r linux/build.nim bind",
            "package " & a.opts.getOrDefault("package", "iris"), "", "cef_string_t :: cef_string_utf16_t", ""]
  for s in structs:
    if ("_" & s) notin records: quit("struct _" & s & " is not in the headers", 1)
    let r = records["_" & s]
    let body = structBody(text, s)
    o.add "/// struct _" & s
    o.add s & " :: struct {"
    for f in inner(r):
      if f.str("kind") != "FieldDecl": continue
      let name = f["name"].getStr
      let qt = qualType(f)
      let on = if name in Keywords: name & "_" else: name
      let cq = clean(qt)
      let mark = cq.find("(*)(")
      if mark >= 0 and cq.endsWith(")"):
        let ret = g.odin(cq[0 ..< mark])
        var ps: seq[string]
        for p in splitTop(cq[mark + 4 ..< cq.len - 1]):
          if p != "void": ps.add p
        var names: seq[string]
        let (found, plist) = callbackParams(body, name)
        if found:
          for x in splitTop(stripLineComments(plist)):
            if x.len > 0: names.add idents(x)[^1]
        if names.len != ps.len:
          names = @[]
          for i in 0 ..< ps.len: names.add "p" & $i
        var params: seq[string]
        for i, p in ps:
          let n = names[i]
          params.add (if n in Keywords: n & "_" else: n) & ": " & g.odin(p)
        o.add "\t" & on & ": proc \"c\" (" & params.join(", ") & ")" & (if ret.len > 0: " -> " & ret & "," else: ",")
      else:
        o.add "\t" & on & ": " & g.odin(qt) & ","
    o.add "}"
    o.add ""
  for e in enums:
    var decl: JsonNode = nil
    if e in declIdByName and declIdByName[e] in declsById: decl = declsById[declIdByName[e]]
    elif e in declsById: decl = declsById[e]
    if decl == nil: quit("enum " & e & " is not in the headers", 1)
    o.add "// " & e
    var val = -1
    for c in inner(decl):
      if c.str("kind") != "EnumConstantDecl": continue
      var have = false
      var v = 0
      for x in inner(c):
        if x.str("kind") == "ConstantExpr" and x.hasKey("value"):
          have = true
          v = parseInt(x["value"].getStr)
      val = if have: v else: val + 1
      o.add c["name"].getStr & " :: " & $val
    o.add ""
  writeFile(outFile, o.join("\n").strip(leading = false, chars = {'\n', ' ', '\t', '\r'}) & "\n")
  echo outFile, ": ", structs.len, " structs, ", enums.len, " enums"

main()
