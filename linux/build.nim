## Iris for Linux: Odin, Wayland and EGL/GLES, with Firefox (or Zen) as the page engine (no GTK, no X11).
##   nim r linux/build.nim              a quick build for working on it: ./iris
##   nim r linux/build.nim release      the optimised build, as the Flatpak ships it
##   nim r linux/build.nim test         the tests (src, voice, and cft: fetching the engine)
##                                      (IRIS_TEST_FLAGS: the flags for odin test, default -o:none)
##   nim r linux/build.nim check        the hand-written C bindings against the real headers
##   nim r linux/build.nim check-types  type-check (odin check, no libraries)
##   nim r linux/build.nim tools        the test drivers (linux/tools/vinput): ./vinput
##   nim r linux/build.nim install DIR  release build into DIR/libexec/iris
##   nim r linux/build.nim gen          wl/protocols.odin from the system's protocol XML
##   nim r linux/build.nim bind         the libsoup bindings
##   nim r linux/build.nim shield       src/shield-domains.txt.gz from the blocklists
## Needs Odin (dev-2026-11 or newer), a C compiler for linking (gcc or clang;
## ODIN_CLANG_PATH picks it), Rust (cargo: ../core is built first, CORE_PREBUILT=1
## when it was), and the development files of libsoup 3, wayland, wayland-egl,
## xkbcommon, EGL and GLES. At run time: sway (the private compositor) and
## Firefox or Zen (IRIS_GECKO_BIN names it; the Flatpak bundles both).
import std/[os, strutils]
import ../tools/sh

const Libs = "harfbuzz fontconfig libsoup-3.0 glib-2.0 gio-2.0 wayland-client wayland-egl wayland-cursor xkbcommon egl glesv2"
const AbiMods = "harfbuzz fontconfig libsoup-3.0 glib-2.0 gio-unix-2.0 wayland-client wayland-egl wayland-cursor xkbcommon egl glesv2 libdrm"
const AbiHeaders = "hb.h fontconfig/fontconfig.h libsoup/soup.h glib.h glib-object.h glib-unix.h gio/gio.h wayland-client.h wayland-egl.h wayland-cursor.h xkbcommon/xkbcommon.h EGL/egl.h EGL/eglext.h drm_fourcc.h"
let here = currentSourcePath().parentDir
let root = here.parentDir
let tools = root / "tools"

proc build(opt, outName: string, test = false) =
  # Iris's Rust core (../core: adblock-rust and the chat store), a static library
  let core = absolutePath(getEnv("CORE_DIR", root / "core"))
  if getEnv("CORE_PREBUILT") != "1": sh("cd " & quoteShell(core) & " && cargo build --release --locked")
  if not fileExists(core / "target/release/libiris_core.a"):
    quit(core & "/target/release/libiris_core.a is missing (cargo build --release in core/)", 2)
  let extra = "-L" & core & "/target/release -pthread"
  let flags = "-collection:iris=. -extra-linker-flags:" &
              quoteShell(ldirs(Libs) & " " & extra & " -Wl,--as-needed")
  if test:
    sh("odin test src " & flags & " " & getEnv("IRIS_TEST_FLAGS", "-o:none"))
    # voice has no window or library in it (it loads its runtimes with dlopen): its own tests
    sh("odin test voice " & getEnv("IRIS_TEST_FLAGS", "-o:none"))
    # cft (fetching the engine) has no window or library either: its own tests, with a fake server
    sh("odin test cft " & getEnv("IRIS_TEST_FLAGS", "-o:none"))
  else: sh("odin build src " & flags & " " & opt & " -out:" & outName)

proc checkAbi() =
  let mods = cap("pkg-config --cflags " & AbiMods)
  var files = ""
  for f in walkFiles("src/*.odin"):
    let n = extractFilename(f)
    if n != "core_ffi.odin": files.add " " & f   # (core_ffi: abi_rust)
  for f in walkFiles("plat/*.odin"): files.add " " & f
  files.add " wl/client.odin"
  let imports = " --import iris=" & quoteShell(here / "src") & " --import wl=" & quoteShell(here / "wl") & " --import plat=" & quoteShell(here / "plat")
  nimRun(tools / "abi_check.nim", "--headers " & quoteShell(AbiHeaders) & " --cflags " & quoteShell(mods) & imports & files)
  # the Wayland tables against wayland-scanner's
  let p = cap("pkg-config --variable=pkgdatadir wayland-protocols")
  var xml = ""
  for x in readFile("tools/protocols.txt").splitWhitespace: xml.add " " & quoteShell(p / x & ".xml")
  nimRun(tools / "abi_wayland.nim", "--pkg " & quoteShell(here / "wl") & " --names-odin " & quoteShell(here / "wl/protocols.odin") & " --xml" & xml)
  # the Rust core's exports against the Odin bindings of them (Rust is the source: no C header)
  nimRun(tools / "abi_rust.nim", quoteShell(root / "core/src") & " " & quoteShell(here / "src/core_ffi.odin"))

proc bindSoup() =
  nimRun(tools / "bind.nim", quoteShell(here / "src/soup_gen.odin") & " soup-3.0 " & quoteShell(here / "tools/soup.txt") &
         " --headers libsoup/soup.h --cflags " & quoteShell(cap("pkg-config --cflags libsoup-3.0")))

setCurrentDir here
let what = if paramCount() > 0: paramStr(1) else: "dev"
case what
of "check-types":
  sh("odin check src -collection:iris=.")
  sh("odin check tools/vinput -collection:iris=.")
  sh("odin check voice -no-entry-point")
  sh("odin check cft -no-entry-point")
  sh("odin check voice/check")
of "check":
  useGccIfNoClang()
  checkAbi()
of "gen":
  let p = cap("pkg-config --variable=pkgdatadir wayland-protocols")
  let w = cap("pkg-config --variable=pkgdatadir wayland-scanner")
  var files = quoteShell(w / "wayland.xml")
  for x in readFile("tools/protocols.txt").splitWhitespace: files.add " " & quoteShell(p / x & ".xml")
  nimRun(tools / "gen_wayland.nim", quoteShell(here / "wl/protocols.odin") & " " & files)
of "bind": bindSoup()
of "shield": nimRun(tools / "shield_domains.nim", "")
of "tools":
  useGccIfNoClang()
  sh("odin build tools/vinput -collection:iris=. -o:speed -out:vinput -extra-linker-flags:" & quoteShell(ldirs("wayland-client xkbcommon") & " -Wl,--as-needed"))
else:
  useGccIfNoClang()
  case what
  of "dev": build("-o:none -debug", "iris")
  of "release": build("-o:speed", "iris")
  of "test": build("", "", test = true)
  of "install":
    if paramCount() < 2: quit("usage: nim r linux/build.nim install DIR", 2)
    build("-o:speed", "iris")
    sh("install -Dm755 iris " & quoteShell(paramStr(2) / "libexec/iris"))
  else: quit("usage: nim r linux/build.nim [dev|release|test|check|check-types|tools|install DIR|gen|bind|shield]", 2)
