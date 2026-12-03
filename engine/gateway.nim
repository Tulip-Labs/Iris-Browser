## gateway.nim: the Nim side of libgateway.so (network_gateway.rs).
import std/strutils

type GwHandle = distinct pointer

proc x_gw_open(target: cstring, connectTimeoutMs: uint32, maxFrame: uint64): GwHandle {.importc: "gw_open", cdecl.}
proc x_gw_connect(h: GwHandle, totalMs: uint32): cint {.importc: "gw_connect", cdecl.}
proc x_gw_next_frame(h: GwHandle, timeoutMs: uint32, outPtr: ptr pointer, outLen, outPayload: ptr csize_t): cint {.importc: "gw_next_frame", cdecl.}
proc x_gw_send(h: GwHandle, p: pointer, n: csize_t, timeoutMs: uint32): cint {.importc: "gw_send", cdecl.}
proc x_gw_close(h: GwHandle): cint {.importc: "gw_close", cdecl.}
proc x_gw_stats(h: GwHandle, outv: ptr uint64): cint {.importc: "gw_stats", cdecl.}
proc x_gw_free(h: GwHandle) {.importc: "gw_free", cdecl.}
proc x_gw_strerror(code: cint): cstring {.importc: "gw_strerror", cdecl.}

const
  GwTimeout* = -3
  GwClosed* = -4
  GwIo* = -5
  GwNotConnected* = -8

type
  Gateway* = object
    h: GwHandle

  Frame* = object
    ## a frame as the gateway holds it: valid until the next call on the same Gateway
    data*: pointer
    len*: int
    payload*: int    ## offset of the JSON in the frame (after "<len>:")

  GatewayStats* = object
    frames*, bytes*, growths*, compactions*, capacity*, connects*: uint64

proc isNil*(g: Gateway): bool = pointer(g.h) == nil

proc open*(hostPort: string, connectTimeoutMs = 500, maxFrame = 0'u64): Gateway =
  Gateway(h: x_gw_open(hostPort.cstring, uint32(connectTimeoutMs), maxFrame))

proc errText*(code: int): string = $x_gw_strerror(cint(code))

proc connect*(g: Gateway, totalMs: int): int = int(x_gw_connect(g.h, uint32(totalMs)))

proc nextFrame*(g: Gateway, timeoutMs: int, f: var Frame): int =
  ## 0 and a frame, or a negative code (GwTimeout, GwClosed, ...)
  var p: pointer
  var n, off: csize_t
  result = int(x_gw_next_frame(g.h, uint32(timeoutMs), addr p, addr n, addr off))
  if result == 0:
    f = Frame(data: p, len: int(n), payload: int(off))

proc send*(g: Gateway, payload: string, timeoutMs: int): int =
  int(x_gw_send(g.h, if payload.len > 0: unsafeAddr payload[0] else: nil, csize_t(payload.len), uint32(timeoutMs)))

proc close*(g: Gateway) = discard x_gw_close(g.h)
proc free*(g: var Gateway) =
  if not g.isNil: x_gw_free(g.h)
  g.h = GwHandle(nil)

proc stats*(g: Gateway): GatewayStats =
  var v: array[6, uint64]
  discard x_gw_stats(g.h, addr v[0])
  GatewayStats(frames: v[0], bytes: v[1], growths: v[2], compactions: v[3], capacity: v[4], connects: v[5])

proc toString*(f: Frame): string =
  result = newString(f.len)
  if f.len > 0: copyMem(addr result[0], f.data, f.len)

proc payloadString*(f: Frame): string =
  let n = f.len - f.payload
  result = newString(n)
  if n > 0: copyMem(addr result[0], cast[pointer](cast[int](f.data) + f.payload), n)
