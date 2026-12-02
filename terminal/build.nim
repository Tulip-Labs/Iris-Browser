## Iris Terminal for niri and Fedora's immutable desktops: Odin, Wayland and
## EGL/GLES (no GTK, no VTE, no X11).
##   nim r terminal/build.nim              a quick build for working on it: ./iris-terminal
##   nim r terminal/build.nim release      the optimised build
##   nim r terminal/build.nim test         the unit tests (the emulator, keys, config, setup)
##   nim r terminal/build.nim check        odin check, with vet (no libraries needed)
##   nim r terminal/build.nim gen          wl/protocols_terminal.odin from protocols/*.xml
##   nim r terminal/build.nim abi          the hand-written Wayland tables against wayland-scanner's
##   nim r terminal/build.nim package      release build, then dist/iris-terminal-x86_64.tar.gz and SHA256SUMS
## Needs Odin (dev-2026-11 or newer), a C compiler for linking (gcc or clang;
## ODIN_CLANG_PATH picks it) and the development files of wayland,
## wayland-egl, EGL, GLES, xkbcommon, fontconfig and harfbuzz.
import std/[os, strutils]
import ../tools/sh

const Libs = "wayland-client wayland-egl wayland-cursor egl glesv2 xkbcommon fontconfig harfbuzz"
let here = currentSourcePath().parentDir
let root = here.parentDir

proc odinBuild(opt, outName: string) =
  let l = ldirs(Libs)
  sh("odin build " & quoteShell(here / "src") & " -extra-linker-flags:" & quoteShell(l & " -Wl,--as-needed") &
     " " & opt & " -out:" & quoteShell(here / outName))

proc version(): string =
  for l in readFile(here / "src/version.odin").splitLines:
    if l.startsWith("VERSION :: \"") and l.endsWith("\""): return l[12 .. ^2]
  quit("no VERSION in terminal/src/version.odin", 1)

proc gen() =
  var files = ""
  for x in readFile(here / "tools/protocols.txt").splitWhitespace: files.add " " & quoteShell(here / "protocols" / x & ".xml")
  nimRun(root / "tools/gen_wayland.nim", "--extern wl_seat --init _init_types_terminal " &
         quoteShell(here / "wl/protocols_terminal.odin") & files)

proc abi() =
  # the protocols are compared with the copy in the system's wayland-protocols
  # (so a slip in the XML copied here shows up); one that is not there is
  # compared with our own XML
  let p = cap("pkg-config --variable=pkgdatadir wayland-protocols")
  var xml = ""
  var names = ""
  for x in readFile(here / "tools/protocols.txt").splitWhitespace:
    let sys = cap("find " & quoteShell(p) & " -name " & quoteShell(x & ".xml") & " | head -1")
    if sys.len > 0:
      echo x, ": the system's ", sys
      xml.add " " & quoteShell(sys)
    else:
      echo x, ": ours (not in wayland-protocols)"
      xml.add " " & quoteShell(here / "protocols" / x & ".xml")
    names.add " " & quoteShell(here / "protocols" / x & ".xml")
  nimRun(root / "tools/abi_wayland.nim", "--pkg " & quoteShell(here / "wl") & " --names-xml" & names & " --xml" & xml)

proc package() =
  odinBuild("-o:speed", "iris-terminal")
  let bin = here / "iris-terminal"
  let ver = version()
  if cap(quoteShell(bin) & " --version") != "iris-terminal " & ver:
    quit("the binary is not version " & ver, 1)
  let dist = here / "dist"
  removeDir dist
  let pkg = dist / "iris-terminal-x86_64"
  createDir pkg
  copyFile(bin, pkg / "iris-terminal")
  discard execShellCmd("strip " & quoteShell(pkg / "iris-terminal") & " 2>/dev/null")
  # the installer is a program too: compiled here, so the tarball needs no interpreter
  sh("nim c --hints:off --warnings:off -d:release --nimcache:" & quoteShell(getTempDir() / "iris-terminal-install") &
     " -o:" & quoteShell(pkg / "install") & " " & quoteShell(here / "packaging/install.nim"))
  let app = "io.github.tulip_labs.IrisTerminal"
  copyFile(here / "packaging" / app & ".desktop", pkg / app & ".desktop")
  copyFile(here / "packaging" / app & ".svg", pkg / app & ".svg")
  copyFile(here / "README.md", pkg / "README.md")
  copyFile(root / "LICENSE", pkg / "LICENSE")
  copyFile(here / "assets/DejaVuSansMono-LICENSE.txt", pkg / "THIRD_PARTY_NOTICES.txt")
  for f in ["install", "iris-terminal"]: setFilePermissions(pkg / f, {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead, fpGroupExec, fpOthersRead, fpOthersExec})
  sh("cd " & quoteShell(dist) & " && tar --owner=0 --group=0 --sort=name -czf iris-terminal-x86_64.tar.gz iris-terminal-x86_64 && " &
     "sha256sum iris-terminal-x86_64.tar.gz > SHA256SUMS && cat SHA256SUMS")
  sh("ls -l " & quoteShell(dist))

setCurrentDir here
useGccIfNoClang()
let what = if paramCount() > 0: paramStr(1) else: "dev"
case what
of "dev": odinBuild("-o:none -debug", "iris-terminal")
of "release": odinBuild("-o:speed", "iris-terminal")
of "test":
  sh("odin test term -out:term.test -o:none")
  removeFile "term.test"
of "check":
  sh("odin check src -vet")
  sh("odin check term -no-entry-point -vet")
of "gen": gen()
of "abi": abi()
of "package": package()
else: quit("usage: nim r terminal/build.nim [dev|release|test|check|gen|abi|package]", 2)
