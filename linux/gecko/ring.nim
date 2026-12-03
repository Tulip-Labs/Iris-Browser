## The shared-memory ring, Nim side. The layout is documented once, in
## ring/ring.odin (the Odin side); this follows it: a 256-byte header (head at
## 64, tail at 128, own cache lines), frames of `u32 length, u32 seq, payload`
## padded to 8, PAD frames at the end of the data area.
##
##   nim c -d:release ring.nim && ./ring read /proc/PID/fd/N
##
## `read` checks the test stream of linux/gecko/ringtest (see there).
import std/[os, posix, monotimes, times, strutils]

const
  Magic = 0x474e4952_53495249'u64
  Header = 256
  HeadAt = 64
  TailAt = 128
  ReadyAt = 16
  Pad = 0xFFFFFFFF'u32

type Ring* = object
  base: pointer
  cap, mask: uint64

proc at(r: Ring, off: uint64): pointer {.inline.} = cast[pointer](cast[uint](r.base) + uint(off))

proc attach*(path: string): Ring =
  ## maps a ring (/proc/PID/fd/N, or a file of a tmpfs); quits when it is none
  let fd = posix.open(path.cstring, O_RDWR)
  if fd < 0: quit("cannot open " & path, 1)
  var st: Stat
  if fstat(fd, st) != 0 or int(st.st_size) <= Header: quit("not a ring: " & path, 1)
  let total = int(st.st_size)
  let m = mmap(nil, total, PROT_READ or PROT_WRITE, MAP_SHARED, fd, 0)
  if m == MAP_FAILED: quit("mmap failed", 1)
  result.base = m
  let cap = cast[ptr uint32](result.at(12))[]
  if cast[ptr uint64](result.at(0))[] != Magic or cast[ptr uint32](result.at(8))[] != 1'u32 or
     int(cap) + Header != total or (cap and (cap - 1)) != 0:
    quit("not a ring: " & path, 1)
  result.cap = uint64(cap)
  result.mask = uint64(cap) - 1

proc setReady*(r: Ring) =
  atomicStoreN(cast[ptr uint32](r.at(ReadyAt)), 1'u32, ATOMIC_RELEASE)

proc pop*(r: Ring, buf: var openArray[byte], seq: var uint32): int =
  ## the next frame into buf: its length, or -1 when the ring is empty
  let tailP = cast[ptr uint64](r.at(TailAt))
  let headP = cast[ptr uint64](r.at(HeadAt))
  while true:
    let tail = tailP[]
    let head = atomicLoadN(headP, ATOMIC_ACQUIRE)
    if tail == head: return -1
    let at = tail and r.mask
    let p = r.at(uint64(Header) + at)
    let length = cast[ptr uint32](p)[]
    if length == Pad:
      atomicStoreN(tailP, tail + (r.cap - at), ATOMIC_RELEASE)
      continue
    if int(length) > buf.len: return -1
    seq = cast[ptr uint32](cast[uint](p) + 4)[]
    if length > 0: copyMem(addr buf[0], cast[pointer](cast[uint](p) + 8), int(length))
    atomicStoreN(tailP, tail + 8'u64 + ((uint64(length) + 7'u64) and not 7'u64), ATOMIC_RELEASE)
    return int(length)

proc readTest(path: string) =
  var r = attach(path)
  r.setReady()
  let t0 = getMonoTime()
  var buf: array[1024, byte]
  var next = 1'u32
  var frames, bytes, errors = 0
  while true:
    var seq: uint32
    let n = r.pop(buf, seq)
    if n < 0:
      discard sched_yield()
      continue
    if n == 4 and buf[0] == byte('D') and buf[1] == byte('O') and buf[2] == byte('N') and buf[3] == byte('E'): break
    if seq != next or n != 1 + int(uint64(seq) * 37'u64 mod 300'u64):
      inc errors
      next = seq
    for i in 0 ..< n:
      if buf[i] != byte((uint64(seq) * 131'u64 + uint64(i) * 7'u64) and 255'u64):
        inc errors
        break
    inc next
    inc frames
    bytes += n
  let s = float((getMonoTime() - t0).inNanoseconds) / 1e9
  echo "READ lang=nim frames=", frames, " bytes=", bytes, " errors=", errors, " seconds=", formatFloat(s, ffDecimal, 3), " frames_per_s=", formatFloat(float(frames) / s, ffDecimal, 0)
  if errors > 0: quit(1)

when isMainModule:
  let a = commandLineParams()
  if a.len == 2 and a[0] == "read": readTest(a[1])
  else: quit("usage: ring read PATH", 2)
