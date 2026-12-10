## pagesrv.nim: the synthetic pages the CI tests run against. Local only: it listens on 127.0.0.1.
## Many ports play many sites (the workflow maps site1.test, site2.test, ... to 127.0.0.1 in /etc/hosts).
##
##   pagesrv 9101 9102 9103 ...
##
## /fast            a small page            /slow?ms=N     answers after N ms
## /big?kb=N        a page of N kB          /heavy?mb=N    a page whose script allocates N MB and 20000 nodes
## /redirect?n=K    K redirects, then /fast /hang          never answers
## /loop            an endless script loop  /cookie        sets a cookie and localStorage
## /whoami          shows the cookie the server received    /img        a page with 20 images
## /pic.svg         an image                /features      a script that tests what the browser can do
## /ping            ok                      /stats         request counts
import std/[asynchttpserver, asyncdispatch, strutils, uri, tables, os, random, times, json, sequtils]

var counts = initTable[string, int]()
var total = 0

proc q(url: Uri, key: string, d: int): int =
  for k, v in decodeQuery(url.query):
    if k == key:
      try: return parseInt(v) except ValueError: discard
  d

const featuresJs = """
(async () => {
  const f = {};
  const t0 = performance.now();
  f.localStorage = (() => { try { localStorage.setItem('a', '1'); return localStorage.getItem('a') === '1'; } catch (e) { return false; } })();
  f.sessionStorage = (() => { try { sessionStorage.setItem('a', '1'); return sessionStorage.getItem('a') === '1'; } catch (e) { return false; } })();
  f.indexedDB = await new Promise(r => { try { const q = indexedDB.open('feat' + Math.random()); q.onsuccess = () => r(true); q.onerror = () => r(false); } catch (e) { r(false); } });
  f.fetch = await fetch('/ping').then(r => r.ok).catch(() => false);
  f.worker = await new Promise(r => { try { const w = new Worker(URL.createObjectURL(new Blob(['postMessage(1)']))); w.onmessage = () => r(true); w.onerror = () => r(false); setTimeout(() => r(false), 3000); } catch (e) { r(false); } });
  f.image = await new Promise(r => { const i = new Image(); i.onload = () => r(i.naturalWidth > 0); i.onerror = () => r(false); i.src = '/pic.svg?f=' + Math.random(); setTimeout(() => r(false), 3000); });
  f.webgl = (() => { try { return !!document.createElement('canvas').getContext('webgl'); } catch (e) { return false; } })();
  f.webgl2 = (() => { try { return !!document.createElement('canvas').getContext('webgl2'); } catch (e) { return false; } })();
  f.canvas2d = (() => { try { const c = document.createElement('canvas').getContext('2d'); c.fillRect(0, 0, 4, 4); return true; } catch (e) { return false; } })();
  f.webrtc = (() => { try { const p = new RTCPeerConnection(); p.close(); return true; } catch (e) { return false; } })();
  f.audio = (() => { try { const a = new (window.AudioContext || window.webkitAudioContext)(); a.close(); return true; } catch (e) { return false; } })();
  f.serviceWorker = await (async () => { try { if (!navigator.serviceWorker) return false; const r = await Promise.race([navigator.serviceWorker.register('/sw.js'), new Promise((_, rej) => setTimeout(() => rej('t'), 3000))]); await r.unregister(); return true; } catch (e) { return false; } })();
  f.wasm = await (async () => { try { await WebAssembly.instantiate(new Uint8Array([0,97,115,109,1,0,0,0])); return true; } catch (e) { return false; } })();
  f.raf = await new Promise(r => { requestAnimationFrame(() => r(true)); setTimeout(() => r(false), 3000); });
  f.bigAlloc200MB = (() => { try { const a = new Uint8Array(200 * 1024 * 1024); for (let i = 0; i < a.length; i += 4096) a[i] = 1; return true; } catch (e) { return false; } })();
  f.historyBack = await new Promise(r => { try { history.pushState({}, '', '#1'); history.pushState({}, '', '#2'); history.pushState({}, '', '#3'); history.back(); setTimeout(() => r(location.hash === '#2'), 200); } catch (e) { r(false); } });
  let x = 0; const t1 = performance.now(); for (let i = 0; i < 20000000; i++) { x = (x + i * 3) % 1000003; } f.jsLoop20M_ms = Math.round(performance.now() - t1);
  window.__features = f; window.__done = true;
})();
"""

proc page(title, body: string, script = ""): string =
  "<!doctype html><html><head><meta charset=utf-8><title>" & title & "</title></head><body>" & body &
    (if script.len > 0: "<script>" & script & "</script>" else: "") & "</body></html>"

proc handler(req: Request) {.async, gcsafe.} =
  {.cast(gcsafe).}:
    let path = req.url.path
    inc total
    counts[path] = counts.getOrDefault(path, 0) + 1
    let html = newHttpHeaders({"Content-Type": "text/html; charset=utf-8"})
    case path
    of "/", "/fast":
      await req.respond(Http200, page("fast " & req.headers.getOrDefault("Host"), "<h1>fast</h1><p>" & "lorem ipsum ".repeat(60) & "</p>"), html)
    of "/slow":
      await sleepAsync(req.url.q("ms", 500))
      await req.respond(Http200, page("slow", "<p>slow</p>"), html)
    of "/big":
      let kb = req.url.q("kb", 100)
      var body = newStringOfCap(kb * 1024 + 200)
      while body.len < kb * 1024: body.add "<p>The quick brown fox jumps over the lazy dog, again and again and again.</p>\n"
      await req.respond(Http200, page("big " & $kb, body), html)
    of "/heavy":
      let mb = req.url.q("mb", 24)
      await req.respond(Http200, page("heavy", "<div id=root></div>", "const a = new Uint8Array(" & $(mb * 1024 * 1024) & "); for (let i = 0; i < a.length; i += 4096) a[i] = 7; window.__keep = a; const r = document.getElementById('root'); for (let i = 0; i < 20000; i++) { const d = document.createElement('div'); d.textContent = 'node ' + i; r.appendChild(d); }"), html)
    of "/redirect":
      let n = req.url.q("n", 1)
      let loc = if n <= 1: "/fast" else: "/redirect?n=" & $(n - 1)
      await req.respond(Http302, "", newHttpHeaders({"Location": loc}))
    of "/hang":
      await sleepAsync(120_000)
      await req.respond(Http200, page("late", "late"), html)
    of "/loop":
      await req.respond(Http200, page("loop", "<p>loop</p>", "for (;;) {}"), html)
    of "/cookie":
      let sid = "s" & $rand(1_000_000_000)
      await req.respond(Http200, page("cookie", "<p>cookie set</p>", "localStorage.setItem('seen', '1'); sessionStorage.setItem('seen', '1'); const q = indexedDB.open('scrubdb'); q.onsuccess = q.onerror = () => { window.__ready = true; };"),
        newHttpHeaders({"Content-Type": "text/html; charset=utf-8", "Set-Cookie": "sid=" & sid & "; Path=/"}))
    of "/whoami":
      let c = req.headers.getOrDefault("Cookie")
      await req.respond(Http200, page("whoami", "<pre id=c>" & $(%*{"cookie": c}) & "</pre>"), html)
    of "/img":
      var imgs = ""
      for i in 0 ..< 20: imgs.add "<img src=\"/pic.svg?i=" & $i & "\" width=64 height=64>"
      await req.respond(Http200, page("img", imgs), html)
    of "/pic.svg":
      await req.respond(Http200, "<svg xmlns='http://www.w3.org/2000/svg' width='64' height='64'><rect width='64' height='64' fill='#36c'/><circle cx='32' cy='32' r='20' fill='#fc3'/></svg>",
        newHttpHeaders({"Content-Type": "image/svg+xml"}))
    of "/sw.js":
      await req.respond(Http200, "self.addEventListener('fetch', () => {});", newHttpHeaders({"Content-Type": "text/javascript"}))
    of "/features":
      await req.respond(Http200, page("features", "<p>features</p>", featuresJs), html)
    of "/ping":
      await req.respond(Http200, "ok", newHttpHeaders({"Content-Type": "text/plain"}))
    of "/stats":
      await req.respond(Http200, $(%*{"total": total, "paths": %counts}), newHttpHeaders({"Content-Type": "application/json"}))
    else:
      await req.respond(Http404, page("404", "not found"), html)

proc main() =
  randomize()
  var ports: seq[int]
  for i in 1 .. paramCount():
    let a = paramStr(i)
    if "-" in a:
      let r = a.split('-')
      for p in parseInt(r[0]) .. parseInt(r[1]): ports.add p
    else: ports.add parseInt(a)
  if ports.len == 0: quit("pagesrv PORT...", 2)
  var servers: seq[AsyncHttpServer]
  for p in ports:
    let s = newAsyncHttpServer(reuseAddr = true)
    servers.add s
    asyncCheck s.serve(Port(p), handler, address = "127.0.0.1")
  echo "pagesrv listening on " & ports.mapIt($it).join(",")
  stdout.flushFile
  runForever()

main()
