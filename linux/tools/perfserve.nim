## The server of the perf-vs-stock workflow (.github/workflows/perf-vs-stock.yml): a folder on
## 127.0.0.1, the same for every browser it is asked to measure, deterministic.
##   /ev?name=value     appended to the log as "SECONDS.MILLIS name=value" (what a page measured), 204
##   /bytes             "bytes=N requests=K" served since the last reset; /bytes?reset=1 resets
##   /t/N.js            a tracker script (36 KB, a few ms of work), answered after LATENCY ms
##   /p/N.gif           a tracking pixel, answered after LATENCY/2 ms
##   anything else      the file in the folder; under /c/ it may be cached for an hour, elsewhere no-store
## Any Host header is answered (aliases for tracker hosts are made in /etc/hosts), so a request to
## a blocked host that does arrive is counted and logged as "reached=HOST/PATH".
##   perfserve DIR PORT LOGFILE [LATENCY_MS]
import std/[asyncdispatch, asynchttpserver, os, strutils, times, uri]

const Types = {".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css", ".svg": "image/svg+xml",
  ".png": "image/png", ".txt": "text/plain", ".gif": "image/gif", ".json": "application/json", ".wasm": "application/wasm",
  ".woff": "font/woff", ".woff2": "font/woff2", ".ico": "image/x-icon", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
  ".webp": "image/webp", ".map": "application/json", ".xml": "text/xml", ".wav": "audio/wav", ".mp3": "audio/mpeg"}

proc trackerScript(n: int): string =
  result = "/* tracker " & $n & " */\n(function(){var t=Date.now(),x=0;while(Date.now()-t<3){x+=Math.sqrt(x+1);}\n" &
    "window.__trackers=(window.__trackers||0)+1;})();\n"
  while result.len < 36 * 1024: result.add "/* " & "pad".repeat(24) & " */\n"

proc main() =
  let a = commandLineParams()
  if a.len < 3: quit("usage: perfserve DIR PORT LOGFILE [LATENCY_MS]", 2)
  let root = absolutePath(a[0])
  let logPath = a[2]
  let latency = if a.len > 3: parseInt(a[3]) else: 60
  var bytes, requests = 0
  var server = newAsyncHttpServer()
  proc log(line: string) =
    let f = open(logPath, fmAppend)
    f.writeLine(formatFloat(epochTime(), ffDecimal, 3) & " " & line)
    f.close()
  proc handle(req: Request) {.async.} =
    let path = req.url.path
    if path == "/ev":
      log decodeUrl(req.url.query)
      await req.respond(Http204, "")
      return
    if path == "/bytes":
      if req.url.query == "reset=1": bytes = 0; requests = 0
      await req.respond(Http200, "bytes=" & $bytes & " requests=" & $requests, newHttpHeaders({"Cache-Control": "no-store"}))
      return
    let host = (if req.headers.hasKey("host"): ($req.headers["host"]).split(':')[0] else: "")
    if host.len > 0 and host != "127.0.0.1" and host != "localhost": log "reached=" & host & path
    var body, ct = ""
    var cache = "no-store"
    if path.startsWith("/t/") and path.endsWith(".js"):
      await sleepAsync(latency)
      body = trackerScript(parseInt(path[3 ..< path.len - 3]))
      ct = "text/javascript"
    elif path.startsWith("/p/") and path.endsWith(".gif"):
      await sleepAsync(latency div 2)
      body = "GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;"
      ct = "image/gif"
    else:
      var rel = path
      if rel.endsWith("/"): rel.add "index.html"
      let p = normalizedPath(root / rel)
      if not p.startsWith(root) or not fileExists(p):
        await req.respond(Http404, "not found")
        return
      for (ext, t) in Types:
        if p.toLowerAscii.endsWith(ext): ct = t
      if ct.len == 0: ct = "application/octet-stream"
      body = readFile(p)
      if path.startsWith("/c/"): cache = "public, max-age=3600"
    bytes += body.len + 200 # the body and about as much again for the headers
    requests += 1
    await req.respond(Http200, body, newHttpHeaders({"Content-Type": ct, "Cache-Control": cache}))
  waitFor server.serve(Port(parseInt(a[1])), handle, "127.0.0.1")

main()
