## jobfile.nim: the job-file format. Declarative: a file says what to fetch, how fast and
## how many times to try; it holds no code. The syntax is Nim's own config syntax
## (std/parsecfg: sections, key = value, # comments).
##
##   [batch]                       # settings of this batch (all optional)
##   instances = 4
##   tabs = 4
##   retries = 2
##   backoffMs = 200
##   delayMs = 0                   # politeness between two starts for one domain
##   navTimeoutMs = 8000
##   queueCap = 256
##   extract = "title,status,bytes"
##
##   [domain:site1.test]           # a rule for one domain
##   delayMs = 100
##
##   [urls]                        # one URL per key (the key is a label)
##   home = "http://site1.test:9101/fast"
##   file = "more-urls.txt"        # a text file with one URL per line (relative to this file)
##
##   [gen:fast]                    # a generated family (for load tests against local servers)
##   template = "http://site{d}.test:{p}/fast?i={n}"
##   domains = 20                  # {d} runs 1..domains
##   ports = "9101,9102,9103"      # {p} cycles through these
##   count = 1000                  # how many jobs
##   repeat = 1                    # how many times each (d, p) pair's URL is repeated before {n} moves on
import std/[parsecfg, streams, strutils, os, tables]

type
  GenSpec* = object
    name*, template*: string
    domains*, count*, repeat*: int
    ports*: seq[int]

  JobFile* = object
    path*: string
    settings*: Table[string, string]
    rules*: seq[tuple[domain: string, delayMs: int]]
    urls*: seq[string]
    gens*: seq[GenSpec]
    extract*: string

proc totalJobs*(jf: JobFile): int =
  result = jf.urls.len
  for g in jf.gens: result += g.count

proc setting*(jf: JobFile, key: string, default: int): int =
  if jf.settings.hasKey(key): parseInt(jf.settings[key]) else: default

proc expand*(g: GenSpec, n: int): string =
  ## the nth URL (0-based) of a generated family
  let d = 1 + (n div max(1, g.repeat)) mod max(1, g.domains)
  let p = if g.ports.len > 0: g.ports[(n div max(1, g.repeat)) mod g.ports.len] else: 80
  g.template.replace("{d}", $d).replace("{p}", $p).replace("{n}", $n)

proc parseJobFile*(text, path: string): JobFile =
  result.path = path
  result.settings = initTable[string, string]()
  result.extract = "title,status,bytes"
  var p: CfgParser
  let fs = newStringStream(text)
  open(p, fs, path)
  var section = ""
  var ruleDomain = ""
  var gen = GenSpec(domains: 1, count: 0, repeat: 1)
  var inGen = false
  proc flushGen(jf: var JobFile, g: var GenSpec, inGen: var bool) =
    if inGen:
      if g.template.len == 0: raise newException(ValueError, path & ": [gen:" & g.name & "] has no template")
      jf.gens.add g
      g = GenSpec(domains: 1, count: 0, repeat: 1)
      inGen = false
  var curRule = -1
  while true:
    let e = p.next
    case e.kind
    of cfgEof: break
    of cfgSectionStart:
      flushGen(result, gen, inGen)
      section = e.section
      curRule = -1
      if section.startsWith("domain:"):
        ruleDomain = section[7 .. ^1].toLowerAscii
        result.rules.add (ruleDomain, 0)
        curRule = result.rules.len - 1
      elif section.startsWith("gen:"):
        gen.name = section[4 .. ^1]
        inGen = true
      elif section notin ["batch", "urls"]:
        raise newException(ValueError, path & ": unknown section [" & section & "]")
    of cfgKeyValuePair:
      if section == "batch":
        if e.key == "extract": result.extract = e.value
        else: result.settings[e.key] = e.value
      elif curRule >= 0:
        if e.key == "delayMs": result.rules[curRule].delayMs = parseInt(e.value)
        else: raise newException(ValueError, path & ": unknown key " & e.key & " in [" & section & "]")
      elif inGen:
        case e.key
        of "template": gen.template = e.value
        of "domains": gen.domains = parseInt(e.value)
        of "count": gen.count = parseInt(e.value)
        of "repeat": gen.repeat = parseInt(e.value)
        of "ports":
          gen.ports = @[]
          for x in e.value.split(','):
            if x.strip.len > 0: gen.ports.add parseInt(x.strip)
        else: raise newException(ValueError, path & ": unknown key " & e.key & " in [" & section & "]")
      elif section == "urls":
        if e.key == "file":
          let f = if e.value.isAbsolute: e.value else: parentDir(path) / e.value
          for line in readFile(f).splitLines:
            let u = line.strip
            if u.len > 0 and not u.startsWith("#"): result.urls.add u
        else:
          result.urls.add e.value
      else:
        raise newException(ValueError, path & ": key outside a section: " & e.key)
    of cfgOption: discard
    of cfgError: raise newException(ValueError, e.msg)
  flushGen(result, gen, inGen)
  close(p)

proc loadJobFile*(path: string): JobFile = parseJobFile(readFile(path), path)

iterator allUrls*(jf: JobFile): string =
  ## every URL, the listed ones first, then the generated ones
  for u in jf.urls: yield u
  for g in jf.gens:
    for n in 0 ..< g.count: yield g.expand(n)
