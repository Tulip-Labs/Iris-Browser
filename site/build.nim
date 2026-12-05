## The website: Nim writes every page and the stylesheet, and compiles the theme script
## and the portrait (nim js). Nothing it makes is committed; CI builds it and publishes it.
##   nim r site/build.nim [OUT]        (default: site/_site)
import std/[os, osproc, strutils]
import style

const Repo = "https://github.com/Tulip-Labs/Iris-Browser"
const Base = "/Iris-Browser/"

const Head = """<!DOCTYPE html>
<html lang="en" data-theme="light">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>@TITLE@</title>
<meta name="description" content="@DESC@">
<meta name="theme-color" content="#F8F3E8" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#110607" media="(prefers-color-scheme: dark)">
<link rel="canonical" href="https://tulip-labs.github.io/Iris-Browser/@PATH@">
<link rel="icon" type="image/svg+xml" href="@UP@assets/iris.svg">
<meta property="og:type" content="website">
<meta property="og:title" content="@TITLE@">
<meta property="og:description" content="@DESC@">
<meta property="og:url" content="https://tulip-labs.github.io/Iris-Browser/@PATH@">
<link rel="stylesheet" href="@UP@style.css">
<script src="@UP@assets/site.js"></script>
</head>
<body>
"""

proc header(up, current: string): string =
  proc item(href, name, key: string): string =
    "<li><a href=\"" & href & "\"" & (if key == current: " aria-current=\"page\"" else: "") & ">" & name & "</a></li>\n"
  "<header class=\"top\">\n<div class=\"wrap\">\n" &
  "<a class=\"brand\" href=\"" & up & "index.html\" aria-label=\"Iris, home\"><img src=\"" & up & "assets/iris.svg\" alt=\"\">IRIS <small>ΑΓΓΕΛΟΣ</small></a>\n<ul class=\"nav\">\n" &
  (if current == "home": item("#window", "Window", "") & item("#say", "Say it", "") & item("#rest", "Tabs", "") & item("#install", "Install", "") else: "") &
  item(up & "docs/index.html", "Docs", "docs") & item(Repo, "GitHub", "") &
  "</ul>\n<button class=\"theme\" type=\"button\" aria-label=\"Switch between day and night\">[ Night ]</button>\n</div>\n</header>\n"

proc footer(up: string, extra = ""): string =
  "<footer class=\"foot\">\n<span>Iris, by Tulip Labs. GPL-3.0.</span>\n<span><a href=\"" & up & "index.html\">Home</a> · <a href=\"" & up & "docs/index.html\">Docs</a> · <a href=\"" & Repo & "/issues\">Issues</a> · <a href=\"" & Repo & "/blob/main/PRIVACY.md\">Privacy</a> · <a href=\"" & Repo & "/blob/main/THIRD_PARTY_NOTICES.md\">Credits</a></span>\n" & extra & "</footer>\n"

proc page(title, desc, path, up, body: string): string =
  Head.replace("@TITLE@", title).replace("@DESC@", desc).replace("@PATH@", path).replace("@UP@", up) & body & "</body>\n</html>\n"

const Sample = """<pre class="sample" aria-label="A conversation: the question, Iris's steps, what it found, then the spaces and the input">
<b>HOME</b> <i>/</i> what did I watch yesterday
<i>─────────────────────────────────────────────────────</i>
<i>YOU    </i> what did I watch yesterday
<i>STEPS  </i> <u>Α</u> RECALL   yesterday
<i>       </i> <u>Β</u> PLAN     rules: recall
<i>       </i> <u>Γ</u> CHECK    1 step agrees with what is open
<i>IRIS   </i> 2 things, from yesterday.
<i>FOUND  </i> YOUTUBE.COM
<i>       </i> <b>▌</b>lofi beats - YouTube
<i>       </i> An open tab, last seen YESTERDAY 21:10.   <b>[ RESUME ]</b>
<i>─────────────────────────────────────────────────────</i>
<b>■ HOME 5 ▴</b>  ■ WORK 1 ▴  ◆ PRIVATE ▴  + SPACE
<i>&gt;</i> Say where to go, or what you want to find   <b>[ SEND ↵ ]</b> [■] [↓]</pre>
"""

## p5.js from a CDN, pinned by its hash (a changed file does not run), then the portrait
const P5Scripts = """<script src="https://cdn.jsdelivr.net/npm/p5@1.11.2/lib/p5.min.js" integrity="sha384-fN6ZTti0XTr3VpiB6wpl+XOK8SAd8oa3WaMuDrOIQh7x1KuAXYjsp8nQag3IQ5xR" crossorigin="anonymous"></script>
<script src="assets/portrait.js"></script>
"""

proc home(): string =
  var b = header("", "home")
  b.add """
<main id="main" class="wrap">
<section class="hero">
<div>
<div class="eyebrow">ΙΡΙΣ ΑΓΓΕΛΟΣ</div>
<h1 class="banner">WHERE<br>TO<span>?</span></h1>
<p class="lede">Iris is a browser you talk to. Say where to go, or what you want to find, and Iris carries it to the web. No address bar, no tab strip: one window, one conversation.</p>
<div class="cta">
<a class="btn solid" href="#install">Install</a>
<a class="btn" href="""" & Repo & """">Source</a>
</div>
</div>
<div class="art">
<figure class="portrait">
<div id="portrait" role="img" aria-label="Iris, the messenger of the gods, drawn in characters"></div>
<p class="cap"><span>move the pointer, click</span><span>Iris, in characters</span></p>
</figure>
<figure class="window">
""" & Sample & """
<p class="cap"><span>what the window looks like</span><span>drawn in characters</span></p>
</figure>
</div>
</section>

<section class="s" id="window">
<h2><b>Α</b>The window</h2>
<div>
<h3>Everything happens in the chat.</h3>
<p>What you type goes on the right. What Iris does comes back as a few short steps, then as a card you can open. A page opens over the chat; [CHAT] on the page brings the conversation back.</p>
<div class="cols">
<div><h3>Spaces</h3><p>A strip above the input, as many as you want. Each space is a dropdown of its tabs and chats. Each keeps its own cookies, storage and sign-ins, and Private keeps nothing.</p></div>
<div><h3>Nothing else on screen</h3><p>No bar on the left. The palette and the downloads are two buttons beside the input.</p></div>
<div><h3>In characters</h3><p>The whole interface is a grid of characters on a Swiss layout, drawn by Iris's own renderer: cream and crimson by day, black, crimson and gold by night.</p></div>
</div>
</div>
</section>

<section class="s" id="say">
<h2><b>Β</b>Say it</h2>
<div>
<h3>Sentences, not commands.</h3>
<p>There are no slash commands. Iris reads what you wrote, plans the steps, checks the plan against what is open, and only then acts.</p>
<table>
<thead><tr><th>You say</th><th>Iris does</th></tr></thead>
<tbody>
<tr><td>open odin-lang.org</td><td>Opens the site in the current space.</td></tr>
<tr><td>search rust borrow checker</td><td>Searches the web.</td></tr>
<tr><td>youtube lofi beats</td><td>Searches YouTube.</td></tr>
<tr><td>what did I watch yesterday</td><td>Looks through your chats and open tabs, by date, and shows what it found.</td></tr>
<tr><td>go back to the video I had open</td><td>Finds the tab and resumes it where you left it.</td></tr>
<tr><td>new space called Study</td><td>Makes a space and moves the conversation into it.</td></tr>
<tr><td>I am done with the news tab</td><td>Finishes that tab (the only way a tab ends).</td></tr>
<tr><td>night palette, show my downloads</td><td>Changes the palette; opens the downloads.</td></tr>
</tbody>
</table>
<p class="fine">When a sentence is unclear, Iris asks one question instead of guessing. Iris keeps no page history: what it can recall is your own chats and the tabs that are open.</p>
</div>
</section>

<section class="s" id="think">
<h2><b>Γ</b>How it thinks</h2>
<div>
<h3>Four stages, and the last one can say no.</h3>
<div class="cols">
<div><h3>Recall</h3><p>Your chats and tabs are searched with BM25, with their dates: "last week" and "3 days ago" mean what they say.</p></div>
<div><h3>Plan</h3><p>A small local model (FunctionGemma) turns the sentence into tool calls. Without the model file, plain rules do it.</p></div>
<div><h3>Check and repair</h3><p>Each call must fit its schema and what is true: the tab exists, the name is unique, the address opens. If not, the plan is repaired, up to three times, with the reason.</p></div>
</div>
<p class="fine">The model is optional and runs on your computer. Voice is optional too (see below); embeddings are not built yet.</p>
</div>
</section>

<section class="s" id="rest">
<h2><b>Δ</b>Tabs</h2>
<div>
<h3>Leaving a page does not close it.</h3>
<p>A tab stays until you finish it, and every tab stays awake. Your tabs are a list at the left of the page (pinned first), which folds to a strip in a narrow window. Tabs do not sleep yet.</p>
</div>
</section>

<section class="s" id="privacy">
<h2><b>Ε</b>Privacy</h2>
<div>
<ul class="plain">
<li><strong>Ads and trackers are blocked</strong> in the page engine, with Brave's adblock-rust and uBlock Origin's lists, before a request leaves.</li>
<li><strong>No history, no bookmarks, no add-ons of yours.</strong> The one thing Iris keeps is your chats, in one file on your computer.</li>
<li><strong>No account, no telemetry.</strong> The only things Iris asks for are the newest release of Iris from GitHub and the newest Stable of Chromium from Google, each at most once a day. <a href="""" & Repo & """/blob/main/PRIVACY.md">The privacy page</a> says the rest.</li>
</ul>
</div>
</section>

<section class="s" id="install">
<h2><b>Ϛ</b>Install</h2>
<div>
<h3>Linux, as a Flatpak.</h3>
<p>Download <code>Iris-Cef-x86_64.flatpak</code> from the newest release on the <a href="""" & Repo & """/releases">releases page</a>, then:</p>
<pre><code>flatpak install --user Iris-Cef-x86_64.flatpak
flatpak run io.github.tulip_labs.Iris.Cef</code></pre>
<p class="fine">It needs the GNOME 50 runtime and a Wayland session. There is no X11 and no GTK. <a href="docs/index.html#build">Build it from source</a>, or read <a href="docs/index.html">the docs</a>.</p>
</div>
</section>

""" & footer("", "<span>Portrait animation: p5.js, LGPL-2.1.</span>\n") & "</main>\n" & P5Scripts
  page("Iris: a browser you talk to",
       "Iris is a chat-style browser for Linux. Say where to go or what to find; Iris plans it, checks it, and does it. Odin, Wayland and Chromium, drawn in characters.",
       "", "", b)

proc docs(): string =
  var b = header("../", "docs")
  b.add """
<div class="wrap docs">
<nav aria-label="On this page">
<p>On this page</p>
<a href="#install">Install</a>
<a href="#chat">The chat</a>
<a href="#say">Say it</a>
<a href="#think">How it thinks</a>
<a href="#model">The model</a>
<a href="#spaces">Spaces</a>
<a href="#rest">Tabs</a>
<a href="#dates">Dates</a>
<a href="#shields">Shields</a>
<a href="#look">The look</a>
<a href="#build">Build</a>
<a href="#trouble">When something is wrong</a>
</nav>

<main id="main" class="prose">
<h1>Docs</h1>
<p>Iris is a browser for Linux made of characters: Odin, Wayland and Chromium, with no GTK and no X11. It works on any Wayland desktop (KDE Plasma, GNOME, niri, sway); X11 sessions are not supported. Its core is Rust, its tools are Mojo and Nim. These pages say how to install it, how its chat works, and how to build it.</p>

<h2 id="install"><span class="l">Α</span>Install</h2>
<p>Download <code>Iris-Cef-x86_64.flatpak</code> from the newest release on the <a href=""" & "\"" & Repo & """/releases">releases page</a>:</p>
<pre><code>flatpak install --user Iris-Cef-x86_64.flatpak
flatpak run io.github.tulip_labs.Iris.Cef</code></pre>
<p>The file name and the app id keep the first engine's name so that installed copies find their updates. It carries a private copy of sway, which Iris runs and ends with itself, and not the web engine: the first time it starts, Iris downloads the latest Stable of Chrome for Testing (about 200 MB, so it needs network once), tries it and keeps it in its own folder, apart from everything else. About once a day it checks whether a newer Stable is out, downloads it in the background and switches at the next start, never under a running browser; the version before is kept to go back to. Iris never redistributes Chromium. Chrome for Testing publishes no checksums, so the download is protected by HTTPS to Google's host and by nothing more. It needs the GNOME 50 runtime and a Wayland session (any desktop: KDE Plasma, GNOME, niri, sway; not X11). Once a day Iris also asks GitHub for the newest release and tells you when there is one; it never installs Iris by itself. On niri 26.04 and newer the blur behind the window comes on by itself.</p>

<h2 id="chat"><span class="l">Β</span>The chat</h2>
<p>A new tab opens a conversation. What you type goes on the right. What Iris does comes back as a few steps, and what it found as a card with one button: <strong>Open</strong>, or <strong>Resume</strong> for a tab that was resting. A page has its own header with <code>[&lt;] [&gt;] [↻]</code>, <code>[DONE]</code> (finish this tab) and <code>[CHAT]</code> (back to the conversation).</p>
<p>Messages carry the time they were sent, and a line marks each new day. The input is at the foot of the window, with <code>SEND</code>, the palette button and the downloads button beside it. Above it is the strip of spaces.</p>

<h2 id="say"><span class="l">Γ</span>Say it</h2>
<p>There are no slash commands. Write what you want. These are the things Iris can do, and a few ways to ask for each:</p>
<table>
<thead><tr><th>Tool</th><th>You might say</th></tr></thead>
<tbody>
<tr><td>open a page</td><td><code>open odin-lang.org</code>, <code>go to github.com</code>, or just the address.</td></tr>
<tr><td>search the web</td><td><code>search rust borrow checker</code>, <code>look up wayland protocols</code>.</td></tr>
<tr><td>search YouTube</td><td><code>youtube lofi beats</code>, <code>find odin talks on youtube</code>.</td></tr>
<tr><td>recall</td><td><code>what did I watch yesterday</code>, <code>that article about rust from last week</code>.</td></tr>
<tr><td>open a tab again</td><td><code>go back to the rust tab</code>, <code>resume the video</code>.</td></tr>
<tr><td>finish a tab</td><td><code>I am done with the news tab</code>.</td></tr>
<tr><td>new space</td><td><code>new space called Study</code>.</td></tr>
<tr><td>switch space</td><td><code>switch to Work</code>.</td></tr>
<tr><td>downloads</td><td><code>show my downloads</code>.</td></tr>
<tr><td>palette</td><td><code>night palette</code>, <code>next palette</code>.</td></tr>
</tbody>
</table>
<p>A sentence with several parts becomes several steps: <code>find odin on youtube and then search odin-lang docs</code>.</p>

<h2 id="think"><span class="l">Δ</span>How it thinks</h2>
<p>Every sentence goes through the same four stages. Each is shown as a step in the chat when something interesting happened in it.</p>
<ol>
<li><strong>Recall.</strong> Your chats and your tabs are indexed in memory and searched with BM25 (k1 1.2, b 0.75). Words like <em>video</em> or <em>music</em> widen the query to the kinds of site they mean, and the dates in the sentence narrow it. A private space is searched only from inside it.</li>
<li><strong>Plan.</strong> The planner turns the sentence and what recall found into a list of tool calls. With a FunctionGemma model installed it plans; otherwise a rules planner does.</li>
<li><strong>Check.</strong> Each call must match its schema (required arguments, types), and the plan is run on a copy of the world: a tab to finish must exist, a name must point at one thing, an address must be one Iris will open.</li>
<li><strong>Repair.</strong> A plan that fails the check is repaired with the reason, up to three tries, and the next planner is given the failure. If it still fails, Iris says what it could not do and asks one question.</li>
</ol>
<p>The ontology behind the check is small and explicit: a site is a video, music, call, chat, search or reference site; a tab is start, live or resting; video, music and calls play media. The rules that follow from it (a media tab ends when you leave it; a private space is not indexed from outside) are code you can read in <code>linux/src/world.odin</code>.</p>

<h2 id="model"><span class="l">Ε</span>The model</h2>
<p>The planner can use FunctionGemma 270M through llama.cpp. Iris does not ship the weights.</p>
<ul>
<li>Put <code>functiongemma-270m-it-Q8_0.gguf</code> in the <code>models</code> folder of Iris's data folder, or set <code>IRIS_MODEL</code> to its path.</li>
<li>Iris runs llama.cpp's <code>llama-completion</code> (an older build has only <code>llama-cli</code>, which Iris tries next) from your path, or the program in <code>IRIS_LLAMA</code>, with the temperature at 0. It keeps what the model worked out for the tool list in a cache file of about 12 MB in its cache folder, so a plan takes about a second.</li>
<li>Without the file, the rules planner runs and the chat says so in the PLAN step.</li>
</ul>
<p>Whatever the model plans is checked like any other plan. Embeddings for recall (potion-base) are not built yet.</p>

<h3 id="voice">Voice</h3>
<p>Optional, local, off until you use it. Beside the input are a mic and a speaker.</p>
<ul>
<li>Hold the mic and speak; let go, and what Moonshine (tiny, streaming) heard goes into the input. You read it and send it: it never runs by itself. A tap keeps it listening until the next tap.</li>
<li>The speaker reads each reply of Iris aloud, with Kokoro (82M). Esc stops it.</li>
<li>Without the models the buttons say how to install them: <code>nim r tools/voice_models.nim</code> fetches about 180 MB into <code>models/voice</code> in the data folder. Iris itself downloads nothing.</li>
<li>Both models run on your computer. Nothing is sent anywhere.</li>
</ul>
<p>CI checks it with the real models: a recorded voice is heard, Kokoro's speech is sound and the right length, and it works with the network cut off. Nobody has yet tried it with a real microphone and speakers. English only.</p>

<h2 id="spaces"><span class="l">Ζ</span>Spaces</h2>
<p>A space is a world apart: its tabs, cookies, storage, cache and sign-ins are its own. The strip above the input lists them; <code>+ SPACE</code> makes one, and there is no limit. Opening a space's dropdown shows its tabs (A) and its chats (B). The space of the conversation decides where a page opens. <strong>Private</strong> keeps nothing once its last tab is finished. There is no close button on a tab or a chat: a tab ends when you say so, and a chat stays.</p>

<h2 id="rest"><span class="l">Η</span>Tabs</h2>
<p>Leaving a page does not close it: a tab stays in its space until you finish it, and it keeps running. When a page is in front, the tabs of its space are a list at its left: pinned ones first, one row each with the site's letter, a close button and a pin; <strong>New tab</strong> is the last row. At 100 characters of width or more the list is open, in a narrower window it is a strip, and the button at its top flips that for the window. Tabs do not rest yet: each one keeps the memory of its page.</p>

<h2 id="dates"><span class="l">Θ</span>Dates</h2>
<p>Every message, tab and chat has a time. The chat shows a separator for each day (TODAY, YESTERDAY, WED 25 NOV, 25 NOV 2025) and the time of each message. Sentences can use them: <code>yesterday</code>, <code>last week</code>, <code>3 days ago</code>, a weekday. Dates are read in your time zone.</p>

<h2 id="shields"><span class="l">Ι</span>Shields</h2>
<p>Ads and trackers are blocked inside the engine, with Brave's adblock-rust and uBlock Origin's lists. Cookie banners are hidden, tracking parameters are stripped from links, and http addresses are tried over https first. <code>[SHIELD]</code> on a page turns the shield off for that site, or back on. Iris keeps no page history and no bookmarks, and has no add-ons.</p>

<h2 id="look"><span class="l">Κ</span>The look</h2>
<p>The window is a grid of characters on a Swiss layout: a label column beside a content column, hairline rules, lettered steps. It is light by default (Sanguine: cream, crimson and gold). The palette button goes to Sanguine night and on through the other palettes.</p>

<h2 id="build"><span class="l">Λ</span>Build</h2>
<p>You need Odin (dev-2026-11 or newer), a C compiler to link with, Rust (cargo, for the core in <code>core/</code>), Nim (for the build programs), the development files of libsoup 3, HarfBuzz, fontconfig, Wayland, xkbcommon, EGL and GLES, and sway to run against (Iris fetches its own Chromium).</p>
<pre><code>nim r linux/build.nim check-types   # type-check, no libraries needed
nim r linux/build.nim test          # the tests
nim r linux/build.nim               # a quick build to work on
nim r linux/build.nim release       # the optimised build
linux/iris</code></pre>
<p>Or the Flatpak, as CI builds it:</p>
<pre><code>flatpak-builder --user --install --force-clean build packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml</code></pre>
<p><code>iris --render-check frame.ppm</code> draws the interface off screen into image files, with no window, and checks that it answers clicks and keys.</p>
<p>The repository holds four languages. <strong>Odin</strong>: the browser, the shell and the terminal. <strong>Rust</strong>: the core (ad blocking and the chat store). <strong>Nim</strong>: the build and release programs, the binding generators, the ABI checks, the engine's fetcher test and this website. <strong>Mojo</strong>: the format-string check.</p>

<h2 id="trouble"><span class="l">Μ</span>When something is wrong</h2>
<ul>
<li><strong>Iris closed on its own.</strong> <code>crash.log</code> in the data folder says how every run ended, and why.</li>
<li><strong>It uses a lot of processor.</strong> Run <code>iris --perf</code> (or set <code>IRIS_PERF=1</code>): every five seconds it prints the frames per second, whether the GPU or the CPU draws, and the processor use.</li>
<li><strong>Protected video does not play.</strong> Iris does not ship or borrow a Widevine module, so DRM video stays off. Which proprietary codecs (H.264, AAC) a Chrome for Testing build plays has not been checked here.</li>
<li><strong>Anything else:</strong> <a href="""" & Repo & """/issues">open an issue</a>.</li>
</ul>
</main>
</div>
<div class="wrap">""" & footer("../") & "</div>\n"
  page("Docs · Iris", "How to install Iris, how its chat plans and checks what you say, and how to build it.", "docs/index.html", "../", b)

proc notFound(): string =
  var b = header(Base, "")
  b.add """
<main class="wrap" style="padding:96px 0">
<div class="eyebrow">ΙΡΙΣ ΑΓΓΕΛΟΣ</div>
<h1 class="banner">404</h1>
<p class="lede">There is no page here. Iris carries messages between worlds, but not to this address.</p>
<div class="cta"><a class="btn solid" href="""" & Base & """">Home</a><a class="btn" href="""" & Base & """docs/">Docs</a></div>
</main>
"""
  page("Not found · Iris", "This page does not exist.", "404.html", Base, b)

proc main() =
  let here = currentSourcePath().parentDir
  let outDir = if paramCount() > 0: paramStr(1) else: here / "_site"
  removeDir outDir
  createDir outDir / "assets"
  createDir outDir / "docs"
  writeFile(outDir / "index.html", home())
  writeFile(outDir / "docs/index.html", docs())
  writeFile(outDir / "404.html", notFound())
  writeFile(outDir / "style.css", Css)
  # the one icon: the vector eye in characters that the Flatpak installs
  copyFile(here.parentDir / "linux/resources/icons/hicolor/scalable/apps/io.github.tulip_labs.Iris.svg", outDir / "assets/iris.svg")
  for (src, dst) in [("theme.nim", "site.js"), ("portrait.nim", "portrait.js")]:
    let code = execCmd("nim js --hints:off --warnings:off -d:release --nimcache:" & quoteShell(getTempDir() / ("iris-site-" & dst)) &
                       " -o:" & quoteShell(outDir / "assets" / dst) & " " & quoteShell(here / src))
    if code != 0: quit(src & " did not compile", code)
    if not fileExists(outDir / "assets" / dst) or getFileSize(outDir / "assets" / dst) == 0:
      quit(dst & " is missing or empty")
  echo "site written to ", outDir

main()
