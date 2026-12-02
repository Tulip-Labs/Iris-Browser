## Points the Chromium (CEF) Flatpak at a CEF binary distribution built with
## proprietary codecs (H.264, H.265, AAC): see packaging/codecs.md.
##   nim r packaging/flatpak/use_codecs.nim URL SHA256 [MANIFEST]
import std/[os, strutils]
import ../../tools/miniregex

let a = commandLineParams()
if a.len < 2: quit("usage: use_codecs URL SHA256 [MANIFEST]", 2)
let (url, sha) = (a[0], a[1])
let f = if a.len > 2: a[2] else: currentSourcePath().parentDir / "io.github.tulip_labs.Iris.Cef.yml"
if not re(r"[0-9a-f]{64}").matchFull(sha): quit("SHA256 is 64 lowercase hex digits", 1)
if not url.startsWith("https://"): quit("the URL must be https", 1)
let (s, n) = re(r"(url: )https://\S*cef_binary_\S*(\n(?: *#.*\n)*? *sha256: )[0-9a-f]{64}").subOnce(readFile(f),
  proc(m: Match): string = m.group(1) & url & m.group(2) & sha)
if n != 1: quit("the CEF source was not found in " & f, 1)
writeFile(f, s)
echo "CEF now from ", url
