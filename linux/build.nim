## Iris (Chromium) for Linux: Odin, Wayland, EGL/GLES and CEF (no GTK, no X11).
##   nim r linux/build.nim              a quick build for working on it: ./iris
##   nim r linux/build.nim release      the optimised build, as the Flatpak ships it
##   nim r linux/build.nim test         the tests
##                                      (IRIS_TEST_FLAGS: the flags for odin test, default -o:none)
##   nim r linux/build.nim check        the hand-written C bindings against the real headers
##                                      (and, with CEF_DIR, the CEF bindings)
##   nim r linux/build.nim check-types  type-check (odin check, no libraries)
##   nim r linux/build.nim gecko        the Gecko (Zen/Firefox) page engine instead of CEF: ./iris-gecko
##                                      (no CEF_DIR; IRIS_ENGINE=gecko does the same for dev|release|test)
##   nim r linux/build.nim gecko-tools  the test drivers (linux/tools/vinput.odin): ./vinput
##   nim r linux/build.nim install DIR  release build into DIR/libexec/iris
##   nim r linux/build.nim gen          wl/protocols.odin from the system's protocol XML
##   nim r linux/build.nim bind         the CEF and libsoup bindings (CEF_DIR for CEF's)
##   nim r linux/build.nim shield       src/shield-domains.txt.gz from the blocklists
## Needs Odin (dev-2026-11 or newer), a C compiler for linking (gcc or clang;
## ODIN_CLANG_PATH picks it), Rust (cargo: ../core is built first, CORE_PREBUILT=1
## when it was), the development files of libsoup 3, wayland, wayland-egl,
## xkbcommon, EGL and GLES, and CEF: CEF_DIR is the CEF binary distribution
## (its Release/ has libcef.so) and CEF_RPATH where libcef.so is at run time
## (default /app/lib/iris-cef, as the Flatpak installs it).
import std/[os, strutils]
import ../tools/sh

const Libs = "harfbuzz fontconfig libsoup-3.0 glib-2.0 gio-2.0 wayland-client wayland-egl wayland-cursor xkbcommon egl glesv2"
const AbiMods = "harfbuzz fontconfig libsoup-3.0 glib-2.0 gio-unix-2.0 wayland-client wayland-egl wayland-cursor xkbcommon egl glesv2 libdrm"
const AbiHeaders = "hb.h fontconfig/fontconfig.h libsoup/soup.h glib.h glib-object.h glib-unix.h gio/gio.h wayland-client.h wayland-egl.h wayland-cursor.h xkbcommon/xkbcommon.h EGL/egl.h EGL/eglext.h drm_fourcc.h"
# the headers and flags the CEF bindings are generated from and checked against
# (API 15600 is CEF 156's frozen C API; src/cef_engine.odin passes it to cef_api_hash)
const CefHeaders = "include/capi/cef_app_capi.h include/capi/cef_browser_capi.h include/capi/cef_client_capi.h include/capi/cef_request_context_capi.h include/capi/cef_render_process_handler_capi.h include/capi/cef_browser_process_handler_capi.h include/capi/cef_download_handler_capi.h include/capi/cef_image_capi.h include/capi/cef_process_message_capi.h include/capi/cef_values_capi.h include/capi/cef_menu_model_capi.h include/capi/cef_request_capi.h include/cef_api_hash.h include/internal/cef_string_types.h"

let here = currentSourcePath().parentDir
let root = here.parentDir
let tools = root / "tools"

proc cefDir(): string =
  result = getEnv("CEF_DIR")
  if result.len == 0: quit("CEF_DIR is not set", 2)

proc cefFlags(): string = "-I" & cefDir() & " " & getEnv("CEF_CFLAGS") & " -DCEF_API_VERSION=15600"

proc geckoOn(): bool = getEnv("IRIS_ENGINE") == "gecko"

proc build(opt, outName: string, test = false) =
  let cef = getEnv("CEF_DIR")
  let gecko = geckoOn()
  if not gecko and (cef.len == 0 or not fileExists(cef / "Release/libcef.so")): quit("CEF_DIR is needed (with Release/libcef.so)", 2)
  let rpath = getEnv("CEF_RPATH", "/app/lib/iris-cef")
  # Iris's Rust core (../core: adblock-rust and the chat store), a static library
  let core = absolutePath(getEnv("CORE_DIR", root / "core"))
  if getEnv("CORE_PREBUILT") != "1": sh("cd " & quoteShell(core) & " && cargo build --release --locked")
  if not fileExists(core / "target/release/libiris_core.a"):
    quit(core & "/target/release/libiris_core.a is missing (cargo build --release in core/)", 2)
  let extra = (if gecko: "" else: "-L" & cef & "/Release -Wl,-rpath," & rpath & " ") & "-L" & core & "/target/release -pthread"
  let engine = if gecko: " -define:IRIS_ENGINE_GECKO=true" else: ""
  let flags = "-collection:iris=. -define:IRIS_CEF_DIR=" & rpath & engine & " -extra-linker-flags:" &
              quoteShell(ldirs(Libs) & " " & extra & " -Wl,--as-needed")
  if test: sh("odin test src " & flags & " " & getEnv("IRIS_TEST_FLAGS", "-o:none"))
  else: sh("odin build src " & flags & " " & opt & " -out:" & outName)

proc checkCef() =
  # the CEF bindings against the real CEF headers: each function's parameters and
  # result, each struct's size and field offsets
  # the Rust core's exports against the Odin bindings of them (Rust is the source: no C header)
  nimRun(tools / "abi_rust.nim", quoteShell(root / "core/src") & " " & quoteShell(here / "src/core_ffi.odin"))
  nimRun(tools / "abi_check.nim", "--headers " & quoteShell(CefHeaders) & " --cflags " & quoteShell(cefFlags()) &
         " --import iris=" & quoteShell(here / "src") & " src/cef_capi.odin src/cef_gen.odin")

proc checkAbi() =
  let mods = cap("pkg-config --cflags " & AbiMods)
  var files = ""
  for f in walkFiles("src/*.odin"):
    let n = extractFilename(f)
    if not n.startsWith("cef_") and n != "core_ffi.odin": files.add " " & f   # (core_ffi: abi_rust)
  for f in walkFiles("plat/*.odin"): files.add " " & f
  files.add " wl/client.odin"
  let imports = " --import iris=" & quoteShell(here / "src") & " --import wl=" & quoteShell(here / "wl") & " --import plat=" & quoteShell(here / "plat")
  nimRun(tools / "abi_check.nim", "--headers " & quoteShell(AbiHeaders) & " --cflags " & quoteShell(mods) & imports & files)
  # the Wayland tables against wayland-scanner's
  let p = cap("pkg-config --variable=pkgdatadir wayland-protocols")
  var xml = ""
  for x in readFile("tools/protocols.txt").splitWhitespace: xml.add " " & quoteShell(p / x & ".xml")
  nimRun(tools / "abi_wayland.nim", "--pkg " & quoteShell(here / "wl") & " --names-odin " & quoteShell(here / "wl/protocols.odin") & " --xml" & xml)
  if getEnv("CEF_DIR").len > 0: checkCef()
  else: echo "(the CEF bindings: set CEF_DIR to check them too)"

proc bindSoup() =
  nimRun(tools / "bind.nim", quoteShell(here / "src/soup_gen.odin") & " soup-3.0 " & quoteShell(here / "tools/soup.txt") &
         " --headers libsoup/soup.h --cflags " & quoteShell(cap("pkg-config --cflags libsoup-3.0")))

proc bindCef() =
  # src/cef_capi.odin (structs, enums) and src/cef_gen.odin (functions) from the CEF headers.
  # CEF_DIR: a CEF binary distribution (its include/ has capi/), or a chromiumembedded/cef
  # checkout whose include/capi was generated. CEF_CFLAGS: extra flags (-I...).
  nimRun(tools / "bind_structs.nim", quoteShell(here / "src/cef_capi.odin") & " " & quoteShell(here / "tools/cef_structs.txt") &
         " --headers " & quoteShell(CefHeaders) & " --cflags " & quoteShell(cefFlags()))
  var have = "cef_string_t"
  for l in lines(here / "src/cef_capi.odin"):
    if l.endsWith(" :: struct {") and l.startsWith("cef_"): have.add " " & l.split(' ')[0]
  nimRun(tools / "bind.nim", quoteShell(here / "src/cef_gen.odin") & " cef " & quoteShell(here / "tools/cef.txt") &
         " --have " & quoteShell(have) & " --headers " & quoteShell(CefHeaders) & " --cflags " & quoteShell(cefFlags()))

setCurrentDir here
let what = if paramCount() > 0: paramStr(1) else: "dev"
case what
of "check-types":
  sh("odin check src -collection:iris=.")
  sh("odin check src -collection:iris=. -define:IRIS_ENGINE_GECKO=true")
  sh("odin check tools/vinput -collection:iris=.")
of "check":
  useGccIfNoClang()
  checkAbi()
of "gen":
  let p = cap("pkg-config --variable=pkgdatadir wayland-protocols")
  let w = cap("pkg-config --variable=pkgdatadir wayland-scanner")
  var files = quoteShell(w / "wayland.xml")
  for x in readFile("tools/protocols.txt").splitWhitespace: files.add " " & quoteShell(p / x & ".xml")
  nimRun(tools / "gen_wayland.nim", quoteShell(here / "wl/protocols.odin") & " " & files)
of "bind":
  bindSoup()
  if getEnv("CEF_DIR").len > 0: bindCef()
of "shield": nimRun(tools / "shield_domains.nim", "")
of "gecko-tools":
  useGccIfNoClang()
  sh("odin build tools/vinput -collection:iris=. -o:speed -out:vinput -extra-linker-flags:" & quoteShell(ldirs("wayland-client xkbcommon") & " -Wl,--as-needed"))
else:
  useGccIfNoClang()
  case what
  of "gecko":
    putEnv("IRIS_ENGINE", "gecko")
    build("-o:speed", "iris-gecko")
  of "dev": build("-o:none -debug", "iris")
  of "release": build("-o:speed", "iris")
  of "test": build("", "", test = true)
  of "install":
    if paramCount() < 2: quit("usage: nim r linux/build.nim install DIR", 2)
    build("-o:speed", "iris")
    sh("install -Dm755 iris " & quoteShell(paramStr(2) / "libexec/iris"))
  else: quit("usage: [CEF_DIR=...] nim r linux/build.nim [dev|release|test|check|check-types|gecko|gecko-tools|install DIR|gen|bind|shield]", 2)
