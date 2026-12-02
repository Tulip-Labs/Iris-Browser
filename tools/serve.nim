## Serves a folder over HTTP on 127.0.0.1, for CI (the Speedometer pages).
##   serve DIR [PORT]
import std/[asyncdispatch, asynchttpserver, os, strutils]

const Types = {".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css",
  ".json": "application/json", ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg",
  ".webp": "image/webp", ".woff2": "font/woff2", ".wasm": "application/wasm", ".txt": "text/plain"}

proc main() =
  let a = commandLineParams()
  if a.len < 1: quit("usage: serve DIR [PORT]", 2)
  let root = absolutePath(a[0])
  var server = newAsyncHttpServer()
  proc handle(req: Request) {.async.} =
    var rel = req.url.path
    if rel.endsWith("/"): rel.add "index.html"
    let p = normalizedPath(root / rel)
    if not p.startsWith(root) or not fileExists(p):
      await req.respond(Http404, "not found")
      return
    var ct = "application/octet-stream"
    for (ext, t) in Types:
      if p.toLowerAscii.endsWith(ext): ct = t
    await req.respond(Http200, readFile(p), newHttpHeaders({"Content-Type": ct}))
  waitFor server.serve(Port(if a.len > 1: parseInt(a[1]) else: 8000), handle, "127.0.0.1")

main()
