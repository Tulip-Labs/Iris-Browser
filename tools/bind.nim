## Odin foreign declarations for C functions, from clang's reading of the
## headers (its AST as JSON).
##
##   bind OUT.odin LIB NAMES.txt --headers '...' --cflags '...' [--package P] [--have 'A B']
##
## NAMES.txt lists the functions (one per line, # for comments). Struct
## pointers become ^Name of an opaque Odin struct (declared here unless the
## package already has it); C strings become cstring; integers keep their
## width; callbacks and anything else become rawptr. tools/abi_check.nim then checks
## the result against the headers independently. The output is committed.
import std/[algorithm, json, os, sequtils, sets, strutils, tables]
import cparse

const Ints = {"char": "u8", "signed char": "i8", "unsigned char": "u8", "_Bool": "bool",
  "short": "i16", "unsigned short": "u16", "int": "i32", "unsigned int": "u32",
  "long": "int", "unsigned long": "uint", "long long": "i64", "unsigned long long": "u64",
  "float": "f32", "double": "f64"}.toTable
# fixed-width names, mapped before their typedefs are followed
const Named = {"guint64": "u64", "gint64": "i64", "uint64_t": "u64", "int64_t": "i64",
  "guint32": "u32", "gint32": "i32", "uint32_t": "u32", "int32_t": "i32", "guint16": "u16",
  "gint16": "i16", "guint8": "u8", "gint8": "i8", "gsize": "uint", "gssize": "int",
  "size_t": "uint"}.toTable
# typedef names kept as they are (the package declares them)
const Keep = ["gboolean", "GType"]
const Predeclared = ["GObject", "GBytes", "GError", "GMainContext", "GPtrArray", "GAsyncResult",
  "GCancellable", "GVariant", "GObjectClass", "GTypeInfo", "GTypeQuery", "GValue"]
const Keywords = ["proc", "map", "context", "string", "type", "struct", "union", "enum", "in",
  "where", "when", "defer", "using", "package", "import", "foreign", "return", "for", "if", "else",
  "switch", "case", "cast", "matrix", "distinct", "dynamic", "transmute", "any", "rawptr", "typeid"]

proc looksLikeTypeName(n: string): bool =
  ## ^_?[A-Z]\w*$
  var i = 0
  if i < n.len and n[i] == '_': inc i
  if i >= n.len or n[i] notin {'A'..'Z'}: return false
  for c in n[i + 1 .. ^1]:
    if not isIdent(c): return false
  true

proc odinType(qt: string, typedefs: Table[string, string], opaques: var HashSet[string],
              depth = 0): string =
  let t = clean(qt)
  if t in Keep: return t
  if t in Named: return Named[t]
  if '(' in t: return "rawptr"  # a function pointer
  if t.endsWith("*"):
    let base = t[0 ..< t.len - 1].strip
    if base.endsWith("*"): return "rawptr"
    var b = base
    if b in ["char", "gchar"]: return "cstring"
    if b in ["void", "gpointer"]: return "rawptr"
    if b.startsWith("struct "): b = b[7 .. ^1]
    var name = b
    if name in typedefs:
      let under = collapse(dropWords(typedefs[name], ["const", "volatile"]))
      if under.startsWith("struct ") or under.startsWith("union "):
        opaques.incl name
        return "^" & name
      let ot = odinType(typedefs[name], typedefs, opaques, depth + 1)
      return if ot.startsWith("^") or ot in ["rawptr", "cstring"]: "rawptr" else: "^" & ot
    if looksLikeTypeName(name):
      name = name.strip(chars = {'_'}, trailing = false)
      opaques.incl name
      return "^" & name
    return "rawptr"
  if t.startsWith("enum "): return "i32"
  if t in Ints: return Ints[t]
  if t in typedefs and depth < 20:
    let under = typedefs[t]
    let u = under.strip
    if (if u.startsWith("enum "): u[5 .. ^1] else: u) == t: return "i32"  # a typedef'd enum names itself
    if u.startsWith("enum ") or "enum" in under: return "i32"
    return odinType(under, typedefs, opaques, depth + 1)
  if t == "void": return "void"
  quit("cannot map C type '" & qt & "'", 1)

proc main() =
  let a = parseArgs(["headers", "cflags", "package", "have"])
  if a.pos.len != 3 or "headers" notin a.opts:
    quit("usage: bind OUT.odin LIB NAMES.txt --headers '...' --cflags '...' [--package P] [--have '...']", 2)
  let (outFile, lib, namesFile) = (a.pos[0], a.pos[1], a.pos[2])
  var names: seq[string]
  for l in lines(namesFile):
    let n = l.split('#')[0].strip
    if n.len > 0: names.add n
  let ast = astOf(a.opts["headers"].splitWhitespace, false, a.opts.getOrDefault("cflags").splitWhitespace)
  var typedefs: Table[string, string]
  var funcs: Table[string, JsonNode]
  for n in inner(ast):
    let k = n.str("kind")
    if k == "TypedefDecl": typedefs[n["name"].getStr] = qualType(n)
    if k == "FunctionDecl" and n.str("name") in names: funcs[n["name"].getStr] = n
  let missing = names.filterIt(it notin funcs)
  if missing.len > 0: quit("not in the headers: " & missing.join(", "), 1)
  var opaques: HashSet[string]
  var lns: seq[string]
  for nm in names:
    let f = funcs[nm]
    let ftype = f["type"]["qualType"].getStr
    let ret = ftype.split('(', 1)[0].strip
    var ps: seq[string]
    var used: HashSet[string]
    var k = 0
    for p in inner(f):
      if p.str("kind") != "ParmVarDecl": continue
      var pn = p.str("name")
      if pn.len == 0: pn = "a" & $k
      if pn in Keywords or pn in used: pn.add "_"
      used.incl pn
      ps.add pn & ": " & odinType(p["type"]["qualType"].getStr, typedefs, opaques)
      inc k
    if f.hasKey("variadic") and f["variadic"].getBool:
      quit(nm & " takes C varargs: call another form", 1)
    let rt = odinType(ret, typedefs, opaques)
    let rets = if rt == "void": "" else: " -> " & rt
    lns.add "\t" & nm & " :: proc(" & ps.join(", ") & ")" & rets & " ---"
  var have = a.opts.getOrDefault("have").splitWhitespace.toHashSet
  for p in Predeclared: have.incl p
  var ident = ""
  for c in lib: ident.add(if isIdent(c): c.toLowerAscii else: '_')
  ident.add "_lib"
  var o = @["// Generated by tools/bind.nim from the C headers (" & extractFilename(namesFile) & "). Do not edit:",
            "// list a function there and run: nim r linux/build.nim bind",
            "package " & a.opts.getOrDefault("package", "iris"), "",
            "foreign import " & ident & " \"system:" & lib & "\"", ""]
  let want = toSeq(opaques - have).sorted
  for x in want: o.add x & " :: struct {}"
  o.add ""
  o.add "@(default_calling_convention = \"c\")"
  o.add "foreign " & ident & " {"
  o.add lns
  o.add "}"
  o.add ""
  writeFile(outFile, o.join("\n"))
  echo outFile, ": ", lns.len, " functions, ", want.len, " opaque types"

main()
