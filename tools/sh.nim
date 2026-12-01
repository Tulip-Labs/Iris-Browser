## Helpers for the build programs: run a command, capture one, say what fails.
import std/[os, osproc, strutils]

proc sh*(cmd: string) =
  ## runs cmd (output shown); a failure stops the build with its status
  let code = execCmd(cmd)
  if code != 0: quit("failed (" & $code & "): " & cmd.splitLines[0], code)

proc cap*(cmd: string): string =
  ## cmd's output, trimmed; a failure stops the build
  let (o, code) = execCmdEx(cmd)
  if code != 0: quit("failed (" & $code & "): " & cmd & "\n" & o, code)
  o.strip

proc ok*(cmd: string): bool = execCmdEx(cmd).exitCode == 0

proc have*(tool: string): bool = findExe(tool).len > 0

proc useGccIfNoClang*() =
  ## Odin links with clang; gcc will do when there is none (ODIN_CLANG_PATH picks one)
  if getEnv("ODIN_CLANG_PATH").len == 0 and not have("clang"):
    putEnv("ODIN_CLANG_PATH", findExe("gcc"))

proc ldirs*(libs: string): string =
  ## the folders of the libraries, for the linker (pkg-config)
  let (o, code) = execCmdEx("pkg-config --libs-only-L " & libs & " 2>/dev/null")
  if code != 0: "" else: o.splitWhitespace.join(" ")

proc nimRun*(tool: string, args: string) =
  ## another Nim program of this repository (compiled once, cached)
  sh("nim r --hints:off --warnings:off " & quoteShell(tool) & " " & args)
