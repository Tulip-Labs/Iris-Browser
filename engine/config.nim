## config.nim: the declarative part. How the browser is started (flags), the scraper
## profile (user.js, as a table: pref, value, why, what it can break, what it measured),
## and the engine's settings (with an optional .ini file).
##
## The prefs here suit a scraper and would break a normal browser (no images, no WebGL,
## no WebRTC, no service workers, no history, one content process). They are written to
## the engine's own profile only, never to a profile a person uses.
import std/[os, strutils, parsecfg, streams, tables]

type
  PrefGroup* = enum
    pgRequired = "required"    ## Marionette on the port we choose, no first-run pages
    pgPrivacy = "privacy"      ## no telemetry, crash reports, updates, safe browsing, connectivity checks
    pgProcs = "procs"          ## fewer processes
    pgCaches = "caches"        ## smaller or no memory and disk caches, no history, no back/forward cache
    pgJs = "js"                ## garbage collector and JIT settings
    pgMedia = "media"          ## no images, media, WebGL, WebRTC, animation, prefetch, service workers, push

  Pref* = object
    name*, value*: string      ## value as user.js writes it: true, 2, "text"
    group*: PrefGroup
    why*: string
    breaks*: string            ## what stops working with it ("" if nothing known)
    measured*: string          ## a measured effect of this one pref ("" when only the group was measured)

const memoryGroups* = {pgProcs, pgCaches, pgJs, pgMedia}

## What the CI measured for a whole group (`measure memory`, Zen 1.25b, a 4-CPU runner, PSS summed
## over every process of the browser; each group added on top of the ones before it). The prefs
## of a group were not measured one by one: the effect belongs to the group. The numbers are
## from one CI run and move by a few percent between runs; README.md has the full table.
const groupEffect*: array[PrefGroup, string] = [
  pgRequired: "baseline: 11 processes, 685 MB idle, 917 MB after 5 pages, 1422 MB after 20 rounds, 85 ms CPU per page",
  pgPrivacy: "idle -48 MB, after pages -25 MB, after 20 rounds +23 MB (noise); no phone-home lookups for update, plugin download and the rest (see the phone-home table)",
  pgProcs: "11 -> 4 processes; PSS idle +15 MB, after pages -19 MB, after 20 rounds -38 MB: fewer processes, almost the same memory",
  pgCaches: "idle -25 MB, after pages -14 MB, but +133 MB after 20 rounds (the memory it saves while idle it takes back on repeated heavy pages); CPU per page 85 -> 69 ms",
  pgJs: "idle -56 MB, after pages -67 MB, after 20 rounds -23 MB; a 20M-iteration JS loop takes 488 ms instead of 68 ms (JIT off)",
  pgMedia: "idle -17 MB, after pages -16 MB, after 20 rounds -44 MB; CPU per page 67 -> 52 ms; no images, audio, service workers, WebRTC"]

func p(name, value: string, group: PrefGroup, why: string, breaks = "", measured = ""): Pref =
  Pref(name: name, value: value, group: group, why: why, breaks: breaks, measured: measured)

const prefTable*: seq[Pref] = @[
  # ---- required
  p("marionette.port", "{port}", pgRequired, "the port Marionette listens on (there is no command-line flag for it)"),
  p("browser.shell.checkDefaultBrowser", "false", pgRequired, "no default-browser prompt"),
  p("browser.startup.homepage", "\"about:blank\"", pgRequired, "start on an empty page"),
  p("browser.startup.page", "0", pgRequired, "blank start page"),
  p("browser.aboutwelcome.enabled", "false", pgRequired, "no welcome screens"),
  p("startup.homepage_welcome_url", "\"\"", pgRequired, "no first-run page"),
  p("startup.homepage_welcome_url.additional", "\"\"", pgRequired, "no first-run page"),
  p("datareporting.policy.firstRunURL", "\"\"", pgRequired, "no first-run page"),
  p("browser.tabs.warnOnClose", "false", pgRequired, "never ask before closing"),
  p("dom.disable_beforeunload", "true", pgRequired, "a page cannot hold a tab open with a beforeunload dialog"),
  p("browser.sessionstore.resume_from_crash", "false", pgRequired, "a crashed browser starts clean"),
  p("browser.sessionstore.max_tabs_undo", "0", pgRequired, "no list of closed tabs"),
  p("toolkit.startup.max_resumed_crashes", "-1", pgRequired, "never go into safe mode after crashes by itself"),
  # ---- privacy: nothing should phone home (CI lists what still tries to)
  p("datareporting.policy.dataSubmissionEnabled", "false", pgPrivacy, "no telemetry upload"),
  p("datareporting.healthreport.uploadEnabled", "false", pgPrivacy, "no health report"),
  p("toolkit.telemetry.enabled", "false", pgPrivacy, "no telemetry"),
  p("toolkit.telemetry.unified", "false", pgPrivacy, "no telemetry"),
  p("toolkit.telemetry.archive.enabled", "false", pgPrivacy, "no telemetry archive"),
  p("toolkit.telemetry.server", "\"\"", pgPrivacy, "no telemetry server"),
  p("toolkit.telemetry.newProfilePing.enabled", "false", pgPrivacy, "no new-profile ping"),
  p("toolkit.telemetry.shutdownPingSender.enabled", "false", pgPrivacy, "no shutdown ping"),
  p("toolkit.telemetry.updatePing.enabled", "false", pgPrivacy, "no update ping"),
  p("toolkit.telemetry.bhrPing.enabled", "false", pgPrivacy, "no hang report ping"),
  p("toolkit.telemetry.firstShutdownPing.enabled", "false", pgPrivacy, "no first shutdown ping"),
  p("toolkit.coverage.opt-out", "true", pgPrivacy, "no coverage ping"),
  p("browser.ping-centre.telemetry", "false", pgPrivacy, "no ping centre"),
  p("app.shield.optoutstudies.enabled", "false", pgPrivacy, "no studies"),
  p("app.normandy.enabled", "false", pgPrivacy, "no Normandy experiments"),
  p("app.normandy.api_url", "\"\"", pgPrivacy, "no Normandy server"),
  p("messaging-system.rsexperimentloader.enabled", "false", pgPrivacy, "no experiment loader"),
  p("browser.crashReports.unsubmittedCheck.enabled", "false", pgPrivacy, "no crash report prompt"),
  p("browser.tabs.crashReporting.sendReport", "false", pgPrivacy, "no crash report upload"),
  p("breakpad.reportURL", "\"\"", pgPrivacy, "no crash report server"),
  p("browser.safebrowsing.malware.enabled", "false", pgPrivacy, "no Safe Browsing lookups", "no warning about malicious pages"),
  p("browser.safebrowsing.phishing.enabled", "false", pgPrivacy, "no Safe Browsing lookups", "no warning about phishing pages"),
  p("browser.safebrowsing.downloads.enabled", "false", pgPrivacy, "no Safe Browsing lookups"),
  p("browser.safebrowsing.downloads.remote.enabled", "false", pgPrivacy, "no download checks sent to Google"),
  p("browser.safebrowsing.provider.google.updateURL", "\"\"", pgPrivacy, "no list updates"),
  p("browser.safebrowsing.provider.google4.updateURL", "\"\"", pgPrivacy, "no list updates"),
  p("browser.safebrowsing.provider.mozilla.updateURL", "\"\"", pgPrivacy, "no tracking-protection list updates"),
  p("network.captive-portal-service.enabled", "false", pgPrivacy, "no captive portal check (detectportal.firefox.com)"),
  p("network.connectivity-service.enabled", "false", pgPrivacy, "no connectivity check"),
  p("network.trr.mode", "5", pgPrivacy, "DNS over HTTPS off (mode 5)"),
  p("doh-rollout.enabled", "false", pgPrivacy, "no DoH rollout"),
  p("extensions.update.enabled", "false", pgPrivacy, "no add-on updates"),
  p("extensions.getAddons.cache.enabled", "false", pgPrivacy, "no add-on metadata"),
  p("extensions.blocklist.enabled", "false", pgPrivacy, "no blocklist download"),
  p("app.update.auto", "false", pgPrivacy, "no browser updates"),
  p("app.update.enabled", "false", pgPrivacy, "no browser updates"),
  p("app.update.service.enabled", "false", pgPrivacy, "no update service"),
  p("browser.search.update", "false", pgPrivacy, "no search engine list updates"),
  p("browser.search.geoSpecificDefaults", "false", pgPrivacy, "no geo lookup for search"),
  p("browser.region.update.enabled", "false", pgPrivacy, "no region lookup"),
  p("browser.region.network.url", "\"\"", pgPrivacy, "no region server"),
  p("geo.enabled", "false", pgPrivacy, "no geolocation", "pages cannot ask for the location"),
  p("geo.provider.network.url", "\"\"", pgPrivacy, "no location provider"),
  p("browser.discovery.enabled", "false", pgPrivacy, "no add-on recommendations"),
  p("browser.newtabpage.activity-stream.feeds.telemetry", "false", pgPrivacy, "no new tab telemetry"),
  p("browser.newtabpage.activity-stream.telemetry", "false", pgPrivacy, "no new tab telemetry"),
  p("browser.newtabpage.activity-stream.feeds.snippets", "false", pgPrivacy, "no snippets"),
  p("browser.newtabpage.activity-stream.feeds.section.topstories", "false", pgPrivacy, "no Pocket stories"),
  p("browser.newtabpage.activity-stream.showSponsored", "false", pgPrivacy, "no sponsored tiles"),
  p("browser.urlbar.quicksuggest.enabled", "false", pgPrivacy, "no suggestions requests"),
  p("browser.urlbar.suggest.searches", "false", pgPrivacy, "no search suggestions requests"),
  p("services.settings.server", "\"http://127.0.0.1:9/v1\"", pgPrivacy, "Remote Settings points at a closed local port: no lookup of firefox.settings.services.mozilla.com", "no blocklists, no search engine or other settings updates"),
  p("security.remote_settings.intermediates.enabled", "false", pgPrivacy, "no intermediate certificate preloading from Remote Settings", "servers that omit their intermediate certificate may fail"),
  p("browser.urlbar.quicksuggest.enabled", "false", pgPrivacy, "no Firefox Suggest (it uses Remote Settings)"),
  p("browser.newtabpage.activity-stream.discoverystream.enabled", "false", pgPrivacy, "no Discovery Stream (new tab recommendations)"),
  p("browser.newtabpage.activity-stream.asrouter.providers.cfr", "\"{\\\"id\\\":\\\"cfr\\\",\\\"enabled\\\":false,\\\"type\\\":\\\"remote-settings\\\",\\\"collection\\\":\\\"cfr\\\",\\\"updateCycleInMs\\\":3600000}\"", pgPrivacy, "contextual feature recommendations off (this provider reads Remote Settings; an empty string is cleared by the browser, so the JSON says enabled false)"),
  p("browser.newtabpage.activity-stream.asrouter.providers.message-groups", "\"{\\\"id\\\":\\\"message-groups\\\",\\\"enabled\\\":false,\\\"type\\\":\\\"remote-settings\\\",\\\"collection\\\":\\\"message-groups\\\",\\\"updateCycleInMs\\\":3600000}\"", pgPrivacy, "message groups off"),
  p("browser.newtabpage.activity-stream.asrouter.providers.messaging-experiments", "\"{\\\"id\\\":\\\"messaging-experiments\\\",\\\"enabled\\\":false,\\\"type\\\":\\\"remote-experiments\\\",\\\"updateCycleInMs\\\":3600000}\"", pgPrivacy, "messaging experiments off"),
  p("browser.newtabpage.activity-stream.asrouter.providers.onboarding", "\"{\\\"id\\\":\\\"onboarding\\\",\\\"type\\\":\\\"local\\\",\\\"localProvider\\\":\\\"OnboardingMessageProvider\\\",\\\"enabled\\\":false,\\\"exclude\\\":[]}\"", pgPrivacy, "onboarding messages off"),
  p("browser.topsites.contile.enabled", "false", pgPrivacy, "no sponsored top sites"),
  p("browser.translations.enable", "false", pgPrivacy, "no translation models from Remote Settings"),
  p("browser.ml.enable", "false", pgPrivacy, "no local ML engine and model downloads"),
  p("extensions.webcompat.enable_shims", "false", pgPrivacy, "no web-compat shims", "some sites that need a shim for a blocked tracker break"),
  p("extensions.webcompat.perform_injections", "false", pgPrivacy, "no web-compat injections", "some sites that need a fix-up break"),
  p("extensions.pocket.enabled", "false", pgPrivacy, "no Pocket"),
  p("identity.fxaccounts.enabled", "false", pgPrivacy, "no Firefox Account service"),
  p("browser.uitour.enabled", "false", pgPrivacy, "no UITour"),
  p("extensions.systemAddon.update.enabled", "false", pgPrivacy, "no system add-on updates"),
  p("extensions.systemAddon.update.url", "\"\"", pgPrivacy, "no system add-on update server"),
  p("media.gmp-manager.updateEnabled", "false", pgPrivacy, "no plugin updates"),
  p("media.gmp-widevinecdm.autoupdate", "false", pgPrivacy, "no Widevine updates"),
  p("media.gmp-widevinecdm.visible", "false", pgPrivacy, "Widevine is not offered"),
  p("media.gmp-gmpopenh264.autoupdate", "false", pgPrivacy, "no OpenH264 updates"),
  p("services.settings.poll_interval", "315360000", pgPrivacy, "Remote Settings is polled once in ten years, not daily"),
  p("security.remote_settings.crlite_filters.enabled", "false", pgPrivacy, "no CRLite filter download", "revoked certificates are checked by OCSP/not at all"),
  p("security.pki.crlite_mode", "0", pgPrivacy, "CRLite off"),
  p("security.OCSP.enabled", "0", pgPrivacy, "no OCSP requests to certificate authorities", "revoked certificates are not detected"),
  p("network.dns.disablePrefetch", "true", pgPrivacy, "no DNS prefetch"),
  p("network.prefetch-next", "false", pgPrivacy, "no link prefetch"),
  p("network.predictor.enabled", "false", pgPrivacy, "no network predictor"),
  p("network.http.speculative-parallel-limit", "0", pgPrivacy, "no speculative connections"),
  p("browser.send_pings", "false", pgPrivacy, "no ping attributes"),
  p("privacy.trackingprotection.enabled", "false", pgPrivacy, "no tracking-protection list download"),
  p("privacy.trackingprotection.socialtracking.enabled", "false", pgPrivacy, "no list download"),
  p("browser.contentblocking.database.enabled", "false", pgPrivacy, "no content blocking log"),
  p("media.gmp-provider.enabled", "false", pgPrivacy, "no download of the OpenH264 and Widevine plugins", "no H.264 in WebRTC, no DRM video"),
  p("media.gmp-manager.url", "\"\"", pgPrivacy, "no plugin manager server"),
  p("media.gmp-gmpopenh264.enabled", "false", pgPrivacy, "no OpenH264 download"),
  p("media.gmp-widevinecdm.enabled", "false", pgPrivacy, "no Widevine download"),
  p("browser.migrate.interactions.bookmarks", "false", pgPrivacy, "no import prompts"),
  p("network.http.referer.XOriginPolicy", "0", pgPrivacy, "default referrer behaviour"),
  # ---- procs
  p("dom.ipc.processCount", "1", pgProcs, "one content process for all tabs", "one crashing or hung page takes all tabs of that instance with it"),
  p("dom.ipc.processCount.webIsolated", "1", pgProcs, "the same for site-isolated processes"),
  p("fission.webContentIsolationStrategy", "0", pgProcs, "no per-site processes (Fission off)", "no site isolation: not a security boundary between sites"),
  p("fission.autostart", "false", pgProcs, "Fission off (old name; ignored by recent versions)"),
  p("dom.ipc.processPrelaunch.enabled", "false", pgProcs, "no spare content process kept waiting"),
  p("dom.ipc.processPreload.enabled", "false", pgProcs, "no preloaded process"),
  p("dom.ipc.keepProcessesAlive.web", "0", pgProcs, "no kept-alive spare processes"),
  p("browser.preferences.defaultPerformanceSettings.enabled", "false", pgProcs, "keep the settings above"),
  p("layers.gpu-process.enabled", "false", pgProcs, "no separate GPU process"),
  p("gfx.webrender.software", "true", pgProcs, "software rendering, no GPU process or driver"),
  p("media.rdd-process.enabled", "false", pgProcs, "no separate media decoder process"),
  p("media.utility-process.enabled", "false", pgProcs, "no utility process for media"),
  p("network.process.enabled", "false", pgProcs, "no separate socket process (ignored by versions where it is always on)"),
  p("extensions.webextensions.remote", "false", pgProcs, "no extension process"),
  p("dom.ipc.forkserver.enable", "false", pgProcs, "no fork server process"),
  # ---- caches
  p("browser.cache.memory.enable", "false", pgCaches, "no in-memory HTTP cache", "repeat loads of one page re-download it"),
  p("browser.cache.memory.capacity", "0", pgCaches, "memory cache size 0"),
  p("browser.cache.disk.enable", "false", pgCaches, "no disk cache", "repeat loads re-download"),
  p("browser.cache.disk.capacity", "0", pgCaches, "disk cache size 0"),
  p("browser.cache.disk_cache_ssl", "false", pgCaches, "no disk cache for https"),
  p("browser.cache.offline.enable", "false", pgCaches, "no offline application cache"),
  p("browser.cache.frecency_experiment", "0", pgCaches, "default cache policy"),
  p("image.cache.size", "1048576", pgCaches, "image cache of 1 MB"),
  p("image.mem.surfacecache.max_size_kb", "16384", pgCaches, "decoded image cache of 16 MB", "large pages decode images again when they scroll back into view"),
  p("image.mem.max_decoded_image_kb", "16384", pgCaches, "one decoded image may take 16 MB at most", "very large images are not shown"),
  p("image.mem.decodeondraw", "true", pgCaches, "decode images when drawn, not when loaded"),
  p("image.mem.discardable", "true", pgCaches, "decoded images may be discarded"),
  p("browser.sessionhistory.max_entries", "2", pgCaches, "two entries of history per tab", "history.back() past one page does not work"),
  p("browser.sessionhistory.max_total_viewers", "0", pgCaches, "back/forward cache off", "going back reloads the page"),
  p("fission.bfcacheInParent", "false", pgCaches, "no bfcache in the parent"),
  p("places.history.enabled", "false", pgCaches, "no history database", "no :visited links"),
  p("browser.formfill.enable", "false", pgCaches, "no form history"),
  p("browser.sessionstore.interval", "2147483", pgCaches, "session store written (almost) never"),
  p("browser.sessionstore.privacy_level", "2", pgCaches, "no session data kept"),
  p("browser.tabs.unloadOnLowMemory", "false", pgCaches, "tab unloading stays OFF: an unloaded tab has no browsing context and the pool would see 'no such window'", "(on: tabs the pool keeps are discarded under memory pressure)"),
  p("network.http.rcwn.enabled", "false", pgCaches, "no racing of cache and network"),
  p("network.dnsCacheEntries", "50", pgCaches, "a small DNS cache"),
  p("network.http.max-persistent-connections-per-server", "4", pgCaches, "fewer kept connections"),
  p("dom.storage.default_quota", "1024", pgCaches, "5 MB localStorage per origin becomes 1 MB", "pages that store more than 1 MB fail"),
  p("browser.cache.check_doc_frequency", "3", pgCaches, "default"),
  # ---- js
  p("javascript.options.mem.gc_incremental_slice_ms", "5", pgJs, "short GC slices"),
  p("javascript.options.mem.gc_allocation_threshold_mb", "16", pgJs, "collect after 16 MB of allocation, not more"),
  p("javascript.options.mem.gc_min_empty_chunk_count", "1", pgJs, "give empty GC chunks back to the OS sooner"),
  p("javascript.options.mem.gc_max_empty_chunk_count", "2", pgJs, "the same"),
  p("javascript.options.mem.gc_high_frequency_time_limit_ms", "500", pgJs, "leave the high-frequency GC mode sooner"),
  p("javascript.options.mem.gc_low_frequency_heap_growth", "120", pgJs, "the heap may grow 20 percent before the next GC"),
  p("javascript.options.mem.gc_high_frequency_large_heap_growth", "130", pgJs, "the same for large heaps"),
  p("javascript.options.mem.nursery.max_kb", "4096", pgJs, "a 4 MB nursery", "more minor GCs on allocation-heavy pages"),
  p("javascript.options.mem.high_water_mark", "32", pgJs, "GC when the JS heap passes 32 MB (the old pref name)"),
  p("javascript.options.baselinejit", "false", pgJs, "no baseline JIT: less code memory, much slower JavaScript", "JS-heavy pages are several times slower"),
  p("javascript.options.ion", "false", pgJs, "no Ion JIT: less code memory", "JS-heavy pages are slower"),
  p("javascript.options.wasm_baselinejit", "false", pgJs, "no wasm baseline JIT", "WebAssembly is slow"),
  # ---- media, animation, prefetch, workers
  p("permissions.default.image", "2", pgMedia, "block all images", "pages that need an image (CAPTCHAs, image tests) do not get it"),
  p("image.animation_mode", "\"none\"", pgMedia, "GIFs do not animate"),
  p("webgl.disabled", "true", pgMedia, "no WebGL", "no 3D pages, and some bot checks fail"),
  p("webgl.enable-webgl2", "false", pgMedia, "no WebGL 2"),
  p("media.peerconnection.enabled", "false", pgMedia, "no WebRTC (no IP leaks, no ICE traffic)", "no video calls"),
  p("media.navigator.enabled", "false", pgMedia, "no getUserMedia"),
  p("media.autoplay.default", "5", pgMedia, "autoplay blocked, also muted", "pages that play on load do not"),
  p("media.autoplay.blocking_policy", "2", pgMedia, "strict autoplay blocking"),
  p("media.hardware-video-decoding.enabled", "false", pgMedia, "no hardware video decoding"),
  p("media.eme.enabled", "false", pgMedia, "no DRM", "no Netflix-style video"),
  p("media.webspeech.synth.enabled", "false", pgMedia, "no speech synthesis"),
  p("general.smoothScroll", "false", pgMedia, "no smooth scrolling animation"),
  p("layout.css.prefers-reduced-motion.enabled", "true", pgMedia, "pages see prefers-reduced-motion"),
  p("ui.prefersReducedMotion", "1", pgMedia, "reduced motion"),
  p("dom.serviceWorkers.enabled", "false", pgMedia, "no service workers", "sites that need one do not work offline or at all"),
  p("dom.push.enabled", "false", pgMedia, "no push"),
  p("dom.webnotifications.enabled", "false", pgMedia, "no notifications"),
  p("dom.webnotifications.serviceworker.enabled", "false", pgMedia, "no notifications"),
  p("dom.battery.enabled", "false", pgMedia, "no battery API"),
  p("dom.gamepad.enabled", "false", pgMedia, "no gamepad API"),
  p("dom.vr.enabled", "false", pgMedia, "no WebVR"),
  p("dom.webaudio.enabled", "false", pgMedia, "no Web Audio", "audio pages and some fingerprinting scripts fail"),
  p("browser.preload", "false", pgMedia, "no preloading"),
  p("network.preload", "false", pgMedia, "no preload hints"),
  p("network.http.speculative-parallel-limit", "0", pgMedia, "no speculative connections"),
]

proc render*(pref: Pref, port: int): string =
  "user_pref(\"" & pref.name & "\", " & pref.value.replace("{port}", $port) & ");"

proc userJs*(port: int, groups: set[PrefGroup], extra: seq[string] = @[]): string =
  ## the user.js of a scraper profile
  result = "// written by the engine; this profile is the engine's alone\n"
  var seen = initTable[string, bool]()
  for pr in prefTable:
    if pr.group in groups and not seen.hasKey(pr.name):
      seen[pr.name] = true
      result.add pr.render(port) & "\n"
  for e in extra: result.add e & "\n"

proc prefTableMarkdown*(): string =
  ## the table: pref, value, why, what it can break, the measured effect
  result = "| group | pref | value | why | can break | measured effect |\n|---|---|---|---|---|---|\n"
  for pr in prefTable:
    result.add "| " & $pr.group & " | `" & pr.name & "` | `" & pr.value & "` | " & pr.why & " | " & (if pr.breaks.len > 0: pr.breaks else: "") &
      " | " & (if pr.measured.len > 0: pr.measured else: "group: " & groupEffect[pr.group]) & " |\n"

type
  LaunchFlags* = object
    headless*: bool
    marionette*: bool
    noRemote*: bool
    safeMode*: bool
    privateWindow*: bool
    allowSystemAccess*: bool   ## --remote-allow-system-access: lets Marionette run chrome-context scripts

  ScrubLevel* = enum slNone = "none", slContent = "content", slFull = "full"

  EngineConfig* = object
    zen*: string               ## the browser binary
    profileRoot*: string       ## each instance gets profileRoot/inst<N>
    basePort*: int             ## instance N listens on basePort + N
    instances*: int
    maxTabs*: int              ## per instance
    navTimeoutMs*: int
    cmdTimeoutMs*: int
    startTimeoutMs*: int
    flags*: LaunchFlags
    groups*: set[PrefGroup]
    scrub*: ScrubLevel
    parserPath*: string        ## the Mojo worker; "" uses std/json
    verifyParser*: bool        ## cross-check every frame against std/json
    maxRetries*: int
    backoffMs*: int
    queueCap*: int
    defaultDelayMs*: int       ## politeness delay per domain between two starts
    wedgeMs*: int              ## a job running longer than this is a wedged instance
    minimizeEvery*: int        ## memory-pressure notification every N jobs (0: never)
    recycleMb*: int            ## replace a browser whose PSS stays above this after a memory-pressure (0: never)
    recycleJobs*: int          ## replace a browser after this many jobs (0: never)
    logDir*: string
    metricsFile*: string
    deadFile*: string

proc defaultConfig*(): EngineConfig =
  EngineConfig(
    zen: "", profileRoot: getTempDir() / "engine-profiles", basePort: 2828, instances: 1, maxTabs: 4,
    navTimeoutMs: 10000, cmdTimeoutMs: 15000, startTimeoutMs: 60000,
    flags: LaunchFlags(headless: true, marionette: true, noRemote: true, safeMode: false, privateWindow: false, allowSystemAccess: true),
    groups: {pgRequired, pgPrivacy, pgProcs, pgCaches, pgJs, pgMedia},
    scrub: slContent, parserPath: "", verifyParser: false,
    maxRetries: 2, backoffMs: 200, queueCap: 512, defaultDelayMs: 0, wedgeMs: 30000, minimizeEvery: 0, recycleMb: 0, recycleJobs: 0,
    logDir: "", metricsFile: "", deadFile: "")

proc launchArgs*(f: LaunchFlags, profile: string): seq[string] =
  ## The flags, in the order Firefox wants them. There is no flag for the Marionette
  ## port: it is the pref marionette.port, written to user.js (see userJs).
  if f.headless: result.add "--headless"
  if f.marionette: result.add "--marionette"
  if f.noRemote: result.add "--no-remote"
  if f.safeMode: result.add "-safe-mode"
  if f.allowSystemAccess: result.add "--remote-allow-system-access"
  result.add @["-profile", profile]
  if f.privateWindow: result.add "-private-window"

proc profileDir*(cfg: EngineConfig, inst: int): string = cfg.profileRoot / ("inst" & $inst)

proc writeProfile*(cfg: EngineConfig, inst: int) =
  ## a fresh profile folder with the user.js; an old one is removed first
  let d = cfg.profileDir(inst)
  removeDir(d)
  createDir(d)
  writeFile(d / "user.js", userJs(cfg.basePort + inst, cfg.groups))

proc parseGroups(s: string): set[PrefGroup] =
  for part in s.split({',', ' '}):
    let t = part.strip
    if t.len == 0: continue
    var found = false
    for g in PrefGroup:
      if $g == t: result.incl g; found = true
    if not found: raise newException(ValueError, "unknown pref group: " & t)

proc loadIni*(cfg: var EngineConfig, path: string) =
  ## [engine] section of a parsecfg file; keys are the field names
  var p: CfgParser
  let fs = newFileStream(path, fmRead)
  if fs == nil: raise newException(IOError, "cannot read " & path)
  open(p, fs, path)
  var section = ""
  while true:
    let e = p.next
    case e.kind
    of cfgEof: break
    of cfgSectionStart: section = e.section
    of cfgKeyValuePair:
      if section != "engine": continue
      let v = e.value
      case e.key
      of "zen": cfg.zen = v
      of "profileRoot": cfg.profileRoot = v
      of "basePort": cfg.basePort = parseInt(v)
      of "instances": cfg.instances = parseInt(v)
      of "maxTabs": cfg.maxTabs = parseInt(v)
      of "navTimeoutMs": cfg.navTimeoutMs = parseInt(v)
      of "cmdTimeoutMs": cfg.cmdTimeoutMs = parseInt(v)
      of "retries": cfg.maxRetries = parseInt(v)
      of "backoffMs": cfg.backoffMs = parseInt(v)
      of "queueCap": cfg.queueCap = parseInt(v)
      of "delayMs": cfg.defaultDelayMs = parseInt(v)
      of "wedgeMs": cfg.wedgeMs = parseInt(v)
      of "minimizeEvery": cfg.minimizeEvery = parseInt(v)
      of "recycleMb": cfg.recycleMb = parseInt(v)
      of "recycleJobs": cfg.recycleJobs = parseInt(v)
      of "scrub":
        case v
        of "none": cfg.scrub = slNone
        of "content": cfg.scrub = slContent
        of "full": cfg.scrub = slFull
        else: raise newException(ValueError, "scrub: none, content or full")
      of "parser": cfg.parserPath = v
      of "groups": cfg.groups = parseGroups(v)
      of "safeMode": cfg.flags.safeMode = parseBool(v)
      of "privateWindow": cfg.flags.privateWindow = parseBool(v)
      of "headless": cfg.flags.headless = parseBool(v)
      of "allowSystemAccess": cfg.flags.allowSystemAccess = parseBool(v)
      else: raise newException(ValueError, "unknown key in [engine]: " & e.key)
    of cfgOption: discard
    of cfgError: raise newException(ValueError, e.msg)
  close(p)
