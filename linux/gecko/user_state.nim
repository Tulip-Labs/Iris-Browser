## user_state: what Iris keeps of the browser, declared once.
##
## Two things, both read by the Odin side (linux/src/gecko_engine.odin):
##
## 1. The profile's preferences (user.js), by group: what every start needs
##    (no first-run pages, no updater, Marionette on), what keeps the browser fast
##    and its media working (smooth scrolling, hardware decoding through VA-API and
##    DMA-BUF, DRM through Widevine where the browser allows it, 60 fps video), and
##    what a machine without a GPU needs instead (CI, virtual machines). The Odin
##    side loads the generated files (#load) and appends the few preferences that
##    only exist at run time (the Marionette port, the download folder, the colour
##    scheme). The generated files are checked in; CI fails when they are not what
##    this program makes.
## 2. The registry of profiles: the persistent profile (cookies, sign-ins, history
##    stay between runs) and the containers of Iris's spaces (a Firefox
##    userContext each, the private one wiped when it ends), by name.
##
##   nim r user_state.nim gen        write user.js and user_software.js
##   nim r user_state.nim check      fail when they are not up to date
##   nim r user_state.nim registry   the profiles, as JSON
##   nim r user_state.nim test       the declaration's own checks
import std/[os, strutils, json, sets]

type
  Pref = object
    name, value: string # value is a JavaScript literal: true, 3, "text"
  Group = object
    name, why: string
    prefs: seq[Pref]
  Kind = enum Persistent, Container, Private
  Profile = object
    name: string
    kind: Kind
    dir: string # under the data folder (Persistent), else ""
    userContext: string # the container's name in Firefox ("" for the profile itself)
    wipeAtEnd: bool

proc P(name, value: string): Pref = Pref(name: name, value: value)

let always = Group(name: "always", why: "every start: no first-run pages, no updater, no telemetry, Marionette on, the browser's own chrome style sheets, containers for spaces", prefs: @[
  P("marionette.enabled", "true"),
  P("toolkit.legacyUserProfileCustomizations.stylesheets", "true"),
  P("browser.shell.checkDefaultBrowser", "false"),
  P("browser.startup.page", "0"),
  P("browser.startup.homepage", "\"about:blank\""),
  P("browser.startup.homepage_override.mstone", "\"ignore\""),
  P("startup.homepage_welcome_url", "\"\""),
  P("startup.homepage_welcome_url.additional", "\"\""),
  P("browser.aboutwelcome.enabled", "false"),
  P("browser.newtabpage.enabled", "false"),
  P("browser.tabs.closeWindowWithLastTab", "false"),
  P("browser.tabs.warnOnClose", "false"),
  P("browser.warnOnQuit", "false"),
  P("browser.sessionstore.resume_from_crash", "false"),
  P("browser.sessionstore.interval", "600000"),
  P("browser.sessionstore.privacy_level", "2"),
  P("browser.link.open_newwindow", "3"),
  P("browser.link.open_newwindow.restriction", "0"),
  P("browser.fullscreen.autohide", "false"),
  P("browser.fullscreen.animate", "false"),
  P("full-screen-api.warning.timeout", "0"),
  P("datareporting.policy.dataSubmissionEnabled", "false"),
  P("datareporting.healthreport.uploadEnabled", "false"),
  P("toolkit.telemetry.enabled", "false"),
  P("toolkit.telemetry.reportingpolicy.firstRun", "false"),
  P("app.update.auto", "false"),
  P("app.update.enabled", "false"),
  P("app.update.checkInstallTime", "false"),
  P("extensions.update.enabled", "false"),
  P("browser.discovery.enabled", "false"),
  P("privacy.userContext.enabled", "true"),
  P("privacy.userContext.ui.enabled", "false"),
  P("privacy.trackingprotection.enabled", "true"),
  P("widget.wayland.fractional-scale.enabled", "true"),
  P("browser.download.useDownloadDir", "true"),
  P("browser.download.folderList", "2"),
  P("browser.download.alwaysOpenPanel", "false"),
  P("browser.download.manager.addToRecentDocs", "false"),
  P("media.autoplay.default", "1"),
  P("media.autoplay.blocking_policy", "0"),
  P("network.captive-portal-service.enabled", "false"),
  P("network.connectivity-service.enabled", "false"),
  P("zen.welcome-screen.seen", "true"),
  P("zen.updates.enabled", "false"),
])

let hardware = Group(name: "hardware", why: "fast and complete media: smooth scrolling, hardware video decoding (VA-API over DMA-BUF), AV1, Media Source, DRM (Widevine) for YouTube, Twitch and Netflix, frame rate from the display", prefs: @[
  P("general.smoothScroll", "true"),
  P("general.smoothScroll.msdPhysics.enabled", "true"),
  P("apz.overscroll.enabled", "true"),
  P("widget.dmabuf.force-enabled", "true"),
  P("media.ffmpeg.vaapi.enabled", "true"),
  P("media.hardware-video-decoding.enabled", "true"),
  P("media.hardware-video-decoding.force-enabled", "true"),
  P("media.rdd-ffmpeg.enabled", "true"),
  P("media.av1.enabled", "true"),
  P("media.mediasource.enabled", "true"),
  P("media.mediasource.webm.enabled", "true"),
  P("media.eme.enabled", "true"),
  P("media.gmp-provider.enabled", "true"),
  P("media.gmp-widevinecdm.enabled", "true"),
  P("media.gmp-widevinecdm.visible", "true"),
  P("browser.eme.ui.enabled", "false"),
  P("gfx.canvas.accelerated", "true"),
])

let software = Group(name: "software", why: "no GPU (a CI runner, a virtual machine): software rendering, no hardware decoding; read after the groups above, so these win", prefs: @[
  P("gfx.webrender.software", "true"),
  P("layers.acceleration.disabled", "true"),
  P("widget.dmabuf.force-enabled", "false"),
  P("media.ffmpeg.vaapi.enabled", "false"),
  P("media.hardware-video-decoding.force-enabled", "false"),
  P("gfx.canvas.accelerated", "false"),
])

let profiles = @[
  Profile(name: "default", kind: Persistent, dir: "gecko/profile"),
  Profile(name: "space", kind: Container, userContext: "iris-space-*"),
  Profile(name: "private", kind: Private, userContext: "iris-private", wipeAtEnd: true),
]

proc render(gs: openArray[Group]): string =
  result = "// generated by linux/gecko/user_state.nim: do not edit\n"
  for g in gs:
    result.add "\n// " & g.name & ": " & g.why & "\n"
    for p in g.prefs:
      result.add "user_pref(\"" & p.name & "\", " & p.value & ");\n"

proc registryJson(): string =
  var a = newJArray()
  for p in profiles:
    a.add %*{"name": p.name, "kind": $p.kind, "dir": p.dir, "userContext": p.userContext, "wipeAtEnd": p.wipeAtEnd}
  pretty(%*{"profiles": a}) & "\n"

proc outputs(): seq[(string, string)] =
  let here = currentSourcePath().parentDir
  @[(here / "user.js", render([always, hardware])),
    (here / "user_software.js", render([software]))]

proc test() =
  var bad = 0
  proc fail(m: string) =
    echo "FAIL ", m
    inc bad
  # no preference twice inside a group, none empty
  for g in [always, hardware, software]:
    var seen = initHashSet[string]()
    if g.prefs.len == 0: fail(g.name & " is empty")
    for p in g.prefs:
      if p.name in seen: fail(g.name & ": " & p.name & " twice")
      seen.incl p.name
      if p.value.len == 0: fail(p.name & " has no value")
      if p.name.len == 0 or ' ' in p.name: fail("bad name " & p.name)
      if p.value[0] notin {'t', 'f', '"', '0' .. '9', '-'}: fail(p.name & ": " & p.value & " is not a JavaScript literal")
  # the run-time preferences stay out of the files
  for p in always.prefs & hardware.prefs & software.prefs:
    if p.name in ["marionette.port", "browser.download.dir"]: fail(p.name & " is for the run time")
  # a profile name once, a persistent one has a folder, a private one is wiped
  var names = initHashSet[string]()
  for p in profiles:
    if p.name in names: fail("profile " & p.name & " twice")
    names.incl p.name
    if p.kind == Persistent and p.dir.len == 0: fail(p.name & " has no folder")
    if p.kind == Private and not p.wipeAtEnd: fail(p.name & " is private and is not wiped")
  # the software group overrides, never adds: each of its names is in the hardware group or is a gfx/layers pref
  for p in software.prefs:
    var inHw = false
    for h in hardware.prefs:
      if h.name == p.name: inHw = true
    if not inHw and not p.name.startsWith("gfx.") and not p.name.startsWith("layers."): fail(p.name & " in software is neither an override nor a rendering pref")
  if bad > 0: quit(1)
  echo "ok: ", always.prefs.len + hardware.prefs.len + software.prefs.len, " preferences in 3 groups, ", profiles.len, " profiles"

when isMainModule:
  let a = commandLineParams()
  if a.len == 0: quit("usage: user_state gen|check|test", 2)
  case a[0]
  of "gen":
    for (f, text) in outputs():
      writeFile(f, text)
      echo "wrote ", f
  of "check":
    var stale = false
    for (f, text) in outputs():
      if not fileExists(f) or readFile(f) != text:
        echo "stale: ", f, " (nim r linux/gecko/user_state.nim gen)"
        stale = true
    if stale: quit(1)
    echo "up to date"
  of "registry": echo registryJson()
  of "test": test()
  else: quit("usage: user_state gen|check|test", 2)
