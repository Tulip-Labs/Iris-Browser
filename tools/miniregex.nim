## A small backtracking regular-expression engine, so the tools need no
## external library (Nim's `re` wants the system's PCRE). It has what the
## repository's tools use: literals and escapes, `.`, classes, groups
## `( )` and `(?: )`, `|`, `* + ? {n} {n,m}` (greedy, or lazy with a
## trailing `?`), `^ $ \b`, and the classes `\d \w \s \S \D \W`.
## Flags: multiline (^ and $ at lines) and dotall (. matches newline).
import std/[strutils, sets]

type
  Kind = enum kChar, kAny, kSet, kSeq, kAlt, kRep, kGroup, kBol, kEol, kWordB
  Node = ref object
    case kind: Kind
    of kChar:
      ch: char
    of kSet:
      chars: set[char]
    of kSeq, kAlt:
      parts: seq[Node]
    of kRep:
      body: Node
      lo, hi: int
      lazy: bool
    of kGroup:
      idx: int        # -1: not captured
      inner: Node
    else: discard
  Regex* = object
    root: Node
    groups: int
    multiline, dotall: bool
  Match* = object
    first*, last*: int          ## the whole match, last exclusive
    spans*: seq[(int, int)]     ## groups 1.., (-1, -1) when unset
    text: string

proc group*(m: Match, i: int): string =
  if i == 0: return m.text[m.first ..< m.last]
  let (a, b) = m.spans[i - 1]
  if a < 0: "" else: m.text[a ..< b]

type Parser = object
  s: string
  i: int
  groups: int

proc classOf(c: char): set[char] =
  case c
  of 'd': {'0'..'9'}
  of 'D': {'\0'..'\xff'} - {'0'..'9'}
  of 'w': {'a'..'z', 'A'..'Z', '0'..'9', '_'}
  of 'W': {'\0'..'\xff'} - {'a'..'z', 'A'..'Z', '0'..'9', '_'}
  of 's': {' ', '\t', '\n', '\r', '\f', '\v'}
  of 'S': {'\0'..'\xff'} - {' ', '\t', '\n', '\r', '\f', '\v'}
  else: {}

proc escaped(c: char): char =
  case c
  of 'n': '\n'
  of 't': '\t'
  of 'r': '\r'
  else: c

proc parseAlt(p: var Parser): Node

proc parseSet(p: var Parser): Node =
  # after "["
  var neg = false
  var chars: set[char]
  if p.i < p.s.len and p.s[p.i] == '^':
    neg = true
    inc p.i
  var first = true
  while p.i < p.s.len and (p.s[p.i] != ']' or first):
    first = false
    var c = p.s[p.i]
    inc p.i
    if c == '\\':
      let e = p.s[p.i]
      inc p.i
      let cl = classOf(e)
      if cl != {}:
        chars = chars + cl
        continue
      c = escaped(e)
    if p.i + 1 < p.s.len and p.s[p.i] == '-' and p.s[p.i + 1] != ']':
      var hi = p.s[p.i + 1]
      p.i += 2
      if hi == '\\':
        hi = escaped(p.s[p.i])
        inc p.i
      for x in c .. hi: chars.incl x
    else:
      chars.incl c
  inc p.i  # "]"
  Node(kind: kSet, chars: if neg: {'\0'..'\xff'} - chars else: chars)

proc parseAtom(p: var Parser): Node =
  let c = p.s[p.i]
  inc p.i
  case c
  of '(':
    var idx = -1
    if p.s.continuesWith("?:", p.i): p.i += 2
    else:
      inc p.groups
      idx = p.groups
    let inner = parseAlt(p)
    inc p.i  # ")"
    Node(kind: kGroup, idx: idx, inner: inner)
  of '[': parseSet(p)
  of '.': Node(kind: kAny)
  of '^': Node(kind: kBol)
  of '$': Node(kind: kEol)
  of '\\':
    let e = p.s[p.i]
    inc p.i
    if e == 'b': return Node(kind: kWordB)
    let cl = classOf(e)
    if cl != {}: Node(kind: kSet, chars: cl) else: Node(kind: kChar, ch: escaped(e))
  else: Node(kind: kChar, ch: c)

proc parseSeq(p: var Parser): Node =
  var parts: seq[Node]
  while p.i < p.s.len and p.s[p.i] notin {'|', ')'}:
    var a = parseAtom(p)
    while p.i < p.s.len and p.s[p.i] in {'*', '+', '?', '{'}:
      var lo, hi: int
      case p.s[p.i]
      of '*': (lo, hi) = (0, high(int)); inc p.i
      of '+': (lo, hi) = (1, high(int)); inc p.i
      of '?': (lo, hi) = (0, 1); inc p.i
      else:
        let close = p.s.find('}', p.i)
        let spec = p.s[p.i + 1 ..< close]
        p.i = close + 1
        if ',' in spec:
          let (x, y) = (spec.split(',')[0], spec.split(',')[1])
          lo = parseInt(x)
          hi = if y.len == 0: high(int) else: parseInt(y)
        else:
          lo = parseInt(spec)
          hi = lo
      var lazy = false
      if p.i < p.s.len and p.s[p.i] == '?':
        lazy = true
        inc p.i
      a = Node(kind: kRep, body: a, lo: lo, hi: hi, lazy: lazy)
    parts.add a
  Node(kind: kSeq, parts: parts)

proc parseAlt(p: var Parser): Node =
  var alts = @[parseSeq(p)]
  while p.i < p.s.len and p.s[p.i] == '|':
    inc p.i
    alts.add parseSeq(p)
  if alts.len == 1: alts[0] else: Node(kind: kAlt, parts: alts)

proc re*(pattern: string, multiline = false, dotall = false): Regex =
  var p = Parser(s: pattern)
  result.root = parseAlt(p)
  result.groups = p.groups
  result.multiline = multiline
  result.dotall = dotall

type Run = object
  r: ptr Regex
  s: string
  spans: seq[(int, int)]

proc isWord(c: char): bool = c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc m(run: var Run, n: Node, pos: int, k: proc(pos: int): bool {.closure.}): bool =
  case n.kind
  of kChar: pos < run.s.len and run.s[pos] == n.ch and k(pos + 1)
  of kAny: pos < run.s.len and (run.r.dotall or run.s[pos] != '\n') and k(pos + 1)
  of kSet: pos < run.s.len and run.s[pos] in n.chars and k(pos + 1)
  of kBol: (pos == 0 or (run.r.multiline and run.s[pos - 1] == '\n')) and k(pos)
  of kEol: (pos == run.s.len or (run.r.multiline and run.s[pos] == '\n')) and k(pos)
  of kWordB:
    let a = pos > 0 and isWord(run.s[pos - 1])
    let b = pos < run.s.len and isWord(run.s[pos])
    a != b and k(pos)
  of kSeq:
    proc step(run: var Run, i, pos: int, k: proc(pos: int): bool {.closure.}): bool =
      if i == n.parts.len: return k(pos)
      let me = addr run
      m(run, n.parts[i], pos, proc(q: int): bool = step(me[], i + 1, q, k))
    step(run, 0, pos, k)
  of kAlt:
    for a in n.parts:
      if m(run, a, pos, k): return true
    false
  of kGroup:
    if n.idx < 0: return m(run, n.inner, pos, k)
    let old = run.spans[n.idx - 1]
    let me = addr run
    if m(run, n.inner, pos, proc(q: int): bool =
         let prev = me.spans[n.idx - 1]
         me.spans[n.idx - 1] = (pos, q)
         if k(q): return true
         me.spans[n.idx - 1] = prev
         false): return true
    run.spans[n.idx - 1] = old
    false
  of kRep:
    let me = addr run
    proc rep(count, pos: int): bool =
      template more(): bool =
        count < n.hi and m(me[], n.body, pos, proc(q: int): bool = q != pos and rep(count + 1, q))
      if count < n.lo:
        return m(me[], n.body, pos, proc(q: int): bool = rep(count + 1, q))
      if n.lazy: k(pos) or more()
      else: more() or k(pos)
    rep(0, pos)

proc find*(rx: Regex, s: string, start = 0): (bool, Match) =
  var r = rx
  for first in start .. s.len:
    var run = Run(r: addr r, s: s, spans: newSeq[(int, int)](rx.groups))
    for i in 0 ..< run.spans.len: run.spans[i] = (-1, -1)
    var e = -1
    let me = addr run
    if m(run, rx.root, first, proc(q: int): bool = (e = q; true)):
      return (true, Match(first: first, last: e, spans: me.spans, text: s))
  (false, Match())

proc matchFull*(rx: Regex, s: string): bool =
  ## the whole of s matches (Python's fullmatch)
  var r = rx
  var run = Run(r: addr r, s: s, spans: newSeq[(int, int)](rx.groups))
  m(run, rx.root, 0, proc(q: int): bool = q == s.len)

proc subOnce*(rx: Regex, s: string, repl: proc(m: Match): string): (string, int) =
  let (ok, mt) = rx.find(s)
  if not ok: return (s, 0)
  (s[0 ..< mt.first] & repl(mt) & s[mt.last .. ^1], 1)

when isMainModule:
  proc check(c: bool, what: string) =
    if not c: quit("miniregex: " & what, 1)
  var (ok, mt) = re(r"(a+)(b*?)c").find("xxaaabbc")
  check(ok and mt.group(1) == "aaa" and mt.group(2) == "bb" and mt.first == 2, "greedy and lazy groups")
  (ok, mt) = re(r"a.*?b", dotall = true).find("a\nxb yb")
  check(ok and mt.group(0) == "a\nxb", "lazy dotall")
  check(re(r"^\d+\.\d+\.\d+$").matchFull("12.3.456"), "version")
  check(not re(r"[0-9a-f]{40}").matchFull("abc"), "hex length")
  check(re(r"[0-9a-f]{64}").matchFull("a".repeat(64)), "hex 64")
  (ok, mt) = re(r"^tool_version=.*$", multiline = true).find("# x\ntool_version=1.2.3\nsha1=\n")
  check(ok and mt.group(0) == "tool_version=1.2.3", "multiline anchors")
  (ok, mt) = re(r"(x|y)+z").find("xyxz")
  check(ok and mt.group(0) == "xyxz" and mt.group(1) == "x", "alternation in repetition")
  (ok, mt) = re(r"\bconst\b").find("unconst const")
  check(ok and mt.first == 8, "word boundary")
  let (s2, n) = re(r"(url: )https://\S*app_binary_\S*(\n(?: *#.*\n)*? *sha256: )[0-9a-f]{64}").subOnce(
    "url: https://h/app_binary_1_x.tar.bz2\n  # note\n  sha256: " & "0".repeat(64) & "\nrest",
    proc(m: Match): string = m.group(1) & "NEW" & m.group(2) & "f".repeat(64))
  check(n == 1 and "NEW" in s2 and "f".repeat(64) in s2 and s2.endsWith("rest"), "the manifest pattern")
  echo "miniregex ok"
