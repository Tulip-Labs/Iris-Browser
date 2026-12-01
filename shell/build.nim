## Iris Shell for niri: Odin, Wayland and EGL/GLES (no GTK, no X11, no GLib).
##   nim r shell/build.nim              a quick build for working on it: ./iris-shell
##   nim r shell/build.nim release      the optimised build
##   nim r shell/build.nim test         the tests (the logic: niri's events, colours, KDL, setup)
##   nim r shell/build.nim check        odin check, with vet (no libraries needed)
##   nim r shell/build.nim gen          wl/protocols_shell.odin from protocols/*.xml
##   nim r shell/build.nim abi          the hand-written Wayland tables against wayland-scanner's
##   nim r shell/build.nim package      release build, then dist/iris-shell-x86_64.tar.gz and SHA256SUMS
## Needs Odin (dev-2026-11 or newer), a C compiler for linking (gcc or clang;
## ODIN_CLANG_PATH picks it) and the development files of wayland,
## wayland-egl, EGL and GLES.
import std/[os, strutils]
import ../tools/sh

const Libs = "wayland-client wayland-egl egl glesv2"
let here = currentSourcePath().parentDir
let root = here.parentDir

proc odinBuild(opt, outName: string) =
  let l = ldirs(Libs)
  sh("odin build " & quoteShell(here / "src") & " -extra-linker-flags:" & quoteShell(l & " -Wl,--as-needed") &
     " " & opt & " -out:" & quoteShell(here / outName))

proc gen() =
  var files = ""
  for x in readFile(here / "tools/protocols.txt").splitWhitespace: files.add " " & quoteShell(here / "protocols" / x & ".xml")
  nimRun(root / "tools/gen_wayland.nim", "--extern wl_surface,wl_output,wl_buffer,wl_pointer,xdg_popup --init _init_types_shell " &
         quoteShell(here / "wl/protocols_shell.odin") & files)

proc abi() =
  # xdg_popup (the layer surface's get_popup) lives in xdg-shell; the ext-* protocols
  # are compared with the copy in the system's wayland-protocols (so a slip in the XML
  # copied here shows up); wlr-layer-shell is not part of wayland-protocols, so its own XML is used
  let p = cap("pkg-config --variable=pkgdatadir wayland-protocols")
  var xml = " " & quoteShell(p / "stable/xdg-shell/xdg-shell.xml")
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
  odinBuild("-o:speed", "iris-shell")
  let bin = here / "iris-shell"
  let ver = cap("sed -n 's/^VERSION :: \"\\(.*\\)\"$/\\1/p' " & quoteShell(here / "src/version.odin"))
  if cap(quoteShell(bin) & " --version") != "iris-shell " & ver:
    quit("the binary is not version " & ver, 1)
  let dist = here / "dist"
  removeDir dist
  let pkg = dist / "iris-shell-x86_64"
  createDir pkg
  copyFile(bin, pkg / "iris-shell")
  discard execShellCmd("strip " & quoteShell(pkg / "iris-shell") & " 2>/dev/null")
  # the installer is a program too: compiled here, so the tarball needs no interpreter
  sh("nim c --hints:off --warnings:off -d:release --nimcache:" & quoteShell(getTempDir() / "iris-shell-install") &
     " -o:" & quoteShell(pkg / "install") & " " & quoteShell(here / "packaging/install.nim"))
  copyFile(here / "README.md", pkg / "README.md")
  copyFile(root / "LICENSE", pkg / "LICENSE")
  for f in ["install", "iris-shell"]: setFilePermissions(pkg / f, {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead, fpGroupExec, fpOthersRead, fpOthersExec})
  sh("cd " & quoteShell(dist) & " && tar --owner=0 --group=0 --sort=name -czf iris-shell-x86_64.tar.gz iris-shell-x86_64 && " &
     "sha256sum iris-shell-x86_64.tar.gz > SHA256SUMS && cat SHA256SUMS")
  sh("ls -l " & quoteShell(dist))

setCurrentDir here
useGccIfNoClang()
let what = if paramCount() > 0: paramStr(1) else: "dev"
case what
of "dev": odinBuild("-o:none -debug", "iris-shell")
of "release": odinBuild("-o:speed", "iris-shell")
of "test":
  sh("odin test logic -out:logic.test -o:none")
  removeFile "logic.test"
of "check":
  sh("odin check src -vet")
  sh("odin check logic -no-entry-point -vet")
of "gen": gen()
of "abi": abi()
of "package": package()
else: quit("usage: nim r shell/build.nim [dev|release|test|check|gen|abi|package]", 2)
