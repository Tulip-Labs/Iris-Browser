## The functional tests of Iris Terminal: the program for real, on a pty and on a headless sway.
##   functional emit                  what the tests print inside the terminal (colours, wide and
##                                    combining characters, the alternate screen, a link, a title,
##                                    cursor addressing); tests/expected-screen.txt is what must be
##                                    left on the screen, character for character
##   functional headless BIN          without a window, through a real pty: 50 MB of text at 50 MB/s
##                                    or more (the best of three runs), and the sequences
##   functional sway BIN              on a headless sway (run by `nim c`'s binary, with sway, grim,
##                                    wtype and wl-clipboard installed):
##        1. the screen, the state and the frame (rounded corners, exact colour blocks, text pixels)
##        2. keys typed with wtype reach the program (xkb), and Ctrl+Shift+V pastes the clipboard
##        3. idle: no CPU is used while nothing changes
##        4. throughput: cat of a 50 MB file with the window drawn (the MB/s is printed; under 30
##           in three runs fails: the draw is software GL on a shared runner)
##   functional zsh BIN               a real zsh: the setup parses, one block goes into .zshrc and
##                                    comes out again, and the prompt shows the container, folder,
##                                    git branch and says where it is (OSC 7) and where its prompts
##                                    are (OSC 133)
##   functional frame FRAME STATE     checks the picture --dump-frame wrote against the layout in
##                                    the --dump-state file, for emit's screen
## Compile it once (nim c -o:/tmp/functional terminal/tests/functional.nim): the terminal
## runs this same program for `emit`.
import std/[algorithm, exitprocs, os, osproc, strutils, tempfiles]

const here = currentSourcePath().parentDir

proc die(msg: string) {.noreturn.} =
  stdout.flushFile
  quit(msg, 1)

proc trimNl(s: string): string = s.strip(leading = false, chars = {'\n'})

proc tailOf(path: string, n: int): string =
  let lines = readFile(path).splitLines
  lines[max(0, lines.len - n) .. ^1].join("\n")

var outDir = ""

proc fail(msg: string) {.noreturn.} =
  echo "FAIL: ", msg
  if outDir.len > 0:
    var logs: seq[string]
    for f in walkFiles(outDir / "*.log"): logs.add f
    logs.sort
    for f in logs:
      echo "--- ", f
      echo tailOf(f, 30)
  quit(1)

proc check(cond: bool, msg: string) =
  if not cond: fail(msg)

proc sleepMs(ms: int) = sleep(ms)

# ---------------------------------------------------------------- emit

proc emitSequences() =
  let e = "\x1b"
  var o = ""
  o.add e & "[2J" & e & "[H"
  o.add e & "[31mred" & e & "[0m " & e & "[1;32mbold" & e & "[0m " & e & "[38;2;10;20;30mtrue" & e & "[0m " & e & "[38;5;208morange" & e & "[0m\n"
  o.add e & "[48;2;255;0;0m  " & e & "[48;2;0;255;0m  " & e & "[48;2;0;0;255m  " & e & "[0m|\n"
  o.add "\xE6\xBC\xA2\xE5\xAD\x97 wide|\n"
  o.add "e\xCC\x81 combining|\n"
  o.add e & "]8;;https://example.org/x" & e & "\\link" & e & "]8;;" & e & "\\ after\n"
  o.add e & "]0;iris title\x07"
  o.add e & "[?1049h" & e & "[2J" & e & "[HALT SCREEN" & e & "[?1049l"
  o.add "back on main\n"
  o.add e & "[8;10Hat 8,10\n"
  o.add e & "[4m" & e & "[4:3mcurly" & e & "[0m " & e & "[9mstrike" & e & "[0m " & e & "[7mrev" & e & "[0m\n"
  o.add "0123456789" & e & "[3D" & e & "[K!\n"
  o.add "a\tb\n"
  o.add "done\n"
  stdout.write o
  stdout.flushFile

# ---------------------------------------------------------------- running things

proc selfExec(): string = quoteShell(getAppFilename()) & " emit"

proc spawn(cmd, log: string): Process =
  ## cmd in the background, its output in log
  startProcess("/bin/sh", args = ["-c", "exec " & cmd & " > " & quoteShell(log) & " 2>&1"], options = {poParentStreams})

proc finish(p: Process, ms: int) =
  discard p.waitForExit(ms)
  if p.running: p.kill
  p.close

proc writeBigFile(path: string) =
  ## 50 MB of lines of text, as `yes TEXT | head -c 52428800` makes them
  let line = "The quick brown fox jumps over the lazy dog 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ\n"
  var f = open(path, fmWrite)
  var left = 52428800
  while left > 0:
    let n = min(left, line.len)
    f.write line[0 ..< n]
    left -= n
  f.close

proc expectedScreen(): string = trimNl(readFile(here / "expected-screen.txt"))

# ---------------------------------------------------------------- the frame

proc frameCheck(frame, state: string) =
  let d = readFile(frame)
  let endHdr = d.find("ENDHDR\n")
  check(endHdr >= 0, "the frame is not a PAM")
  let hdr = d[0 ..< endHdr]
  var (w, h) = (0, 0)
  for l in hdr.splitLines:
    let p = l.splitWhitespace
    if p.len == 2 and p[0] == "WIDTH": w = parseInt(p[1])
    if p.len == 2 and p[0] == "HEIGHT": h = parseInt(p[1])
  let base = endHdr + 7
  check(d.len - base == w * h * 4, "the frame is " & $(d.len - base) & " bytes, not " & $w & "x" & $h & "x4")
  var (ox, oy, cw, ch, pw, ph) = (0, 0, 0, 0, 0, 0)
  var found = false
  for l in readFile(state).splitLines:
    if l.startsWith("layout:"):
      # layout: ox=4 oy=20 cell=8x16 pixel=1280x800
      for tok in l.splitWhitespace[1 .. ^1]:
        let kv = tok.split('=')
        if kv.len != 2: continue
        case kv[0]
        of "ox": ox = parseInt(kv[1])
        of "oy": oy = parseInt(kv[1])
        of "cell":
          let c = kv[1].split('x')
          (cw, ch) = (parseInt(c[0]), parseInt(c[1]))
        of "pixel":
          let c = kv[1].split('x')
          (pw, ph) = (parseInt(c[0]), parseInt(c[1]))
        else: discard
      found = true
  check(found, "the state has no layout line")
  check(pw == w and ph == h, "the frame is " & $w & "x" & $h & ", the layout says " & $pw & "x" & $ph)

  proc at(x, y: int): array[4, int] =
    let i = base + (y * w + x) * 4
    [int(d[i]), int(d[i + 1]), int(d[i + 2]), int(d[i + 3])]

  echo "frame ", w, "x", h, ", cell ", cw, "x", ch, ", origin ", ox, ",", oy
  check(at(0, 0)[3] == 0, "the top left corner is not clear: " & $at(0, 0))
  check(at(w - 1, h - 1)[3] == 0, "the bottom right corner is not clear: " & $at(w - 1, h - 1))
  let mid = at(w div 2, h - 4)
  echo "glass in the bottom padding: ", mid
  check(mid[3] >= 60 and mid[3] <= 255, "the glass is not translucent-to-solid: " & $mid)

  proc cellCenter(col, row: int): array[4, int] = at(ox + col * cw + cw div 2, oy + row * ch + ch div 2)

  let blocks = [(0, [255, 0, 0]), (1, [255, 0, 0]), (2, [0, 255, 0]), (3, [0, 255, 0]), (4, [0, 0, 255]), (5, [0, 0, 255])]
  for (col, rgb) in blocks:
    let got = cellCenter(col, 1)
    check(got[0] == rgb[0] and got[1] == rgb[1] and got[2] == rgb[2] and got[3] == 255,
          "cell " & $col & ",1 is " & $got & ", wanted " & $rgb)
  echo "colour blocks: exact red, green, blue (6 cells)"

  # 'red' is drawn in the theme's red (palette 1): find its full-coverage pixels
  let want = [0xf2, 0x70, 0x6f]
  var n = 0
  for y in oy ..< oy + ch:
    for x in ox ..< ox + 3 * cw:
      let p = at(x, y)
      if p[3] == 255 and abs(p[0] - want[0]) <= 3 and abs(p[1] - want[1]) <= 3 and abs(p[2] - want[2]) <= 3: inc n
  echo "pixels of the theme red in 'red': ", n
  check(n >= 8, "the red text is not there")
  # the text of row 2 ("wide|", after two wide characters that may have no font here):
  # bright pixels on the dark glass (the glass itself is below 30)
  var ink = 0
  var full = 0
  for y in oy + 2 * ch ..< oy + 3 * ch:
    for x in ox ..< ox + 12 * cw:
      let p = at(x, y)
      if max(p[0], max(p[1], p[2])) > 90: inc ink
      # whole pixels: a vertical stem of the '|' is crisp (an exact full-coverage pixel)
      if p[3] == 255 and min(p[0], min(p[1], p[2])) > 200: inc full
  echo "bright pixels in row 2: ", ink
  check(ink >= 15, "no text in row 2")
  echo "full-coverage pixels in row 2: ", full
  check(full >= 3, "the text is blurred: no pixel is fully covered")
  echo "frame ok"

# ---------------------------------------------------------------- headless

proc measure(cmdline, log: string, floor: float): float =
  ## runs `iris-terminal ... --stats` (cmdline) up to three times and returns the best MB/s it
  ## printed; a shared CI machine has slow moments, the terminal must reach the floor in one run
  result = -1.0
  for attempt in 1 .. 3:
    let code = execCmd(cmdline & " > " & quoteShell(log) & " 2>&1")
    echo "iris-terminal exit status: ", code
    if code != 0: fail("cat: exit status " & $code)
    var mbs = -1.0
    for l in readFile(log).splitLines:
      if l.startsWith("bytes="):
        echo l
        for tok in l.splitWhitespace:
          if tok.startsWith("MB/s="): mbs = parseFloat(tok[5 .. ^1])
    if mbs < 0: fail("no throughput line in " & log)
    echo "throughput, run ", attempt, ": ", mbs.formatFloat(ffDecimal, 1), " MB/s"
    result = max(result, mbs)
    if result >= floor: break
  echo "throughput: ", result.formatFloat(ffDecimal, 1), " MB/s (at least ", $int(floor), " wanted)"
  if result < floor: fail("under " & $int(floor) & " MB/s in three runs")


proc headless(bin: string) =
  let tmp = createTempDir("iris-terminal-headless-", "")
  writeBigFile(tmp / "big.txt")
  discard measure(quoteShell(bin) & " --no-window --geometry 100x30 --exec " & quoteShell("cat " & quoteShell(tmp / "big.txt")) & " --stats",
                  tmp / "stats.log", 50.0)
  let screen = tmp / "headless-screen.txt"
  let code = execCmd(quoteShell(bin) & " --no-window --geometry 60x14 --exec " & quoteShell(selfExec()) & " --dump-screen " & quoteShell(screen))
  check(code == 0, "the headless emit: iris-terminal exited with " & $code)
  let got = trimNl(readFile(screen))
  let want = expectedScreen()
  if got != want:
    discard execCmd("diff -u " & quoteShell(here / "expected-screen.txt") & " " & quoteShell(screen))
    die("FAIL: the headless screen differs")
  echo "headless screen: exact"

# ---------------------------------------------------------------- sway

proc layoutOy(state: string): int =
  for l in readFile(state).splitLines:
    if l.startsWith("layout:"):
      for tok in l.splitWhitespace:
        if tok.startsWith("oy="): return parseInt(tok[3 .. ^1])
  die("FAIL: no layout line in " & state)

proc cpuTicks(pid: string): int =
  ## utime + stime of the process (fields 14 and 15 of /proc/PID/stat; the name is in parentheses)
  let s = readFile("/proc" / pid / "stat")
  let rest = s[s.rfind(')') + 1 .. ^1].splitWhitespace
  parseInt(rest[11]) + parseInt(rest[12])

proc killSway() {.noconv.} = discard execCmd("pkill -x sway 2>/dev/null")

proc sway(bin: string) =
  outDir = getEnv("OUT", "/tmp/terminal-test")
  createDir outDir
  let runtime = createTempDir("iris-xdg-", "")
  setFilePermissions(runtime, {fpUserRead, fpUserWrite, fpUserExec})
  putEnv("XDG_RUNTIME_DIR", runtime)
  putEnv("WLR_BACKENDS", "headless")
  putEnv("WLR_RENDERER", "pixman")
  putEnv("WLR_LIBINPUT_NO_DEVICES", "1")
  putEnv("WLR_HEADLESS_OUTPUTS", "1")
  writeFile(outDir / "sway.conf", "output HEADLESS-1 resolution 1280x800\ndefault_border none\nfor_window [app_id=\"io.github.tulip_labs.IrisTerminal\"] floating enable\n")
  let sw = spawn("sway -c " & quoteShell(outDir / "sway.conf"), outDir / "sway.log")
  addExitProc(killSway)
  var display = ""
  for i in 1 .. 50:
    for f in walkPattern(runtime / "wayland-*"):
      if not f.endsWith(".lock"): display = extractFilename(f)
    if display.len > 0: break
    sleepMs(200)
  check(display.len > 0, "sway made no Wayland socket")
  putEnv("WAYLAND_DISPLAY", display)
  putEnv("LIBGL_ALWAYS_SOFTWARE", "1")
  putEnv("HOME", createTempDir("iris-home-", ""))
  putEnv("IRIS_THEME", "dark")
  putEnv("IRIS_TERMINAL_DEBUG", "1")
  let q = quoteShell(bin)
  let self = selfExec()

  echo "== 1. the screen, the state, the frame"
  var code = execCmd(q & " --geometry 60x14 --exec " & quoteShell(self) & " --timeout 20000 --dump-screen " & quoteShell(outDir / "screen.txt") &
                     " --dump-state " & quoteShell(outDir / "state.txt") & " --dump-frame " & quoteShell(outDir / "frame.pam") &
                     " > " & quoteShell(outDir / "run1.log") & " 2>&1")
  if code != 0: fail("iris-terminal exited with " & $code)
  let got = trimNl(readFile(outDir / "screen.txt"))
  let want = expectedScreen()
  if got != want:
    discard execCmd("diff -u " & quoteShell(here / "expected-screen.txt") & " " & quoteShell(outDir / "screen.txt"))
    fail("the screen is not what the script printed")
  echo "screen: exact (", want.splitLines.len, " lines)"
  let state = readFile(outDir / "state.txt")
  for line in ["title: iris title", "alt: false", "history: 0", "link 0,4 https://example.org/x", "link 3,4 https://example.org/x",
               "cell 0,0 p1/-/- r", "cell 4,0 p2/-/b b", "cell 9,0 #0a141e/-/- t", "cell 14,0 p208/-/- o", "cell 0,1 -/#ff0000/-",
               "cell 2,1 -/#00ff00/-", "cell 4,1 -/#0000ff/-", "cell 0,8 -/-/u3 c", "cell 6,8 -/-/s s", "cell 13,8 -/-/r r"]:
    if line notin state: fail("the state lacks: " & line)
  echo "state: colours, truecolor, 256, bold, curly underline, strike, reverse, link, title, main screen after the alt screen"
  for l in state.splitLines:
    if l.startsWith("size:") or l.startsWith("layout:") or l.startsWith("cursor:"): echo l
  frameCheck(outDir / "frame.pam", outDir / "state.txt")

  echo "== 1b. the container name in the title bar"
  code = execCmd(q & " --geometry 40x8 --container demo --exec " & quoteShell("printf hi") & " --timeout 20000 --dump-state " &
                 quoteShell(outDir / "state-container.txt") & " --dump-frame " & quoteShell(outDir / "frame-container.pam") &
                 " > " & quoteShell(outDir / "run1b.log") & " 2>&1")
  if code != 0: fail("container run")
  let (a, b) = (layoutOy(outDir / "state-container.txt"), layoutOy(outDir / "state.txt"))
  echo "origin y with the container bar: ", a, " without: ", b
  if a <= b: fail("the container bar takes no room")

  echo "== 2. keys and paste"
  let typed = outDir / "typed.txt"
  let pasted = outDir / "pasted.txt"
  removeFile typed
  removeFile pasted
  var p = spawn(q & " --geometry 50x10 --exec " & quoteShell("head -n 1 > " & quoteShell(typed)) & " --timeout 30000", outDir / "run2.log")
  sleepMs(3000)
  if execCmd("wtype -s 400 \"hello iris\" -k Return") != 0: fail("wtype")
  for i in 1 .. 30:
    if fileExists(typed) and getFileSize(typed) > 0: break
    sleepMs(200)
  finish(p, 35000)
  let gotTyped = if fileExists(typed): trimNl(readFile(typed)) else: ""
  if gotTyped != "hello iris": fail("typed: '" & gotTyped & "'")
  echo "typed text reached the program: hello iris"
  p = spawn(q & " --geometry 50x10 --exec " & quoteShell("head -n 1 > " & quoteShell(pasted)) & " --timeout 30000 --dump-screen " &
            quoteShell(outDir / "paste-screen.txt"), outDir / "run2b.log")
  sleepMs(3000)
  code = execCmd("printf 'pasted from the clipboard' | wl-copy > " & quoteShell(outDir / "wl-copy.log") & " 2>&1")
  if code != 0: echo "wl-copy: exit ", code
  sleepMs(1000)
  let (seen, _) = execCmdEx("wl-paste -n 2>&1")
  echo "clipboard as a client sees it: ", seen.strip
  # one wtype: its virtual keyboard is the seat's only keyboard, and it goes when wtype ends
  code = execCmd("wtype -s 400 -M ctrl -M shift -k v -m shift -m ctrl -s 1500 -k Return")
  if code != 0: echo "wtype: exit ", code
  for i in 1 .. 30:
    if fileExists(pasted) and getFileSize(pasted) > 0: break
    sleepMs(200)
  finish(p, 35000)
  let gotPasted = if fileExists(pasted): trimNl(readFile(pasted)) else: ""
  if gotPasted != "pasted from the clipboard":
    echo "screen:"
    if fileExists(outDir / "paste-screen.txt"): echo readFile(outDir / "paste-screen.txt")
    fail("pasted: '" & gotPasted & "'")
  echo "Ctrl+Shift+V pasted the clipboard"

  echo "== 3. idle CPU"
  p = spawn(q & " --geometry 80x24 --exec " & quoteShell("sleep 14") & " --timeout 30000", outDir / "run3.log")
  sleepMs(4000)
  let (pids, _) = execCmdEx("pgrep -x iris-terminal | head -1")
  let pid = pids.strip
  if pid.len == 0: fail("no iris-terminal running")
  for l in readFile("/proc" / pid / "status").splitLines:
    if l.startsWith("VmRSS") or l.startsWith("VmHWM"): echo l
  let t0 = cpuTicks(pid)
  sleepMs(5000)
  let t1 = cpuTicks(pid)
  echo "CPU ticks used in 5 idle seconds: ", t1 - t0
  if t1 - t0 > 1: fail("the idle terminal used CPU")
  p.kill
  p.close

  echo "== 4. throughput (with a window drawn by software GL: the floor is lower than without one)"
  let big = outDir / "big.txt"
  writeBigFile(big)
  discard measure(q & " --geometry 100x30 --exec " & quoteShell("cat " & quoteShell(big)) & " --stats --timeout 60000", outDir / "run4.log", 30.0)
  discard sw
  echo "all functional checks passed"

# ---------------------------------------------------------------- zsh

proc catV(s: string): string =
  for c in s:
    if c == '\n': result.add c
    elif ord(c) < 32: result.add "^" & chr(ord(c) + 64)
    elif ord(c) == 127: result.add "^?"
    else: result.add c

proc runArgs(bin: string, args: seq[string]): int =
  let p = startProcess(bin, args = args, options = {poParentStreams})
  result = p.waitForExit
  p.close

proc hasLine(text, prefix: string): bool =
  for l in text.splitLines:
    if l.startsWith(prefix): return true

proc zshTest(bin: string) =
  let outD = getEnv("OUT", "/tmp/terminal-test")
  createDir outD
  let home = createTempDir("iris-zsh-home-", "")
  putEnv("HOME", home)
  delEnv("XDG_CONFIG_HOME")
  delEnv("XDG_CACHE_HOME")
  writeFile(home / ".zshrc", "export KEEP_ME=1\n")
  copyFile(home / ".zshrc", outD / "zshrc.orig")
  let orig = readFile(outD / "zshrc.orig")

  if runArgs(bin, @["--setup-zsh"]) != 0: fail("--setup-zsh failed")
  let init = home / ".config/iris-terminal/zsh/init.zsh"
  if execCmd("zsh -n " & quoteShell(init)) != 0: fail("zsh -n: the config does not parse")
  const marker = ">>> iris-terminal >>>"
  if marker notin readFile(home / ".zshrc"): fail("no block in .zshrc")
  if not fileExists(home / ".zshrc.before-iris-terminal") or readFile(home / ".zshrc.before-iris-terminal") != orig:
    fail("the backup is not the old .zshrc")
  discard execCmd(quoteShell(bin) & " --setup-zsh > /dev/null")
  if readFile(home / ".zshrc").count(marker) != 1: fail("the block was added twice")
  echo "setup: parses, one block, backup kept"

  # a repository and a folder with a space and a non-ASCII name
  let proj = home / "proj one"
  createDir(proj / "é")
  if execCmd("git init -q -b main " & quoteShell(proj) & " 2>/dev/null") != 0:
    createDir(proj / ".git")
    writeFile(proj / ".git/HEAD", "ref: refs/heads/main\n")
  # zsh reads the keyboard (the pty), not stdin: the commands are typed
  let input = "cd \"" & proj / "é" & "\"\recho SENTINEL_$((1+2))\rfalse\rexit 0\r"
  # (a plain zsh first: is the harness itself fine?)
  let plainRaw = outD / "zsh-plain.raw"
  let plainScreen = outD / "zsh-plain.txt"
  if runArgs(bin, @["--no-window", "--geometry", "100x24", "--timeout", "20000", "--exec", "zsh -f -i", "--input", input,
                    "--input-after", "1000", "--dump-screen", plainScreen, "--dump-raw", plainRaw]) != 0:
    echo "--- plain zsh -f -i:"
    echo catV(readFile(plainRaw))
    fail("even zsh -f -i did not finish")
  if "SENTINEL_3" notin readFile(plainScreen):
    echo readFile(plainScreen)
    fail("a plain zsh did not run the typed command")
  let rawF = outD / "zsh.raw"
  let screenF = outD / "zsh-screen.txt"
  let stateF = outD / "zsh-state.txt"
  if runArgs(bin, @["--no-window", "--geometry", "100x24", "--timeout", "20000", "--exec", "CONTAINER_ID=testbox zsh -i",
                    "--input", input, "--input-after", "2500", "--dump-raw", rawF, "--dump-screen", screenF, "--dump-state", stateF]) != 0:
    echo "--- raw:"
    echo catV(readFile(rawF))
    echo "--- screen:"
    if fileExists(screenF): echo readFile(screenF)
    fail("zsh did not run")
  let screen = readFile(screenF)
  let st = readFile(stateF)
  echo screen
  if "SENTINEL_3" notin screen: fail("the command did not run")
  if "⬢ testbox" notin screen: fail("the prompt lacks the container name")
  if "proj one/é" notin screen: fail("the prompt lacks the folder")
  if "main" notin screen: fail("the prompt lacks the git branch")
  if not hasLine(st, "status: 1"): fail("OSC 133;D did not carry the exit status of 'false'")
  if not hasLine(st, "marks: true"): fail("no OSC 133 prompt marks")
  if not hasLine(st, "cwd: " & proj / "é"):
    for l in st.splitLines:
      if l.startsWith("cwd"): echo l
    fail("OSC 7 did not give the folder")
  echo "prompt: container, folder, branch; the exit status in OSC 133; OSC 7 and OSC 133 seen"

  # the opt-out and the removal
  discard runArgs(bin, @["--remove-zsh"])
  if readFile(home / ".zshrc") != orig: fail(".zshrc is not as it was after --remove-zsh")
  if fileExists(init): fail("init.zsh is still there")
  echo "remove: .zshrc as it was"

# ---------------------------------------------------------------- main

let a = commandLineParams()
if a.len == 0: quit("usage: functional emit | headless BIN | sway BIN | zsh BIN | frame FRAME STATE", 2)
case a[0]
of "emit": emitSequences()
of "headless":
  if a.len < 2: quit("headless BIN", 2)
  headless(absolutePath(a[1]))
of "sway":
  if a.len < 2: quit("sway BIN", 2)
  sway(absolutePath(a[1]))
of "zsh":
  if a.len < 2: quit("zsh BIN", 2)
  zshTest(absolutePath(a[1]))
of "frame":
  if a.len < 3: quit("frame FRAME STATE", 2)
  frameCheck(a[1], a[2])
else: quit("unknown " & a[0], 2)
