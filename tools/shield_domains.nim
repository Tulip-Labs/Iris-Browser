## linux/src/shield-domains.txt.gz: the ad, tracker, fingerprinting and mining
## domains built into Iris (the shield until uBlock's and EasyList's lists are
## fetched, and at the ultra level on top of them). Everything comes from
## GitHub over git, so it works where only github.com is reachable:
##   hagezi/dns-blocklists  wildcard/pro.mini-onlydomains.txt   GPL-3.0
##   StevenBlack/hosts      hosts (unified ads + malware)       MIT
##   uBlockOrigin/uAssets   EasyList, EasyPrivacy, uBlock filters, privacy,
##                          badware and resource-abuse: their "||domain^"
##                          rules with no options or only $third-party
##                          GPL-3.0 / CC BY-SA 3.0
##   below: fingerprinting and in-page mining services lists sometimes miss
## Then: lower case, only host characters, never Google's or YouTube's own
## hosts (the shield leaves them to youtube.js and to the lists' own rules),
## never sign-in or messaging hosts, and no subdomain of a domain already in.
## Iris reads the result in place as a host set (rules.odin's set_has: a
## binary search over its lines), so it stays one lower-case name a line in
## byte order, with no blank lines.
##
##   nim r tools/shield_domains.nim            writes linux/src/shield-domains.txt.gz
##   nim r tools/shield_domains.nim --from DIR [--out FILE]
##                                             uses a folder laid out like the clones
##                                             (hz/ sb/ ua/), no network
import std/[algorithm, os, osproc, sequtils, strutils]

const Extra = ["fpjs.io", "fpcdn.io", "fpnpmcdn.net", "fpjscdn.net", "openfpcdn.io", "fingerprintjs.com",
  "iesnare.com", "iovation.com", "online-metrix.net", "threatmetrix.com", "deviceident.com", "h-cdn.com",
  "coinhive.com", "coin-hive.com", "authedmine.com", "crypto-loot.com", "cryptoloot.pro", "webminepool.com",
  "coinimp.com", "minero.cc", "jsecoin.com", "monerominer.rocks", "webmine.cz"]

# hosts the shield never lists (a name or any subdomain of it)
const Never = ["google.com", "gstatic.com", "googleapis.com", "googlevideo.com", "youtube.com",
  "youtube-nocookie.com", "ytimg.com", "ggpht.com", "googleusercontent.com", "whatsapp.com", "whatsapp.net",
  "microsoftonline.com", "live.com", "apple.com", "cloudflare.com", "hcaptcha.com", "recaptcha.net", "github.com",
  "githubusercontent.com", "localhost", "local"]

proc hostChar(c: char): bool = c in {'a'..'z', '0'..'9', '_', '-'}

proc isHost(s: string): bool =
  ## ^[a-z0-9_-]+(\.[a-z0-9_-]+)+$
  let parts = s.split('.')
  if parts.len < 2: return false
  for p in parts:
    if p.len == 0 or not p.allCharsInSet({'a'..'z', '0'..'9', '_', '-'}): return false
  true

proc underNever(s: string): bool =
  for n in Never:
    if s == n or s.endsWith("." & n): return true
  # accounts.google.<[a-z.]+> at the start or after a dot
  var i = s.find("accounts.google.")
  while i >= 0:
    let rest = s[i + 16 .. ^1]
    if (i == 0 or s[i - 1] == '.') and rest.len > 0 and rest.allCharsInSet({'a'..'z', '.'}): return true
    i = s.find("accounts.google.", i + 1)
  false

proc ruleDomain(line: string): string =
  ## ||domain^ with no options or only $third-party / $3p
  var l = line
  if l.endsWith("\r"): l.setLen l.len - 1
  if not l.startsWith("||"): return ""
  var i = 2
  while i < l.len and l[i] in {'A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-'}: inc i
  if i >= l.len or l[i] != '^': return ""
  let rest = l[i + 1 .. ^1]
  if rest in ["", "$third-party", "$3p"]: l[2 ..< i] else: ""

proc compile*(hz, hosts: string, ublock: seq[string]): seq[string] =
  var raw: seq[string]
  for l in hz.splitLines:
    if not l.startsWith("#"): raw.add l
  for l in hosts.splitLines:
    let f = l.splitWhitespace
    if f.len >= 2 and f[0] == "0.0.0.0": raw.add f[1]
  for t in ublock:
    for l in t.splitLines:
      let d = ruleDomain(l)
      if d.len > 0: raw.add d
  for e in Extra: raw.add e
  # lower case, only host names, no addresses, never the excluded
  var names: seq[string]
  for r in raw:
    var s = r.toLowerAscii.replace("\r", "")
    if not isHost(s): continue
    if s.allCharsInSet({'0'..'9', '.'}): continue
    if underNever(s): continue
    names.add s
  # parents before children: sort on the name read backwards, keep a name
  # only when no kept name is a parent of it
  var keyed: seq[(string, string)]
  for n in names:
    let labels = n.split('.')
    var k = labels[^1]
    for i in countdown(labels.len - 2, 0): k.add "." & labels[i]
    keyed.add (k, n)
  keyed.sort(proc(a, b: (string, string)): int = cmp(a[0], b[0]))
  var uniq: seq[(string, string)]
  for x in keyed:
    if uniq.len == 0 or uniq[^1][0] != x[0]: uniq.add x
  var keep = ""
  var kept: seq[string]
  for (k, n) in uniq:
    if keep.len > 0 and k.startsWith(keep & "."): continue
    keep = k
    kept.add n
  kept.sort()
  kept.deduplicate(isSorted = true)

proc sparse(tmp, repo, branch, dir: string, paths: seq[string]) =
  let d = tmp / dir
  doAssert execCmd("git clone -q --depth 1 --filter=blob:none --sparse --branch " & branch &
                   " https://github.com/" & repo & " " & quoteShell(d)) == 0
  doAssert execCmd("git -C " & quoteShell(d) & " sparse-checkout set --no-cone " & paths.mapIt(quoteShell(it)).join(" ")) == 0


proc main() =
  let a = commandLineParams()
  let here = currentSourcePath().parentDir.parentDir / "linux"
  var tmp: string
  var outGz = here / "src/shield-domains.txt.gz"
  var k = 0
  var fromDir = ""
  while k + 1 < a.len:
    if a[k] == "--from": fromDir = a[k + 1]
    elif a[k] == "--out": outGz = a[k + 1]
    k += 2
  if fromDir.len > 0: tmp = fromDir
  else:
    tmp = getTempDir() / ("shield-" & $getCurrentProcessId())
    createDir tmp
    sparse(tmp, "hagezi/dns-blocklists", "main", "hz", @["/wildcard/pro.mini-onlydomains.txt"])
    sparse(tmp, "StevenBlack/hosts", "master", "sb", @["/hosts"])
    sparse(tmp, "uBlockOrigin/uAssets", "gh-pages", "ua", @["/thirdparties/easylist.txt", "/thirdparties/easyprivacy.txt",
      "/filters/filters.min.txt", "/filters/privacy.min.txt", "/filters/badware.min.txt", "/filters/resource-abuse.txt"])
  var ub = @[readFile(tmp / "ua/thirdparties/easylist.txt"), readFile(tmp / "ua/thirdparties/easyprivacy.txt")]
  var filters: seq[string]
  for f in walkFiles(tmp / "ua/filters/*.txt"): filters.add f
  filters.sort()
  for f in filters: ub.add readFile(f)
  let names = compile(readFile(tmp / "hz/wildcard/pro.mini-onlydomains.txt"), readFile(tmp / "sb/hosts"), ub)
  let text = names.join("\n") & "\n"
  writeFile(tmp / "out.txt", text)
  doAssert execCmd("gzip -9n < " & quoteShell(tmp / "out.txt") & " > " & quoteShell(tmp / "out.gz")) == 0
  moveFile(tmp / "out.gz", outGz)
  echo names.len, " domains, ", getFileSize(outGz), " bytes"
  if fromDir.len == 0: removeDir tmp

when isMainModule:
  main()
