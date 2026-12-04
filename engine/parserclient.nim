## parserclient.nim: the Mojo parser as a worker process (parser.mojo, `worker` mode).
## The Nim side writes records (4 bytes little endian length, then one whole frame)
## to its stdin and reads one text line per record (see describe() in parser.mojo).
import std/[osproc, streams, strutils, json]

type
  KeySpan* = object
    ks*, ke*, vkind*, vs*, ve*: int      ## offsets into the frame (key text, value text)

  Parsed* = object
    ok*: bool
    code*: int                           ## the parser's negative error code when not ok
    kind*, id*: int
    isError*: bool
    ntok*: int
    resS*, resE*, errS*, errE*: int      ## the result's and the error's text in the frame
    resKeys*, errKeys*: seq[KeySpan]

  ParserClient* = object
    p: Process
    inp, outp: Stream
    path*: string
    records*: int

proc running*(c: ParserClient): bool = c.p != nil and c.p.running

proc stop*(c: var ParserClient) =
  if c.p != nil:
    try: c.inp.close() except CatchableError: discard
    discard c.p.waitForExit(2000)
    if c.p.running: c.p.kill()
    c.p.close()
    c.p = nil

proc readKeys(f: seq[string], i: var int): seq[KeySpan] =
  let n = parseInt(f[i]); inc i
  for _ in 0 ..< n:
    result.add KeySpan(ks: parseInt(f[i]), ke: parseInt(f[i+1]), vkind: parseInt(f[i+2]), vs: parseInt(f[i+3]), ve: parseInt(f[i+4]))
    i += 5

proc parseLine*(line: string): Parsed =
  let f = line.splitWhitespace
  if f.len == 0: return Parsed(ok: false, code: -100)
  if f[0] == "X": return Parsed(ok: false, code: (if f.len > 1: parseInt(f[1]) else: -100))
  if f[0] != "F" or f.len < 10: return Parsed(ok: false, code: -101)
  result.ok = true
  result.kind = parseInt(f[1]); result.id = parseInt(f[2]); result.isError = f[3] == "1"
  result.ntok = parseInt(f[4])
  result.resS = parseInt(f[5]); result.resE = parseInt(f[6]); result.errS = parseInt(f[7]); result.errE = parseInt(f[8])
  var i = 9
  result.resKeys = readKeys(f, i)
  result.errKeys = readKeys(f, i)

proc parse*(c: var ParserClient, frame: pointer, len: int): Parsed =
  ## one round trip to the worker
  var hdr: array[4, byte]
  for k in 0 .. 3: hdr[k] = byte((len shr (8 * k)) and 0xFF)
  c.inp.writeData(addr hdr[0], 4)
  c.inp.writeData(frame, len)
  c.inp.flush()
  var line: string
  if not c.outp.readLine(line): return Parsed(ok: false, code: -102)
  inc c.records
  parseLine(line)

proc start*(path: string): ParserClient =
  result.path = path
  result.p = startProcess(path, args = ["worker"], options = {poStdErrToStdOut})
  result.inp = result.p.inputStream
  result.outp = result.p.outputStream
  # does it work? (a Mojo binary needs the Mojo runtime libraries; if they are missing the
  # worker prints a loader error instead of an answer)
  let payload = "[1,1,null,{\"value\":null}]"
  var frame = $payload.len & ":" & payload
  let probe = result.parse(addr frame[0], frame.len)
  if not probe.ok or probe.kind != 1 or probe.id != 1:
    var rest = ""
    # an exit code of 128 + N means the worker died of signal N (132: SIGILL, 139: SIGSEGV)
    let code = result.p.waitForExit(500)
    if result.p.running: result.p.kill()
    try: rest = result.outp.readAll() except CatchableError: discard
    raise newException(IOError, "the parser worker " & path & " does not answer correctly (code " & $probe.code & ", exit " & $code & "): " & rest[0 ..< min(rest.len, 3000)])

proc sliceOf*(frame: string, a, b: int): string =
  if a < 0 or b > frame.len or a > b: "" else: frame[a ..< b]

proc keyText*(frame: string, k: KeySpan): string = sliceOf(frame, k.ks, k.ke)

proc find*(keys: seq[KeySpan], frame, name: string): int =
  ## index of a top-level key, or -1
  for i, k in keys:
    if keyText(frame, k) == name: return i
  -1

# ---- the same answer from std/json (the fallback, and the cross-check)

proc parseJsonFrame*(payload: string): Parsed =
  try:
    let n = parseJson(payload)
    if n.kind != JArray or n.len < 4: return Parsed(ok: false, code: -1)
    result.ok = true
    result.kind = n[0].getInt
    result.id = n[1].getInt
    result.isError = n[2].kind == JObject
  except CatchableError:
    result = Parsed(ok: false, code: -1)
