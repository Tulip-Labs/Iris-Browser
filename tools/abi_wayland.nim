## The Odin Wayland tables against wayland-scanner's: both dump every
## interface (name, version, messages, signatures, argument types), and each
## message the two have must be the same, in the same place. Wayland only
## ever adds messages at the end of an interface, in a newer version, so the
## tables agree when every message both have is the same; either may be newer.
##
##   abi_wayland --pkg DIR --names-odin FILE.odin | --names-xml FILE.xml...
##               --xml FILE.xml... 
##
##   --pkg DIR         the Odin package (its folder) with the tables, `wl`
##   --names-odin F    the interfaces to compare: every `X_interface: Interface`
##                     in F (the generated tables)
##   --names-xml  F... the interfaces to compare: those F declare
##   --xml F...        the XML the system's tables are made from (the C side);
##                     interfaces the system library already has (wl_*) need none
## The Odin dump procedure is tools/wl_dump.odin.
import std/[algorithm, os, osproc, sequtils, sets, strutils, tables, xmlparser, xmltree]

const DumpC = """
static void dump(const struct wl_interface *i){
 printf("%s v%d %d %d\n", i->name, i->version, i->method_count, i->event_count);
 const struct wl_message *ms[2]={i->methods,i->events}; int cs[2]={i->method_count,i->event_count};
 for(int k=0;k<2;k++) for(int j=0;j<cs[k];j++){ const struct wl_message *m=&ms[k][j]; printf("  %s %s", m->name, m->signature);
  int n=0; for(const char*c=m->signature;*c;c++) if(*c!='?'&&(*c<'0'||*c>'9')) n++;
  for(int a=0;a<n;a++){ const struct wl_interface *t=m->types?m->types[a]:0; printf(" %s", t?t->name:"-"); } printf("\n"); } }
"""

type Iface = object
  ver: int
  reqs, evs: seq[string]

proc sh(cmd: string): string =
  let (o, code) = execCmdEx(cmd)
  if code != 0: quit(cmd & " failed:\n" & o[max(0, o.len - 3000) .. ^1], 1)
  o

proc readDump(text: string): Table[string, Iface] =
  let lines = text.splitLines
  var i = 0
  while i < lines.len and lines[i].strip.len > 0:
    let h = lines[i].splitWhitespace
    let (name, ver, nr, ne) = (h[0], parseInt(h[1][1 .. ^1]), parseInt(h[2]), parseInt(h[3]))
    var f = Iface(ver: ver)
    for k in 0 ..< nr + ne:
      if k < nr: f.reqs.add lines[i + 1 + k].strip
      else: f.evs.add lines[i + 1 + k].strip
    result[name] = f
    i += 1 + nr + ne

proc main() =
  let a = commandLineParams()
  var pkg = ""
  var namesOdin = ""
  var namesXml, xml: seq[string]
  var mode = ""
  for x in a:
    if x.startsWith("--"): mode = x
    else:
      case mode
      of "--pkg": pkg = x
      of "--names-odin": namesOdin = x
      of "--names-xml": namesXml.add x
      of "--xml": xml.add x
      else: quit("unexpected " & x, 2)
  if pkg.len == 0 or (namesOdin.len == 0 and namesXml.len == 0):
    quit("usage: abi_wayland --pkg DIR (--names-odin F | --names-xml F...) [--xml F...]", 2)
  var names: seq[string]
  if namesOdin.len > 0:
    for l in lines(namesOdin):
      let c = l.find("_interface: Interface")
      if c > 0 and l[0] in {'a'..'z'}: names.add l[0 ..< c]
  for f in namesXml:
    for i in loadXml(f):
      if i.kind == xnElement and i.tag == "interface": names.add i.attr("name")
  let d = getTempDir() / ("iris-abiwl-" & $getCurrentProcessId())
  createDir d
  defer: removeDir d
  var csrc: seq[string]
  for k, x in xml:
    let o = d / ("gen-" & $k & ".c")
    discard sh("wayland-scanner private-code " & quoteShell(x) & " " & quoteShell(o))
    csrc.add o
  var c = "#include <stdio.h>\n#include <wayland-client.h>\n"
  for n in names: c.add "extern const struct wl_interface " & n & "_interface;\n"
  c.add DumpC & "int main(void){\n"
  for n in names: c.add " dump(&" & n & "_interface);\n"
  c.add " return 0;\n}\n"
  writeFile(d / "dump.c", c)
  discard sh("cc -o " & quoteShell(d / "c") & " " & quoteShell(d / "dump.c") & " " & csrc.mapIt(quoteShell(it)).join(" ") &
             " $(pkg-config --cflags --libs wayland-client)")
  let cOut = readDump(sh(quoteShell(d / "c")))
  let dumpOdin = readFile(currentSourcePath().parentDir / "wl_dump.odin")
  var od = "package wl_dump\nimport \"core:fmt\"\nimport wl \"chkwl:" & extractFilename(pkg.strip(leading = false, chars = {'/'})) & "\"\n" & dumpOdin &
           "\nmain :: proc() {\n\tall := [?]^wl.Interface{\n"
  for n in names: od.add "\t\t&wl." & n & "_interface,\n"
  od.add "\t}\n\tfor i in all do dump(i)\n}\n"
  createDir d / "odin"
  writeFile(d / "odin" / "dump.odin", od)
  let parent = parentDir(absolutePath(pkg).normalizedPath.strip(leading = false, chars = {'/'}))
  let L = sh("pkg-config --libs-only-L wayland-client").splitWhitespace.join(" ")
  # (an empty -extra-linker-flags is an error in Odin: only when there is something)
  discard sh("odin build " & quoteShell(d / "odin") & " -collection:chkwl=" & quoteShell(parent) & " -out:" & quoteShell(d / "o") & " -o:none" &
             (if L.len > 0: " -extra-linker-flags:" & quoteShell(L) else: ""))
  let oOut = readDump(sh(quoteShell(d / "o")))
  var problems, newer: seq[string]
  var all: HashSet[string]
  for k in cOut.keys: all.incl k
  for k in oOut.keys: all.incl k
  var sorted: seq[string]
  for k in all: sorted.add k
  sorted.sort
  for name in sorted:
    if name notin cOut or name notin oOut:
      problems.add name & ": only in " & (if name in oOut: "the Odin tables" else: "the system")
      continue
    let (cv, ov) = (cOut[name], oOut[name])
    for (kind, x, y) in [("request", cv.reqs, ov.reqs), ("event", cv.evs, ov.evs)]:
      for k in 0 ..< min(x.len, y.len):
        if x[k] != y[k]: problems.add name & " " & kind & " " & $k & ": system '" & x[k] & "', Odin '" & y[k] & "'"
    if cv.ver != ov.ver: newer.add name & " v" & $cv.ver & " (Odin v" & $ov.ver & ")"
  if newer.len > 0:
    echo "Versions differ on this system (a newer one has extra messages past what is bound): ", newer.join(", ")
  if problems.len > 0:
    stderr.writeLine "Wayland tables differ from wayland-scanner's:"
    for p in problems: stderr.writeLine "  " & p
    quit(1)
  echo "Wayland tables: ", oOut.len, " interfaces match wayland-scanner's, message by message"

main()
