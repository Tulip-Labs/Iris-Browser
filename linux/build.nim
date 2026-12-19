## Iris for Linux: the Odin interface (linux/src), Falkon's engine (falkon/, C++ and Qt
## WebEngine, built with CMake) and the Rust core (core/). Wayland only, no GTK, no X11.
##   nim r linux/build.nim              a quick build of all three: ./iris, falkon/build/bin/iris-engine
##   nim r linux/build.nim release      optimised, as the Flatpak ships it
##   nim r linux/build.nim engine       the engine alone (CMake + Ninja in falkon/build)
##   nim r linux/build.nim test         the Odin tests and the core's
##   nim r linux/build.nim check        the C bindings and the Rust/Odin ABI against the real headers
##   nim r linux/build.nim check-types  type-check (odin check, no libraries)
##   nim r linux/build.nim tokens       design/tokens.edn into Odin and CSS (Clojure, through Babashka)
##   nim r linux/build.nim tools        the test driver (linux/tools/vinput): ./vinput
##   nim r linux/build.nim install DIR  release build into DIR/libexec/iris (the interface only;
##                                      the Flatpak builds and installs the engine as its own module)
##   nim r linux/build.nim gen          wl/protocols.odin from the system's protocol XML
## Needs Odin (dev-2026-11 or newer), a C compiler for linking, Rust (cargo), CMake, Ninja,
## extra-cmake-modules 6, Qt 6.4 or newer with WebEngine and Wayland, and the development
## files of wayland, wayland-egl, xkbcommon, EGL, GLES, HarfBuzz and fontconfig. At run
## time: sway (the private compositor). Babashka only for `tokens`.
import std/[os, strutils]
import ../tools/sh

const Libs = "harfbuzz fontconfig glib-2.0 gio-2.0 wayland-client wayland-egl wayland-cursor xkbcommon egl glesv2"
const AbiMods = "harfbuzz fontconfig glib-2.0 gio-unix-2.0 wayland-client wayland-egl wayland-cursor xkbcommon egl glesv2 libdrm"
const AbiHeaders = "hb.h fontconfig/fontconfig.h glib.h glib-object.h glib-unix.h gio/gio.h wayland-client.h wayland-egl.h wayland-cursor.h xkbcommon/xkbcommon.h EGL/egl.h EGL/eglext.h drm_fourcc.h"
let here = currentSourcePath().parentDir
let root = here.parentDir
let tools = root / "tools"
let core = absolutePath(getEnv("CORE_DIR", root / "core"))

proc buildCore() =
  # Iris's Rust core (adblock-rust and the store), a static library both the
  # interface and the engine link
  if getEnv("CORE_PREBUILT") != "1": sh("cd " & quoteShell(core) & " && cargo build --release --locked --lib")
  if not fileExists(core / "target/release/libiris_core.a"):
    quit(core & "/target/release/libiris_core.a is missing (cargo build --release in core/)", 2)

proc buildEngine(release: bool) =
  let src = root / "falkon"
  let b = getEnv("ENGINE_BUILD_DIR", src / "build")
  if not fileExists(b / "build.ninja"):
    sh("cmake -S " & quoteShell(src) & " -B " & quoteShell(b) & " -G Ninja -DCMAKE_BUILD_TYPE=" &
       (if release: "Release" else: "RelWithDebInfo") & " -DIRIS_CORE_LIB=" & quoteShell(core / "target/release/libiris_core.a"))
  sh("cmake --build " & quoteShell(b) & " --target iris-engine")

proc build(opt, outName: string, test = false) =
  buildCore()
  let extra = "-L" & core & "/target/release -pthread"
  let flags = "-collection:iris=. -extra-linker-flags:" &
              quoteShell(ldirs(Libs) & " " & extra & " -Wl,--as-needed")
  if test:
    sh("odin test src " & flags & " " & getEnv("IRIS_TEST_FLAGS", "-o:none"))
    sh("cd " & quoteShell(core) & " && cargo test --release --locked --lib")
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
  let p = cap("pkg-config --variable=pkgdatadir wayland-protocols")
  var xml = ""
  for x in readFile("tools/protocols.txt").splitWhitespace: xml.add " " & quoteShell(p / x & ".xml")
  nimRun(tools / "abi_wayland.nim", "--pkg " & quoteShell(here / "wl") & " --names-odin " & quoteShell(here / "wl/protocols.odin") & " --xml" & xml)
  # the Rust core's exports against the Odin bindings of them (Rust is the source: no C header)
  nimRun(tools / "abi_rust.nim", quoteShell(root / "core/src") & " " & quoteShell(here / "src/core_ffi.odin") & " " & quoteShell(root / "falkon/iris/iris_core.h"))

setCurrentDir here
let what = if paramCount() > 0: paramStr(1) else: "dev"
case what
of "check-types":
  sh("odin check src -collection:iris=.")
  sh("odin check tools/vinput -collection:iris=.")
of "check":
  useGccIfNoClang()
  checkAbi()
of "tokens":
  sh("bb " & quoteShell(root / "design/tokens.clj"))
of "gen":
  let p = cap("pkg-config --variable=pkgdatadir wayland-protocols")
  let w = cap("pkg-config --variable=pkgdatadir wayland-scanner")
  var files = quoteShell(w / "wayland.xml")
  for x in readFile("tools/protocols.txt").splitWhitespace: files.add " " & quoteShell(p / x & ".xml")
  nimRun(tools / "gen_wayland.nim", quoteShell(here / "wl/protocols.odin") & " " & files)
of "engine":
  buildCore()
  buildEngine(false)
of "tools":
  useGccIfNoClang()
  sh("odin build tools/vinput -collection:iris=. -o:speed -out:vinput -extra-linker-flags:" & quoteShell(ldirs("wayland-client xkbcommon") & " -Wl,--as-needed"))
else:
  useGccIfNoClang()
  case what
  of "dev":
    build("-o:none -debug", "iris")
    buildEngine(false)
  of "release":
    build("-o:speed", "iris")
    buildEngine(true)
  of "test": build("", "", test = true)
  of "install":
    if paramCount() < 2: quit("usage: nim r linux/build.nim install DIR", 2)
    build("-o:speed", "iris")
    sh("install -Dm755 iris " & quoteShell(paramStr(2) / "libexec/iris"))
    for f in walkFiles("resources/fonts/*"):
      sh("install -Dm644 " & quoteShell(f) & " " & quoteShell(paramStr(2) / "share/iris/fonts" / extractFilename(f)))
  else: quit("usage: nim r linux/build.nim [dev|release|engine|test|check|check-types|tokens|tools|install DIR|gen]", 2)
