## What bind and bind_structs share: reading C headers through clang's AST
## (as JSON), cleaning C type text, and splitting at the top level.
import std/[json, os, osproc, strutils, tables]

proc isIdent*(c: char): bool = c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc dropWords*(s: string, words: openArray[string]): string =
  ## s without the whole words in `words` (a regex \b(a|b)\b removal)
  var i = 0
  while i < s.len:
    if isIdent(s[i]):
      var j = i
      while j < s.len and isIdent(s[j]): inc j
      if s[i ..< j] notin words: result.add s[i ..< j]
      i = j
    else:
      result.add s[i]
      inc i

proc collapse*(s: string): string = s.splitWhitespace().join(" ")

proc clean*(t: string): string =
  ## a C type without const, volatile and restrict, one space between words
  collapse(dropWords(t, ["const", "volatile", "restrict", "__restrict"]))

proc splitTop*(s: string): seq[string] =
  ## s at the commas that are not inside () or []
  var depth = 0
  var cur = ""
  for ch in s:
    if ch in {'(', '['}: inc depth
    elif ch in {')', ']'}: dec depth
    if ch == ',' and depth == 0:
      result.add cur.strip
      cur = ""
    else:
      cur.add ch
  if cur.strip.len > 0: result.add cur.strip

proc inner*(n: JsonNode): seq[JsonNode] =
  if n.hasKey("inner"): n["inner"].elems else: @[]

proc str*(n: JsonNode, key: string): string =
  if n.hasKey(key) and n[key].kind == JString: n[key].getStr else: ""

proc qualType*(n: JsonNode): string =
  ## "desugaredQualType" when clang gave one, else "qualType"
  let t = n["type"]
  let d = t.str("desugaredQualType")
  if d.len > 0: d else: t["qualType"].getStr

proc astOf*(includes: seq[string], quoted: bool, cflags: seq[string]): JsonNode =
  ## clang's AST of a file that includes `includes`
  let d = getTempDir() / ("iris-ast-" & $getCurrentProcessId())
  createDir d
  defer: removeDir d
  var src = ""
  for h in includes: src.add(if quoted: "#include \"" & h & "\"\n" else: "#include <" & h & ">\n")
  writeFile(d / "all.c", src)
  let errFile = d / "err.txt"
  var cmd = "clang -fsyntax-only -Xclang -ast-dump=json " & quoteShell(d / "all.c")
  for f in cflags: cmd.add " " & quoteShell(f)
  let (outp, code) = execCmdEx(cmd & " 2>" & quoteShell(errFile))
  if code != 0:
    let e = readFile(errFile)
    quit("clang could not read the headers:\n" & e[max(0, e.len - 3000) .. ^1], 1)
  parseJson(outp)

type Args* = object
  pos*: seq[string]
  opts*: Table[string, string]

proc parseArgs*(known: openArray[string]): Args =
  ## positional arguments, and --name value for the names in `known`
  let a = commandLineParams()
  var i = 0
  while i < a.len:
    if a[i].startsWith("--"):
      if a[i][2 .. ^1] notin known or i + 1 >= a.len: quit("unknown or incomplete option " & a[i], 2)
      result.opts[a[i][2 .. ^1]] = a[i + 1]
      i += 2
    else:
      result.pos.add a[i]
      inc i
