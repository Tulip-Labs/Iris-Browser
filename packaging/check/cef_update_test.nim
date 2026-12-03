## Tests of cef_update.nim, on a copy of the files it rewrites. Run from
## anywhere: nim r packaging/check/cef_update_test.nim
import std/[json, os, strutils, tables, unittest]
import cef_update
import ../../tools/repocheck

const Old = "156.0.32+g3d1f4ab+chromium-156.0.8078.109"
let sha1 = "a".repeat(40)
let root = currentSourcePath().parentDir.parentDir.parentDir

proc entry(v: string, channel = "stable", sha1 = "a".repeat(40), kind = "minimal"): JsonNode =
  %*{"cef_version": v, "channel": channel, "files": [
    {"type": kind, "name": "cef_binary_" & v & "_linux64_" & kind & ".tar.bz2", "sha1": sha1},
    {"type": "client", "name": "cef_binary_" & v & "_linux64_client.tar.bz2", "sha1": "b".repeat(40)}]}

var d: string

proc setup() =
  d = getTempDir() / ("cef-update-test-" & $getCurrentProcessId())
  removeDir d
  for rel in ["packaging/cef_version.lock", "packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml", "packaging/flatpak/README.md",
              "linux/src/version_cef.odin", "packaging/release-notes-cef.md",
              "packaging/linux/io.github.tulip_labs.Iris.metainfo.xml"]:
    createDir (d / rel).parentDir
    copyFile(root / rel, d / rel)
  # the lock is the fixture these tests reason about, so it is written here and not
  # copied: the workflow runs them on a tree whose lock may already name another build
  # (after `apply`), and the repository's own lock changes with every update
  writeFile(d / "packaging/cef_version.lock", "# fixture\ncef_version=" & Old & "\nsha1=\nsha256=\n")

proc latest(versions: varargs[JsonNode]): Table[string, string] =
  let idx = d / "index.json"
  writeFile(idx, $(%*{"linux64": {"versions": @versions}}))
  for (k, v) in cef_update.latest(idx, d / "packaging/cef_version.lock"): result[k] = v.toLowerAscii

suite "cef_update":
  setup:
    setup()
  teardown:
    removeDir d

  test "the same build with no checksums fills them":
    let o = latest(entry(Old))
    check (o["update"], o["version_changes"]) == ("true", "false")

  test "the same build, measured, is quiet":
    let lock = d / "packaging/cef_version.lock"
    writeFile(lock, readFile(lock).replace("sha1=\n", "sha1=" & sha1 & "\n").replace("sha256=\n", "sha256=" & "c".repeat(64) & "\n"))
    check latest(entry(Old))["update"] == "false"
    # the same version rebuilt upstream: another sha1
    let o = latest(entry(Old, sha1 = "d".repeat(40)))
    check (o["update"], o["version_changes"]) == ("true", "true")

  test "a patch and a major":
    let patch = "156.0.33+g1111111+chromium-156.0.8078.140"
    let major = "157.0.5+g2222222+chromium-157.0.8100.10"
    var o = latest(entry(Old), entry(patch))
    check (o["update"], o["major_bump"], o["cef_version"]) == ("true", "false", patch)
    o = latest(entry(Old), entry(patch), entry(major))
    check (o["update"], o["major_bump"], o["cef_version"]) == ("true", "true", major)

  test "beta and odd entries are ignored":
    let beta = "157.0.1+g3333333+chromium-157.0.8101.1"
    let o = latest(entry(Old), entry(beta, channel = "beta"), entry("158.0.1+g4444444+chromium-158.0.1.1", kind = "client"),
                   entry("garbage"), entry("159.0.1+g5555555+chromium-159.0.1.1", sha1 = "short"))
    check o["cef_version"] == Old

  test "a changed index format fails loudly":
    writeFile(d / "i.json", "{}")
    expect Fail:
      discard cef_update.latest(d / "i.json", d / "packaging/cef_version.lock")
    try:
      discard cef_update.latest(d / "i.json", d / "packaging/cef_version.lock")
    except Fail as e:
      check "format" in e.msg

  test "apply rewrites everything and is consistent":
    let new = "156.0.40+gabcdef0+chromium-156.0.8078.200"
    let sha256 = "e".repeat(64)
    let ver = apply(d, new, sha1, sha256)
    let lock = readFile(d / "packaging/cef_version.lock")
    check ("cef_version=" & new) in lock
    check ("sha256=" & sha256) in lock
    let man = readFile(d / "packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml")
    check ("cef_binary_" & new & "_linux64_minimal.tar.bz2") in man
    check ("sha256: " & sha256) in man
    check "CEF 156.0.40 (Chromium 156.0.8078.200)" in man
    check Old notin man
    # Odin's own pinned checksum is untouched
    check "65c9f6e97d6f8a30930e151f270ce5aeaa98fe8b2ba49fe067394e2af04f7618" in man
    check readFile(root / "linux/src/version_cef.odin") != readFile(d / "linux/src/version_cef.odin")
    let notes = readFile(d / "packaging/release-notes-cef.md")
    check notes.startsWith("Iris (Chromium) " & ver & ": Chromium 156.0.8078.200")
    let meta = readFile(d / "packaging/linux/io.github.tulip_labs.Iris.metainfo.xml")
    check ("<releases>\n    <release version=\"" & ver & "\" date=\"") in meta
    # the repo's own consistency check agrees
    let (ok, o) = versions(d, "cef", "cef-v" & ver)
    check ok
    if not ok: echo o
    # and the next check finds nothing to do
    check latest(entry(new, sha1 = sha1))["update"] == "false"

  test "apply refuses bad checksums":
    expect Fail:
      discard apply(d, Old, "x", "y")
