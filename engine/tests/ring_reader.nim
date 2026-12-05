## ring_reader.nim: a Nim consumer of the frame ring (layout: engine/RING.md).
##
##   ring_reader PATH
##
## Reads every frame in place (a view of the mapping, no copy), checks what the writer wrote
## (the `<len>:` prefix, the sequence counting up from 1_000_000_000, the filler) and prints
## one JSON line. A torn frame shows as a bad count; the exit code is 1 when there is one.
import std/[posix, os]

const
  Header = 4096
  OffHead = 64
  OffTail = 128
  OffClosed = 192
  Magic = 0x474E495253495249'u64
  SeqBase = 1_000_000_000'u64
  SeqOff = 3         # in the payload: `[1,` then the 10 digits of the sequence
  FillStart = 3 + 10 + 11 + 19 + 6

proc readNum(p: ptr UncheckedArray[byte], a, n: int): uint64 =
  # '0'..'9' xor 0x30 is 0..9; anything else gives a wrong number, which the checks below notice
  for i in a ..< a + n: result = result * 10 + uint64(p[i] xor 0x30'u8)

proc main(): int =
  if paramCount() < 1:
    stderr.writeLine "usage: ring_reader PATH"
    return 2
  let path = paramStr(1)
  var fd: cint = -1
  var size = 0
  for i in 0 ..< 10000:
    fd = posix.open(path.cstring, O_RDWR)
    if fd >= 0:
      size = int(lseek(fd, 0, SEEK_END))
      if size > Header: break
      discard posix.close(fd)
      fd = -1
    os.sleep(1)
  if fd < 0:
    echo """{"consumer":"nim","error":"no ring file"}"""
    return 1
  let cap = size - Header
  let base = mmap(nil, size, PROT_READ or PROT_WRITE, MAP_SHARED, fd, 0)
  if base == MAP_FAILED:
    echo """{"consumer":"nim","error":"mmap failed"}"""
    return 1
  let mem = cast[ptr UncheckedArray[byte]](base)
  let magicP = cast[ptr uint64](base)
  let headP = cast[ptr uint64](addr mem[OffHead])
  let tailP = cast[ptr uint64](addr mem[OffTail])
  let closedP = cast[ptr uint32](addr mem[OffClosed])
  var waited = 0
  while atomicLoadN(magicP, ATOMIC_ACQUIRE) != Magic and waited < 10000:
    os.sleep(1)
    inc waited
  if atomicLoadN(magicP, ATOMIC_ACQUIRE) != Magic:
    echo """{"consumer":"nim","error":"no magic"}"""
    return 1
  let mask = uint64(cap - 1)
  var tail = 0'u64
  var frames, bad, bytes = 0
  var expect = 0'u64
  var idle = 0
  while true:
    var head = atomicLoadN(headP, ATOMIC_ACQUIRE)
    if tail == head:
      if atomicLoadN(closedP, ATOMIC_ACQUIRE) != 0:
        head = atomicLoadN(headP, ATOMIC_ACQUIRE)
        if tail == head: break
      else:
        inc idle
        if idle > 20000: os.sleep(1)
        elif idle > 2000: discard sched_yield()
        continue
    idle = 0
    while tail < head:
      let off = Header + int(tail and mask)
      let len = int(cast[ptr uint32](addr mem[off])[])
      let tag = cast[ptr uint32](addr mem[off + 4])[]
      if tag == 1:
        tail += uint64(8 + len)
        continue
      # the frame: mem[off + 8 ..< off + 8 + len], read in place
      let f = cast[ptr UncheckedArray[byte]](addr mem[off + 8])
      var colon = -1
      for i in 0 ..< min(12, len):
        if f[i] == byte(ord(':')):
          colon = i
          break
      var ok = colon > 0
      if ok:
        let declared = int(readNum(f, 0, colon))
        let b = colon + 1             # the payload starts here
        let n = len - b
        ok = declared == n and n > FillStart + 4 and f[b] == byte(ord('[')) and f[len - 1] == byte(ord(']'))
        if ok:
          let sq = readNum(f, b + SeqOff, 10) - SeqBase
          if sq != expect: ok = false
          expect = sq + 1
          # the filler between `"v":"` and the closing `"}]`
          for i in b + FillStart ..< len - 3:
            if f[i] != byte(ord('a')):
              ok = false
              break
          if f[len - 3] != byte(ord('"')) or f[len - 2] != byte(ord('}')): ok = false
      if not ok: inc bad
      inc frames
      bytes += len
      tail += uint64(8 + ((len + 7) div 8) * 8)
    atomicStoreN(tailP, tail, ATOMIC_RELEASE)
  echo """{"consumer":"nim","frames":""" & $frames & ""","bytes":""" & $bytes & ""","bad":""" & $bad & "}"
  result = if bad > 0: 1 else: 0

quit(main())
