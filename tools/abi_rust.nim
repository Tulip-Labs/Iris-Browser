## The Rust core's exported functions against the Odin bindings of them.
##
##   abi_rust CORE_SRC_DIR BINDINGS.odin [ENGINE_HEADER.h]
##
## With the engine's header (falkon/iris/iris_core.h), a function the engine
## calls and Odin does not is checked against that header instead.
##
## Every `extern "C" fn iris_*` of the Rust sources must be bound in the Odin
## file, and every binding must have its function: the same name, the same
## number of parameters, and for each parameter and the result the same
## machine type (an integer of the same width, a pointer, a float). There is
## no C header in between: Rust is the source of the interface.
import std/[algorithm, os, strutils, tables]
import odinsrc, cparse, miniregex

type RustFn = object
  name: string
  params: seq[string]   # machine types
  ret: string           # "void" or a machine type
  file: string

proc rustKind(t0: string): string =
  let t = t0.strip
  if t.startsWith("*") or t.startsWith("Option<&") or t.startsWith("&"): return "ptr"
  case t
  of "bool", "u8", "i8", "c_char": "i1"
  of "u16", "i16": "i2"
  of "u32", "i32", "c_int", "c_uint": "i4"
  of "u64", "i64", "usize", "isize", "c_long", "c_ulong": "i8"
  of "f32": "f4"
  of "f64": "f8"
  of "", "()": "void"
  else: "?" & t

proc odinKind(o: Odin, t0: string): string =
  var t = t0.strip
  var seen = 0
  const Prim = {"i8": "i1", "u8": "i1", "b8": "i1", "bool": "i1", "i16": "i2", "u16": "i2",
    "i32": "i4", "u32": "i4", "b32": "i4", "c.int": "i4", "c.uint": "i4", "i64": "i8", "u64": "i8",
    "int": "i8", "uint": "i8", "uintptr": "i8", "c.long": "i8", "c.ulong": "i8", "c.size_t": "i8",
    "f32": "f4", "f64": "f8"}.toTable
  while true:
    if t.len == 0: return "void"
    if t.startsWith("^") or t.startsWith("[^]") or t in ["rawptr", "cstring"] or t.startsWith("proc"): return "ptr"
    if t in Prim: return Prim[t]
    if t in o.aliases and seen < 20:
      t = o.aliases[t]
      inc seen
      continue
    return "?" & t

proc rustFns(dir: string): seq[RustFn] =
  let marker = "extern \"C\" fn iris_"
  var files: seq[string]
  for f in walkDirRec(dir):
    if f.endsWith(".rs"): files.add f
  files.sort
  for f in files:
    let s = readFile(f)
    var pos = 0
    while true:
      let i = s.find(marker, pos)
      if i < 0: break
      pos = i + marker.len
      let nameStart = i + "extern \"C\" fn ".len
      let open = s.find('(', nameStart)
      let name = s[nameStart ..< open].strip
      var depth = 0
      var close = open
      while close < s.len:
        if s[close] in {'(', '<', '['}: inc depth
        elif s[close] in {')', '>', ']'}:
          # "->" is not a closing angle bracket
          if not (s[close] == '>' and close > 0 and s[close - 1] == '-'): dec depth
        if depth == 0: break
        inc close
      let paramText = s[open + 1 ..< close]
      let bodyStart = s.find('{', close)
      var ret = s[close + 1 ..< bodyStart].strip
      if ret.startsWith("->"): ret = ret[2 .. ^1].strip else: ret = ""
      var fn = RustFn(name: name, ret: rustKind(ret), file: extractFilename(f))
      for p in splitTop(paramText):
        let c = p.find(':')
        if c >= 0: fn.params.add rustKind(p[c + 1 .. ^1])
      result.add fn

proc cKind(t0: string): string =
  let t = t0.replace("const", "").strip
  if '*' in t: return "ptr"
  case t
  of "bool", "char", "uint8_t", "int8_t": "i1"
  of "uint16_t", "int16_t": "i2"
  of "uint32_t", "int32_t", "int", "unsigned": "i4"
  of "uint64_t", "int64_t", "size_t", "long": "i8"
  of "float": "f4"
  of "double": "f8"
  of "void": "void"
  else: "?" & t

proc headerFns(path: string): Table[string, RustFn] =
  ## one-line prototypes: TYPE iris_NAME(PARAMS);
  for line0 in readFile(path).splitLines:
    let line = line0.strip
    let i = line.find("iris_")
    let open = line.find('(')
    if i < 0 or open < i or not line.endsWith(");") or line.startsWith("//"): continue
    var name = line[i ..< open].strip
    var ret = line[0 ..< i].strip
    if name.startsWith("*"): name = name[1 .. ^1]
    if line[i - 1] == '*': ret.add "*"
    var fn = RustFn(name: name, ret: cKind(ret), file: extractFilename(path))
    let params = line[open + 1 ..< line.len - 2].strip
    if params != "void" and params.len > 0:
      for p in params.split(','):
        let q = p.strip
        # the type is everything before the last word (the name)
        var cut = q.len - 1
        while cut >= 0 and (q[cut].isAlphaNumeric or q[cut] == '_'): dec cut
        fn.params.add cKind(q[0 .. cut])
    result[name] = fn

proc main() =
  let a = commandLineParams()
  if a.len notin [2, 3]: quit("usage: abi_rust CORE_SRC_DIR BINDINGS.odin [ENGINE_HEADER.h]", 2)
  let header = if a.len == 3: headerFns(a[2]) else: initTable[string, RustFn]()
  var o = Odin()
  o.readFile a[1]
  let rs = rustFns(a[0])
  var problems: seq[string]
  var bound: Table[string, Proc]
  for p in o.procs: bound[p.cname] = p
  var exported: Table[string, RustFn]
  for f in rs: exported[f.name] = f
  for f in rs:
    if f.name in header:
      let h = header[f.name]
      if h.params != f.params or h.ret != f.ret:
        problems.add f.name & ": Rust (" & f.params.join(", ") & ") -> " & f.ret & ", header (" & h.params.join(", ") & ") -> " & h.ret
    if f.name notin bound:
      if f.name notin header:
        problems.add f.file & ": " & f.name & " is exported but bound neither in " & extractFilename(a[1]) & (if a.len == 3: " nor in " & extractFilename(a[2]) else: "")
      continue
    let p = bound[f.name]
    if p.params.len != f.params.len:
      problems.add f.name & " takes " & $f.params.len & " parameters in Rust, " & $p.params.len & " in Odin"
      continue
    for i in 0 ..< f.params.len:
      let ok = odinKind(o, p.params[i])
      if ok != f.params[i]: problems.add f.name & " parameter " & $(i + 1) & ": Rust " & f.params[i] & ", Odin " & p.params[i] & " (" & ok & ")"
    let ok = odinKind(o, p.ret)
    if ok != f.ret: problems.add f.name & " returns Rust " & f.ret & ", Odin " & (if p.ret.len > 0: p.ret else: "nothing") & " (" & ok & ")"
  for p in o.procs:
    if p.cname.startsWith("iris_") and p.cname notin exported:
      problems.add p.cname & " is bound in Odin but Rust does not export it"
  for name in header.keys:
    if name notin exported: problems.add name & " is in the engine's header but Rust does not export it"
  if problems.len > 0:
    echo "Rust/Odin ABI: ", problems.len, " problem(s):"
    for p in problems: echo "  ", p
    quit(1)
  echo "Rust/Odin ABI: ", rs.len, " functions match"

main()
