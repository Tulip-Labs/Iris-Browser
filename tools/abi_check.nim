## The hand-written C bindings against the real headers.
##
##   abi_check --headers 'a.h b.h' --cflags '...' [--import NAME=DIR]... FILE.odin...
##
## For every procedure in a `foreign` block of the given Odin files: the C
## function of that name must exist in the headers, take as many parameters,
## and each parameter and the result must have the same machine type (an
## integer of the same width, a pointer, a float of the same width), which is
## what matters for the calling convention. clang reads the headers (its AST
## as JSON), so the C side is the compiler's own view, not a guess.
##
## For every Odin struct marked `/// struct NAME` or `/// typedef NAME`: its
## size and each field's offset must equal C's sizeof and offsetof. A C
## program and an Odin program print them; the two must agree.
##
## Exit status 1 and a list of differences when anything disagrees.
import std/[algorithm, json, os, osproc, sets, strutils, tables]
import cparse, odinsrc

const Prim = {
  "i8": "i1", "u8": "u1", "b8": "u1", "bool": "u1", "i16": "i2", "u16": "u2",
  "i32": "i4", "u32": "u4", "b32": "i4", "rune": "i4", "c.int": "i4", "c.uint": "u4",
  "i64": "i8", "u64": "u8", "int": "i8", "uint": "u8", "uintptr": "u8", "c.long": "i8",
  "c.ulong": "u8", "c.size_t": "u8", "c.ssize_t": "i8",
  "f32": "f4", "f64": "f8", "c.float": "f4", "c.double": "f8"}.toTable

# types from Odin's vendor packages the bindings use
const Extern = {
  "egl.Display": "ptr", "egl.Surface": "ptr", "egl.Config": "ptr", "egl.Context": "ptr",
  "egl.Image": "ptr", "egl.Boolean": "i4", "egl.Platform": "i4", "gl.GLenum": "i4", "u32": "i4",
  "linux.Fd": "i4", "posix.pid_t": "i4"}.toTable

proc kind(o: Odin, t0: string, hasType: bool): string =
  ## the machine type of an Odin type: i4, u8, f8, ptr, "struct", or ?name
  if not hasType: return "void"
  var t = t0.strip
  var seen = 0
  while true:
    if t.startsWith("^") or t.startsWith("[^]") or t in ["rawptr", "cstring"] or
       t.startsWith("proc") or t.startsWith("#type"): return "ptr"
    if '.' in t and t notin Prim:
      let dot = t.find('.')
      let pkg = t[0 ..< dot]
      let nm = t[dot + 1 .. ^1]
      if t in o.aliases:
        t = o.aliases[t]
        continue
      t = o.aliases.getOrDefault(nm, nm)  # e.g. wl.Fixed -> i32 via alias
      if t == nm and nm in o.structs: return "struct"
      if t == nm: return Extern.getOrDefault(pkg & "." & nm, "?" & pkg & "." & nm)
      continue
    if t in Prim:
      let k = Prim[t]
      return if k[0] in {'i', 'u'}: "i" & k[1 .. ^1] else: k
    if t in o.structs: return "struct"
    if t in o.aliases and seen < 20:
      t = o.aliases[t]
      inc seen
      continue
    if t in Extern: return Extern[t]
    return "?" & t

# ---------------------------------------------------------------- C side

const CInt = {"char": "i1", "signed char": "i1", "unsigned char": "i1", "_Bool": "i1", "bool": "i1",
  "short": "i2", "unsigned short": "i2", "int": "i4", "unsigned int": "i4", "long": "i8",
  "unsigned long": "i8", "long long": "i8", "unsigned long long": "i8",
  "float": "f4", "double": "f8", "void": "void"}.toTable

var typedefs: Table[string, string]

proc cKind(qt: string, depth = 0): string =
  let t = clean(qt)
  if t in typedefs and depth < 20: return cKind(typedefs[t], depth + 1)
  if '*' in t or '(' in t or t.endsWith("]"): return "ptr"
  if t.startsWith("enum "): return "e4"
  if t.startsWith("struct ") or t.startsWith("union "): return "struct"
  CInt.getOrDefault(t, "?" & t)

type CFunc = object
  ret: string
  params: seq[string]
  variadic: bool

proc cFunctions(headers, cflags: seq[string], wanted: HashSet[string]): Table[string, CFunc] =
  let ast = astOf(headers, false, cflags)
  for n in inner(ast):
    if n.str("kind") == "TypedefDecl":
      # typedef enum {...} Name: GLib's flags and enums
      var innerJson = newJArray()
      for x in inner(n): innerJson.add x
      if "\"kind\":\"EnumType\"" in $innerJson:
        typedefs[n["name"].getStr] = "enum " & n["name"].getStr
        continue
      typedefs[n["name"].getStr] = qualType(n)
  for n in inner(ast):
    if n.str("kind") == "FunctionDecl" and n.str("name") in wanted:
      let t = qualType(n)
      var f = CFunc(ret: t.split('(', 1)[0].strip)
      for p in inner(n):
        if p.str("kind") == "ParmVarDecl": f.params.add qualType(p)
      f.variadic = n.hasKey("variadic") and n["variadic"].getBool
      result[n["name"].getStr] = f

proc run(cmd: string): string =
  let (o, code) = execCmdEx(cmd)
  if code != 0: quit(cmd.split(' ')[0 .. 2].join(" ") & "... failed:\n" & o[max(0, o.len - 3000) .. ^1], 1)
  o

proc main() =
  var headers, cflags: seq[string]
  var imports, files: seq[string]
  let a = commandLineParams()
  var i = 0
  while i < a.len:
    case a[i]
    of "--headers": headers = a[i + 1].splitWhitespace; i += 2
    of "--cflags": cflags = a[i + 1].splitWhitespace; i += 2
    of "--import": imports.add a[i + 1]; i += 2
    else:
      if a[i].startsWith("--"): quit("unknown option " & a[i], 2)
      files.add a[i]
      inc i
  if headers.len == 0 or files.len == 0:
    quit("usage: abi_check --headers '...' --cflags '...' [--import NAME=DIR]... FILE.odin...", 2)
  var o = Odin()
  for f in files: o.readFile f
  var problems: seq[string]

  # functions
  var wanted: HashSet[string]
  for p in o.procs: wanted.incl p.cname
  let cf = cFunctions(headers, cflags, wanted)
  for p in o.procs:
    let where = extractFilename(p.file)
    if p.cname notin cf:
      problems.add where & ": " & p.cname & " is not in the headers"
      continue
    let c = cf[p.cname]
    if c.variadic: problems.add where & ": " & p.cname & " takes C varargs (call another form)"
    if c.params.len != p.params.len:
      problems.add where & ": " & p.cname & " takes " & $c.params.len & " parameters in C, " & $p.params.len & " in Odin"
      continue
    for k in 0 ..< c.params.len:
      let ck = cKind(c.params[k])
      let ok = o.kind(p.params[k], true)
      if ck != ok and not (ck == "e4" and ok in ["i4", "u4"]):
        problems.add where & ": " & p.cname & " parameter " & $(k + 1) & ": C " & c.params[k] & " (" & ck & ") vs Odin " & p.params[k] & " (" & ok & ")"
    let ck = cKind(c.ret)
    let ok = o.kind(p.ret, p.ret.len > 0)
    if ck != ok and not (ck == "e4" and ok in ["i4", "u4"]):
      problems.add where & ": " & p.cname & " returns C " & c.ret & " (" & ck & ") vs Odin " & p.ret & " (" & ok & ")"

  # structs: sizes and offsets from C and from Odin
  if o.structs.len > 0 or o.consts.len > 0:
    let d = getTempDir() / ("iris-abi-" & $getCurrentProcessId())
    createDir d / "o"
    defer: removeDir d
    var c = @["#include <stdio.h>", "#include <stddef.h>"]
    for h in headers: c.add "#include <" & h & ">"
    c.add "int main(void){"
    var od = @["package abi_structs", "import \"core:fmt\""]
    var pkgs: Table[string, string]   # real dir -> package name
    var cols: seq[string]
    for k, imp in imports:
      let eq = imp.find('=')
      let name = imp[0 ..< eq]
      let dir = imp[eq + 1 .. ^1].strip(leading = false, chars = {'/'})
      od.add "import " & name & " \"chk" & $k & ":" & extractFilename(dir) & "\""
      pkgs[absolutePath(imp[eq + 1 .. ^1]).normalizedPath] = name
      cols.add "-collection:chk" & $k & "=" & parentDir(dir)
    od.add "main :: proc() {"
    var onames: seq[string]
    for k in o.structs.keys: onames.add k
    onames.sort
    for oname in onames:
      let s = o.structs[oname]
      if s.dir notin pkgs:
        problems.add "struct " & oname & ": its package (" & s.dir & ") is not given with --import"
        continue
      let pkg = pkgs[s.dir]
      c.add "printf(\"" & oname & " size %zu\\n\", sizeof(" & s.cname & "));"
      od.add "fmt.printfln(\"" & oname & " size %d\", size_of(" & pkg & "." & oname & "))"
      for f in s.fields:
        c.add "printf(\"" & oname & "." & f & " %zu\\n\", offsetof(" & s.cname & ", " & f & "));"
        od.add "fmt.printfln(\"" & oname & "." & f & " %d\", offset_of(" & pkg & "." & oname & ", " & f & "))"
    for (name, cdir) in o.consts:
      if cdir notin pkgs: continue
      c.add "printf(\"" & name & " %lld\\n\", (long long)(" & name & "));"
      od.add "fmt.printfln(\"" & name & " %d\", i64(" & pkgs[cdir] & "." & name & "))"
    c.add "return 0;}"
    od.add "}"
    writeFile(d / "s.c", c.join("\n") & "\n")
    writeFile(d / "o" / "s.odin", od.join("\n") & "\n")
    var cc = "cc -o " & quoteShell(d / "sc") & " " & quoteShell(d / "s.c")
    for f in cflags: cc.add " " & quoteShell(f)
    discard run(cc)
    let cout = run(quoteShell(d / "sc")).splitLines
    var oc = "odin build " & quoteShell(d / "o") & " -out:" & quoteShell(d / "so") & " -o:none"
    for cl in cols: oc.add " " & quoteShell(cl)
    let (ob, code) = execCmdEx(oc & " 2>&1")
    var oout: seq[string]
    if code != 0:
      problems.add "the Odin packages do not compile:\n" & ob[max(0, ob.len - 1500) .. ^1]
    else:
      oout = run(quoteShell(d / "so")).splitLines
    for k in 0 ..< min(cout.len, oout.len):
      if cout[k] != oout[k]:
        problems.add "struct layout: C says '" & cout[k] & "', Odin says '" & oout[k] & "'"
    if oout.len > 0 and cout.len != oout.len: problems.add "struct layout: different numbers of lines"

  let nf = o.procs.len
  let ns = o.structs.len
  if problems.len > 0:
    echo "ABI check: ", problems.len, " problem(s) in ", nf, " functions and ", ns, " structs:"
    for p in problems: echo "  ", p
    quit(1)
  echo "ABI check: ", nf, " functions and ", ns, " structs match the C headers"

main()
