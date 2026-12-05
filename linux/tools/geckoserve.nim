## The Gecko CI's test server: serves a folder on 127.0.0.1 and writes what the
## pages report. A page calls /ev?name=value; the server appends one line
## "SECONDS.MILLIS name=value" (the wall clock) to the log file and answers 204.
## /slow.html answers after 6 seconds (a slow navigation). /download.bin answers as an
## attachment (65536 bytes). A request that names a host other than 127.0.0.1 (an alias made in
## /etc/hosts, to see whether a blocked request ever arrives) is logged as "reached=HOST/PATH".
##   geckoserve DIR PORT LOGFILE
import std/[asyncdispatch, asynchttpserver, os, strutils, times, uri]

const Types = {".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".webm": "video/webm",
  ".png": "image/png", ".txt": "text/plain"}

proc main() =
  let a = commandLineParams()
  if a.len < 3: quit("usage: geckoserve DIR PORT LOGFILE", 2)
  let root = absolutePath(a[0])
  let logPath = a[2]
  var server = newAsyncHttpServer()
  proc handle(req: Request) {.async.} =
    if req.url.path == "/ev":
      let t = epochTime()
      let f = open(logPath, fmAppend)
      f.writeLine(formatFloat(t, ffDecimal, 3) & " " & decodeUrl(req.url.query))
      f.close()
      await req.respond(Http204, "")
      return
    var rel = req.url.path
    let host = (if req.headers.hasKey("host"): ($req.headers["host"]).split(':')[0] else: "")
    if host.len > 0 and host != "127.0.0.1" and host != "localhost":
      let f = open(logPath, fmAppend)
      f.writeLine(formatFloat(epochTime(), ffDecimal, 3) & " reached=" & host & rel)
      f.close()
    if rel == "/download.bin":
      await req.respond(Http200, 'A'.repeat(65536), newHttpHeaders({"Content-Type": "application/octet-stream",
        "Content-Disposition": "attachment; filename=\"iris-test.bin\"", "Cache-Control": "no-store"}))
      return
    if rel == "/slow.html":
      await sleepAsync(6000)
      rel = "/slow_page.html"
    if rel.endsWith("/"): rel.add "index.html"
    let p = normalizedPath(root / rel)
    if not p.startsWith(root) or not fileExists(p):
      await req.respond(Http404, "not found")
      return
    var ct = "application/octet-stream"
    for (ext, t) in Types:
      if p.toLowerAscii.endsWith(ext): ct = t
    await req.respond(Http200, readFile(p), newHttpHeaders({"Content-Type": ct, "Cache-Control": "no-store"}))
  waitFor server.serve(Port(parseInt(a[1])), handle, "127.0.0.1")

main()
