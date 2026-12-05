## End to end test of Iris's engine fetcher, with no Chromium and no Internet: a look-alike of
## Chrome for Testing runs on this machine (the list of versions, and the zips, with Range and an
## ETag), and `iris --chromium-fetch|--chromium-update|--chromium-status` runs against it with a
## data folder of its own. What it proves: the first fetch (and its resume after a connection that
## broke), the clear message with no network, an update staged and taken over at the next start,
## the version before kept and the one before that deleted, the program tried with --version.
## The Odin tests in linux/cft cover the same logic in memory, plus damaged zips, a full disk and
## a build that does not run.
##
##   nim r linux/tools/cftcheck.nim PATH/TO/iris      (needs the `zip` program)
import std/[asyncdispatch, asynchttpserver, asyncnet, os, osproc, sequtils, strutils, strtabs, streams, tables, algorithm]

var
  stable = "1.2.3.4"
  zips: Table[string, string]
  cutAfter = 0          # the next zip answer breaks off after this many bytes
  zipRequests: seq[string]
  zipBytesSent = 0
  listRequests = 0
  failures: seq[string]

proc check(ok: bool, what: string) =
  if ok: echo "ok   ", what
  else:
    echo "FAIL ", what
    failures.add what

proc rawRespond(req: Request, status: string, headers: seq[(string, string)], body: string, cut = -1) {.async.} =
  var h = "HTTP/1.1 " & status & "\r\n"
  for (k, v) in headers: h.add k & ": " & v & "\r\n"
  h.add "Connection: close\r\n\r\n"
  await req.client.send(h)
  if cut >= 0:
    await req.client.send(body[0 ..< min(cut, body.len)])
    req.client.close()
    return
  await req.client.send(body)
  req.client.close()

proc handler(req: Request) {.async, gcsafe.} =
  {.cast(gcsafe).}:
    let path = req.url.path
    if path == "/lkg.json":
      inc listRequests
      let etag = "\"lkg-" & stable & "\""
      if $req.headers.getOrDefault("if-none-match") == etag:
        await rawRespond(req, "304 Not Modified", @[("ETag", etag)], "")
        return
      let host = $req.headers.getOrDefault("host")
      var items = ""
      for (plat, name) in [("linux64", "chrome-linux64.zip"), ("linux-arm64", "chrome-linux-arm64.zip")]:
        if items.len > 0: items.add ","
        items.add "{\"platform\":\"" & plat & "\",\"url\":\"http://" & host & "/zip/" & stable & "/" & name & "\"}"
      let body = "{\"channels\":{\"Stable\":{\"version\":\"" & stable & "\",\"downloads\":{\"chrome\":[" & items & "]}}}}"
      await rawRespond(req, "200 OK", @[("ETag", etag), ("Content-Length", $body.len), ("Content-Type", "application/json")], body)
    elif path.startsWith("/zip/"):
      let ver = path.split('/')[2]
      if ver notin zips:
        await rawRespond(req, "404 Not Found", @[("Content-Length", "0")], "")
        return
      let data = zips[ver]
      let etag = "\"zip-" & ver & "\""
      var rng = $req.headers.getOrDefault("range")
      var start = 0
      if rng.startsWith("bytes="):
        rng = rng[6 .. ^1]
        start = parseInt(rng.split('-')[0])
      zipRequests.add "range=" & $start
      let cut = cutAfter
      cutAfter = 0
      if start > 0 and start < data.len:
        let part = data[start .. ^1]
        let sent = if cut > 0: min(cut, part.len) else: part.len
        zipBytesSent += sent
        await rawRespond(req, "206 Partial Content", @[("ETag", etag), ("Content-Length", $part.len),
          ("Content-Range", "bytes " & $start & "-" & $(data.len - 1) & "/" & $data.len)], part, if cut > 0: cut else: -1)
      else:
        let sent = if cut > 0: min(cut, data.len) else: data.len
        zipBytesSent += sent
        await rawRespond(req, "200 OK", @[("ETag", etag), ("Content-Length", $data.len)], data, if cut > 0: cut else: -1)
    else:
      await rawRespond(req, "404 Not Found", @[("Content-Length", "0")], "")

proc serve(server: AsyncHttpServer) {.async.} =
  while true:
    await server.acceptRequest(handler)

proc makeZip(ver, work: string): string =
  ## chrome-linux64/chrome is a script that prints its version (the fetcher tries it with --version)
  let dir = work / ("build-" & ver)
  removeDir dir
  createDir dir / "chrome-linux64" / "locales"
  var script = "#!/bin/sh\necho \"Google Chrome for Testing " & ver & "\"\nexit 0\n"
  for i in 0 ..< 20000: script.add "# padding line " & $i & " so the file is bigger than a megabyte\n"
  writeFile(dir / "chrome-linux64" / "chrome", script)
  setFilePermissions(dir / "chrome-linux64" / "chrome", {fpUserExec, fpUserRead, fpUserWrite, fpGroupExec, fpGroupRead, fpOthersExec, fpOthersRead})
  # incompressible bytes, so the zip is long enough to break off in the middle
  let f = open("/dev/urandom")
  var noise = newString(1_500_000)
  noise.setLen(f.readBuffer(addr noise[0], noise.len))
  f.close()
  writeFile(dir / "chrome-linux64" / "resources.pak", noise)
  writeFile(dir / "chrome-linux64" / "locales" / "en-US.pak", "locale " & ver)
  let zipPath = work / ("chrome-" & ver & ".zip")
  removeFile zipPath
  let (o, code) = execCmdEx("zip -q -r -y " & quoteShell(zipPath) & " chrome-linux64", workingDir = dir)
  if code != 0: quit("zip failed (is the `zip` program installed?): " & o, 2)
  readFile(zipPath)

proc runIris(iris, data, port: string, args: seq[string]): Future[(int, string)] {.async.} =
  let env = newStringTable(modeCaseSensitive)
  for k, v in envPairs(): env[k] = v
  env["XDG_DATA_HOME"] = data
  env["XDG_CACHE_HOME"] = data / "cache"
  env["HOME"] = data
  env["IRIS_CHROMIUM_LKG_URL"] = "http://127.0.0.1:" & port & "/lkg.json"
  env.del "IRIS_CHROMIUM_BIN"
  let p = startProcess(iris, args = args, env = env, options = {poStdErrToStdOut})
  while p.running: await sleepAsync(50)
  let code = p.waitForExit()
  let output = p.outputStream.readAll()
  p.close()
  return (code, output)

proc versionsOnDisk(root: string): seq[string] =
  for kind, p in walkDir(root):
    let n = p.extractFilename
    if kind == pcDir and n.count('.') == 3: result.add n
  result.sort

proc main() {.async.} =
  let iris = absolutePath(paramStr(1))
  let work = getTempDir() / "iris-cftcheck"
  removeDir work
  createDir work
  for v in ["1.2.3.4", "1.2.4.0", "1.2.5.0"]: zips[v] = makeZip(v, work)
  let server = newAsyncHttpServer()
  server.listen(Port(0), "127.0.0.1")
  let port = $server.getPort.int
  asyncCheck serve(server)
  let data = work / "data"
  let root = data / "iris" / "chromium"

  # no network: a clear message, nothing half made
  var (code, o) = await runIris(iris, data, "1", @["--chromium-fetch"])
  check(code == 1, "no network: the fetch fails")
  check("Iris needs network once to fetch its engine." in o, "no network: says what Iris needs")
  check(not symlinkExists(root / "current"), "no network: nothing is linked")

  # the first start, over a connection that breaks off in the middle of the zip
  cutAfter = 600_000
  (code, o) = await runIris(iris, data, port, @["--chromium-fetch"])
  check(code == 0, "first fetch succeeds (output: " & o.strip.splitLines[^1] & ")")
  check("chromium 1.2.3.4" in o, "first fetch names the version")
  check(zipRequests.len == 2, "the zip was asked for twice (" & $zipRequests.len & ")")
  check(zipRequests.len == 2 and zipRequests[0] == "range=0" and zipRequests[1] == "range=600000", "the second ask goes on from byte 600000 (" & zipRequests.join(" ") & ")")
  check(zipBytesSent == zips["1.2.3.4"].len, "no byte of the zip was sent twice (" & $zipBytesSent & " of " & $zips["1.2.3.4"].len & ")")
  check(expandSymlink(root / "current") == "1.2.3.4", "current links to 1.2.3.4")
  check(dirExists(root / "downloads") and toSeq(walkDir(root / "downloads")).len == 0, "the download folder is empty again")
  let bin = root / "1.2.3.4" / "chrome-linux64" / "chrome"
  let (vout, vcode) = execCmdEx(quoteShell(bin) & " --version")
  check(vcode == 0 and "1.2.3.4" in vout, "the unpacked program runs: " & vout.strip)
  check(fileExists(root / "1.2.3.4" / "chrome-linux64" / "locales" / "en-US.pak"), "files in folders came out")

  # the second start asks nothing
  let before = zipRequests.len
  (code, o) = await runIris(iris, data, port, @["--chromium-fetch"])
  check(code == 0 and zipRequests.len == before, "the second start downloads nothing")

  # a new Stable: staged, and the running one untouched
  stable = "1.2.4.0"
  (code, o) = await runIris(iris, data, port, @["--chromium-update"])
  check(code == 0 and "Staged 1.2.4.0" in o, "update stages 1.2.4.0 (" & o.strip.splitLines[^1] & ")")
  check(expandSymlink(root / "current") == "1.2.3.4", "after the update, current is still 1.2.3.4")
  check(expandSymlink(root / "next") == "1.2.4.0", "after the update, next is 1.2.4.0")
  check(dirExists(root / "1.2.3.4"), "the running build's folder is still there")
  # ... and takes over at the next start
  (code, o) = await runIris(iris, data, port, @["--chromium-fetch"])
  check(code == 0 and "chromium 1.2.4.0" in o, "the next start runs 1.2.4.0")
  check(expandSymlink(root / "previous") == "1.2.3.4", "the one before is kept as previous")
  check(not symlinkExists(root / "next"), "next is gone")

  # and another: the one before the previous is deleted
  stable = "1.2.5.0"
  (code, o) = await runIris(iris, data, port, @["--chromium-update"])
  check(code == 0 and "Staged 1.2.5.0" in o, "update stages 1.2.5.0")
  (code, o) = await runIris(iris, data, port, @["--chromium-fetch"])
  check(code == 0 and "chromium 1.2.5.0" in o, "the next start runs 1.2.5.0")
  check(versionsOnDisk(root) == @["1.2.4.0", "1.2.5.0"], "only the current and the previous are kept: " & $versionsOnDisk(root))
  (code, o) = await runIris(iris, data, port, @["--chromium-status"])
  check("current 1.2.5.0" in o and "previous 1.2.4.0" in o, "status says so")

  # the same Stable again: the list's ETag is sent and nothing is downloaded
  let zipsBefore = zipRequests.len
  (code, o) = await runIris(iris, data, port, @["--chromium-update"])
  check(code == 0 and "Up_To_Date" in o and zipRequests.len == zipsBefore, "an unchanged Stable downloads nothing (" & o.strip.splitLines[^1] & ")")

  if failures.len > 0:
    echo "\n", failures.len, " checks failed"
    quit(1)
  echo "\nall checks passed"
  removeDir work

waitFor main()
