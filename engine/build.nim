## build.nim: builds the engine's four parts and the tests.
##
##   nim r engine/build.nim libs      libprocman.so (Odin), libgateway.so (Rust), engine-parser (Mojo, if mojo is found)
##   nim r engine/build.nim engine    the engine binary (needs libs first)
##   nim r engine/build.nim tests     the test programs
##   nim r engine/build.nim all
##   nim r engine/build.nim unit      the unit tests of the pool, the queue and the job file
## Output goes to engine/out/.
import std/[os, strutils, osproc]

let root = currentSourcePath().parentDir
let outDir = root / "out"

proc sh(cmd: string) =
  echo "$ " & cmd
  let code = execCmd(cmd)
  if code != 0: quit("failed (" & $code & "): " & cmd, code)

proc have(tool: string): bool = findExe(tool).len > 0

proc libs() =
  createDir(outDir)
  sh("odin build " & quoteShell(root) & " -build-mode:shared -out:" & quoteShell(outDir / "libprocman.so") & " -vet")
  sh("cargo build --release --manifest-path " & quoteShell(root / "gateway" / "Cargo.toml") & " --target-dir " & quoteShell(outDir / "cargo"))
  copyFile(outDir / "cargo" / "release" / "libgateway.so", outDir / "libgateway.so")
  copyFile(outDir / "cargo" / "release" / "ringbench", outDir / "ringbench")
  let mojo = if have("mojo"): "mojo" elif fileExists("/opt/mojo/bin/mojo"): "/opt/mojo/bin/mojo" else: ""
  if mojo.len > 0: sh(mojo & " build --target-cpu x86-64-v2 " & quoteShell(root / "parser.mojo") & " -o " & quoteShell(outDir / "engine-parser"))
  else: echo "mojo not found: the engine runs with std/json (no engine-parser)"

proc engine() =
  createDir(outDir)
  # libprocman and libgateway sit next to the binary; the rpath finds them there
  sh("nim c --hints:off --warnings:off --threads:on --mm:orc -d:release -o:" & quoteShell(outDir / "engine") & " --passL:\"-L" & outDir & " -lprocman -lgateway -Wl,-rpath,'\\$ORIGIN'\" " & quoteShell(root / "main.nim"))

proc tests() =
  createDir(outDir)
  for t in ["pagesrv", "harness", "sink", "report", "ring_reader"]:
    sh("nim c --hints:off --warnings:off --threads:on --mm:orc -d:release -o:" & quoteShell(outDir / t) & " " & quoteShell(root / "tests" / (t & ".nim")))

  sh("odin build " & quoteShell(root / "ringtest") & " -out:" & quoteShell(outDir / "ring_writer") & " -vet")

proc unit() =
  for t in ["pool_test", "queue_test"]:
    sh("nim c --hints:off --warnings:off --threads:on --mm:orc -r -o:" & quoteShell(getTempDir() / t) & " " & quoteShell(root / "tests" / (t & ".nim")))

case (if paramCount() > 0: paramStr(1) else: "all")
of "libs": libs()
of "engine": engine()
of "tests": tests()
of "unit": unit()
of "all":
  libs(); engine(); tests()
else: quit("libs | engine | tests | unit | all", 2)
