## The matcher benchmark's data: a rule file and a URL file, the same every time
## (a fixed-seed generator), for linux/gecko/content_filter.mojo and
## core/src/bin/filter_bench.rs.
##   filter_data RULES.txt URLS.txt [RULES [URLS]]     (30000 rules, 200000 URLs)
import std/[os, strutils]

var state = 0x2545F4914F6CDD1D'u64
proc rnd(n: int): int =
  state = state xor (state shl 13)
  state = state xor (state shr 7)
  state = state xor (state shl 17)
  int(state mod uint64(n))

when isMainModule:
  let a = commandLineParams()
  if a.len < 2: quit("usage: filter_data RULES.txt URLS.txt [RULES [URLS]]", 2)
  let nr = if a.len > 2: parseInt(a[2]) else: 30000
  let nu = if a.len > 3: parseInt(a[3]) else: 200000
  var rules: seq[string]
  for k in 0 ..< nr:
    let id = k
    case k mod 20
    of 0 .. 11: rules.add "||adh" & $id & ".example^"
    of 12 .. 15: rules.add "||cdn" & $id & ".net/ads/"
    of 16 .. 18: rules.add "/adpath" & $id & "/banner_"
    else:
      # a host that is blocked, with one path let through
      rules.add "||adx" & $id & ".example^"
      rules.add "@@||adx" & $id & ".example/allowed/"
  writeFile(a[0], rules.join("\n") & "\n")
  var urls: seq[string]
  for k in 0 ..< nu:
    let id = rnd(nr)
    case rnd(100)
    of 0 .. 9:
      let h = id - id mod 20 + rnd(12) # a host rule (k mod 20 in 0..11)
      urls.add "https://sub.adh" & $h & ".example/path/file" & $k & ".js"
    of 10 .. 14:
      let h = id - id mod 20 + 12 + rnd(4)
      urls.add "https://cdn" & $h & ".net/ads/x" & $k & ".js"
    of 15 .. 17:
      let h = id - id mod 20 + 16 + rnd(3)
      urls.add "https://site" & $k & ".test/adpath" & $h & "/banner_" & $k & ".png"
    of 18:
      let h = id - id mod 20 + 19
      urls.add "https://adx" & $h & ".example/allowed/z" & $k & ".js"
    of 19:
      let h = id - id mod 20 + 19
      urls.add "https://adx" & $h & ".example/other/z" & $k & ".js"
    of 20 .. 21: urls.add "https://adh" & $id & ".example.evil.test/x" & $k
    of 22 .. 23: urls.add "https://notadh" & $id & ".example/x" & $k
    else: urls.add "https://www.site" & $rnd(100000) & ".test/a/b/c" & $k & ".js?x=" & $rnd(1000)
  writeFile(a[1], urls.join("\n") & "\n")
  echo "wrote ", rules.len, " rules and ", urls.len, " urls"
