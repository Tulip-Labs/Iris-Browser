## Fetches what Iris's voice needs, once, into Iris's data folder. Iris never
## downloads these itself (nothing of voice touches the network: PRIVACY.md);
## this program is the one place that does, and only when you run it.
##
##   nim r tools/voice_models.nim [DIR]
##
## DIR is where Iris looks: $IRIS_VOICE_DIR, else models/voice in its data
## folder ($XDG_DATA_HOME/models/voice; for the Flatpak that is
## ~/.var/app/io.github.tulip_labs.Iris.Cef/data/models/voice).
##
## What it puts there (about 180 MB; it needs curl and tar):
##   lib/libmoonshine.so, lib/libonnxruntime.so.1
##        Moonshine Voice's library, MIT, from github.com/moonshine-ai/moonshine
##        (release v0.1.6, a pinned checksum)
##   stt/tiny-streaming-en/
##        Moonshine tiny, streaming, English: the speech recogniser (MIT)
##   tts/
##        Kokoro 82M (Apache 2.0) with its US English voice af_heart, and the
##        pronunciation files for it
## The model files are named, sized and checksummed by the library's own
## manifests (moonshine_get_stt_dependencies, moonshine_get_tts_dependencies),
## so what is fetched is whatever that release of the library asks for, from
## download.moonshine.ai; each file's size and CRC32C are checked.
import std/[base64, dynlib, json, os, osproc, strutils]

const
  Release = "v0.1.6"
  SttArch = "2" # MOONSHINE_MODEL_ARCH_TINY_STREAMING
  SttName = "tiny-streaming-en"
  TtsLanguage = "en_us"
  TtsVoice = "kokoro_af_heart"
  # the library's tarball, by machine: its SHA-256 (empty: not pinned for that machine, the sum is shown)
  LibX64Sha256 = "0e6074838d47f174b0188533f1819d502f376e77dccb771df5c09380737b76ec"
  LibArm64Sha256 = ""

type
  Option = object
    name, value: cstring
  GetDeps = proc(language: cstring, options: ptr Option, n: uint64, outJson: ptr cstring): int32 {.cdecl.}
  FreeBuffer = proc(p: pointer) {.cdecl.}

proc die(msg: string) =
  stderr.writeLine "voice_models: " & msg
  quit(1)

proc run(cmd: string) =
  if execCmd(cmd) != 0: die "failed: " & cmd

# ---------------------------------------------------------------- integrity

var crcTable: array[256, uint32]
for i in 0 ..< 256:
  var c = uint32(i)
  for _ in 0 ..< 8:
    c = if (c and 1) != 0: (c shr 1) xor 0x82F63B78'u32 else: c shr 1
  crcTable[i] = c

proc crc32c(path: string): string =
  ## the base64 of the file's CRC32C, big-endian: the form the manifests give
  var crc = 0xFFFFFFFF'u32
  var f = open(path, fmRead)
  defer: close(f)
  var buf = newSeq[byte](1 shl 20)
  while true:
    let n = f.readBytes(buf, 0, buf.len)
    if n == 0: break
    for i in 0 ..< n: crc = crcTable[int((crc xor buf[i].uint32) and 0xFF)] xor (crc shr 8)
  crc = crc xor 0xFFFFFFFF'u32
  encode([char(crc shr 24), char((crc shr 16) and 0xFF), char((crc shr 8) and 0xFF), char(crc and 0xFF)])

proc fileOk(path: string, size: int64, crc: string): bool =
  if not fileExists(path): return false
  if size >= 0 and getFileSize(path) != size: return false
  if crc.len > 0 and crc32c(path) != crc: return false
  true

proc fetch(url, dest: string) =
  createDir(parentDir(dest))
  let part = dest & ".part"
  run "curl -fL# --retry 3 --connect-timeout 30 -C - -o " & quoteShell(part) & " " & quoteShell(url)
  moveFile(part, dest)

# ---------------------------------------------------------------- the library

proc machine(): string =
  when hostCPU == "amd64": "x86_64"
  elif hostCPU == "arm64": "arm64"
  else: ""

proc installLibrary(dir: string) =
  if fileExists(dir / "lib/libmoonshine.so") and fileExists(dir / "lib/libonnxruntime.so.1"):
    echo "library: already there"
    return
  let m = machine()
  if m.len == 0: die "Moonshine Voice has no Linux build for this machine (" & hostCPU & ")"
  let name = "moonshine-voice-linux-" & m
  let cache = dir / "cache"
  createDir(cache)
  let tarball = cache / (name & ".tar.gz")
  fetch("https://github.com/moonshine-ai/moonshine/releases/download/" & Release & "/" & name & ".tar.gz", tarball)
  let sum = execProcess("sha256sum " & quoteShell(tarball)).splitWhitespace()[0]
  let pinned = if m == "x86_64": LibX64Sha256 else: LibArm64Sha256
  if pinned.len > 0 and sum != pinned:
    removeFile(tarball)
    die "the library's checksum is " & sum & ", not the pinned " & pinned
  echo "library: sha256 ", sum, (if pinned.len > 0: " (as pinned)" else: " (not pinned)")
  let unpack = cache / "unpacked"
  removeDir(unpack)
  createDir(unpack)
  run "tar -xzf " & quoteShell(tarball) & " -C " & quoteShell(unpack) & " --strip-components=1"
  createDir(dir / "lib")
  for f in walkFiles(unpack / "lib/*"):
    copyFile(f, dir / "lib" / extractFilename(f))
  removeDir(unpack)
  removeFile(tarball)
  if not fileExists(dir / "lib/libmoonshine.so"): die "the archive has no lib/libmoonshine.so"

# ---------------------------------------------------------------- the models

proc manifest(lib: LibHandle, symbol, language: string, options: openArray[(string, string)]): JsonNode =
  let fn = cast[GetDeps](symAddr(lib, symbol))
  let free = cast[FreeBuffer](symAddr(lib, "moonshine_free_buffer"))
  if fn == nil or free == nil: die "this library has no " & symbol
  var opts: seq[Option]
  for (k, v) in options: opts.add Option(name: k.cstring, value: v.cstring)
  var res: cstring
  let e = fn(language.cstring, (if opts.len > 0: addr opts[0] else: nil), uint64(opts.len), addr res)
  if e < 0 or res == nil: die symbol & " failed (" & $e & ")"
  result = parseJson($res)
  free(cast[pointer](res))

proc fetchGroups(m: JsonNode, root: string, flat: bool) =
  ## every file of a manifest into root (flat: by its name alone; else by the
  ## path it has, skipping the labels that are not paths)
  for g in m["groups"]:
    let base = g.getOrDefault("base_url").getStr
    for f in g["files"]:
      let name = f["name"].getStr
      if not flat and '/' notin name: continue
      var url = f.getOrDefault("url").getStr
      if url.len == 0: url = base.strip(chars = {'/'}, leading = false) & "/" & name
      let sz = f.getOrDefault("size")
      let size = if sz != nil and sz.kind == JInt: sz.getBiggestInt else: -1'i64
      let crc = if f.getOrDefault("checksum_type").getStr == "crc32c": f.getOrDefault("checksum").getStr else: ""
      let dest = root / name
      if fileOk(dest, size, crc):
        echo "have  ", name
        continue
      echo "fetch ", name
      fetch(url, dest)
      if not fileOk(dest, size, crc):
        removeFile(dest)
        die name & " does not match its size or checksum"

proc main() =
  var dir = if paramCount() > 0: paramStr(1) else: getEnv("IRIS_VOICE_DIR")
  if dir.len == 0:
    dir = getEnv("XDG_DATA_HOME", getHomeDir() / ".local/share") / "models/voice"
  dir = absolutePath(dir)
  createDir(dir)
  echo "Iris voice, into ", dir
  installLibrary(dir)
  let lib = loadLib(dir / "lib/libmoonshine.so")
  if lib == nil: die "cannot load " & dir / "lib/libmoonshine.so"
  let stt = manifest(lib, "moonshine_get_stt_dependencies", "en", {"model_arch": SttArch})
  fetchGroups(stt, dir / "stt" / SttName, flat = true)
  let tts = manifest(lib, "moonshine_get_tts_dependencies", TtsLanguage, {"voice": TtsVoice, "g2p_root": dir / "tts"})
  fetchGroups(tts, dir / "tts", flat = false)
  removeDir(dir / "cache")
  echo "Done. Press the mic beside Iris's input."

main()
