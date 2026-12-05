## sink.nim: a DNS and TCP sink for the no-phone-home check. It runs INSIDE a network
## namespace that has no route to the internet:
##
##   * DNS (UDP 53): every query is logged and answered with 192.0.2.1 (A) or nothing (AAAA, others)
##   * TCP 80 and 443: every connection is logged with the address it was meant for (the
##     namespace routes every address to itself), and for TLS the server name of the ClientHello,
##     for HTTP the Host header and the request line; then it is closed
## Every line of the log is JSON: {"t":seconds,"kind":"dns"|"tcp","name"|"dst"...}.
##
##   sink LOGFILE
import std/[net, nativesockets, os, strutils, times, monotimes, locks, json]

var
  logLock: Lock
  logF: File
  t0: MonoTime

proc logJson(j: JsonNode) =
  j["t"] = %((getMonoTime() - t0).inMilliseconds.float / 1000.0)
  withLock logLock:
    logF.writeLine $j
    logF.flushFile

proc dnsName(buf: string, start: int): tuple[name: string, next: int] =
  var i = start
  var parts: seq[string]
  while i < buf.len and buf[i] != '\0':
    let l = ord(buf[i])
    if l >= 0xC0: break
    if i + 1 + l > buf.len: break
    parts.add buf[i + 1 ..< i + 1 + l]
    i += 1 + l
  (parts.join("."), i + 1)

proc dnsThread() {.thread.} =
  {.cast(gcsafe).}:
    let s = newSocket(Domain.AF_INET, SockType.SOCK_DGRAM, Protocol.IPPROTO_UDP)
    s.bindAddr(Port(53), "0.0.0.0")
    var buf = newString(1500)
    var fromAddr = ""
    var port: Port
    while true:
      let n = s.recvFrom(buf, 1500, fromAddr, port)
      if n < 12: continue
      let q = buf[0 ..< n]
      let (name, next) = dnsName(q, 12)
      if next + 4 > q.len: continue
      let qtype = ord(q[next]) * 256 + ord(q[next + 1])
      logJson(%*{"kind": "dns", "name": name, "qtype": qtype, "from": fromAddr})
      var resp = q[0 ..< 2] & "\x81\x80" & q[4 ..< 6]            # id, flags (response, recursion available), qdcount
      let answer = qtype == 1
      resp.add (if answer: "\x00\x01" else: "\x00\x00") & "\x00\x00\x00\x00"
      resp.add q[12 ..< next + 4]
      if answer:
        resp.add "\xC0\x0C\x00\x01\x00\x01\x00\x00\x00\x3C\x00\x04\xC0\x00\x02\x01"
      s.sendTo(fromAddr, port, resp)

proc sniOf(data: string): string =
  ## the server name of a TLS ClientHello, or ""
  try:
    if data.len < 50 or data[0] != '\x16': return ""
    var i = 5 + 4 + 2 + 32
    let sid = ord(data[i]); i += 1 + sid
    let cs = ord(data[i]) * 256 + ord(data[i + 1]); i += 2 + cs
    let cm = ord(data[i]); i += 1 + cm
    let ext = ord(data[i]) * 256 + ord(data[i + 1]); i += 2
    let endExt = min(data.len, i + ext)
    while i + 4 <= endExt:
      let typ = ord(data[i]) * 256 + ord(data[i + 1])
      let l = ord(data[i + 2]) * 256 + ord(data[i + 3])
      i += 4
      if typ == 0 and i + 5 <= data.len:
        let nl = ord(data[i + 3]) * 256 + ord(data[i + 4])
        return data[i + 5 ..< min(data.len, i + 5 + nl)]
      i += l
  except CatchableError: discard
  ""

proc tcpThread(port: int) {.thread.} =
  {.cast(gcsafe).}:
    let s = newSocket()
    s.setSockOpt(OptReuseAddr, true)
    s.bindAddr(Port(port), "0.0.0.0")
    s.listen()
    while true:
      var c: Socket
      var peer: string
      try: s.acceptAddr(c, peer)
      except CatchableError: continue
      var dst = ""
      try: dst = getLocalAddr(c.getFd, Domain.AF_INET)[0] & ":" & $port except CatchableError: discard
      var data = ""
      try: data = c.recv(2048, 400) except CatchableError: discard
      var info = %*{"kind": "tcp", "dst": dst, "port": port, "bytes": data.len}
      let sni = sniOf(data)
      if sni.len > 0: info["sni"] = %sni
      elif data.startsWith("GET ") or data.startsWith("POST ") or data.startsWith("HEAD "):
        info["request"] = %data.splitLines[0]
        for l in data.splitLines:
          if l.toLowerAscii.startsWith("host:"): info["host"] = %l[5 .. ^1].strip
      logJson(info)
      c.close()

proc main() =
  if paramCount() < 1: quit("sink LOGFILE", 2)
  initLock logLock
  logF = open(paramStr(1), fmAppend)
  t0 = getMonoTime()
  var d: Thread[void]
  var t80, t443: Thread[int]
  createThread(d, dnsThread)
  createThread(t80, tcpThread, 80)
  createThread(t443, tcpThread, 443)
  echo "sink ready"
  stdout.flushFile
  joinThread(d)

main()
