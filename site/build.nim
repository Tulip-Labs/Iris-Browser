## The website: Nim writes every page and the stylesheet. The colours come from
## design/tokens.edn (site/tokens.css, made by design/tokens.clj). Nothing it
## makes is committed; CI builds it and publishes it.
##   nim r site/build.nim [OUT]        (default: site/_site)
import std/[os, strutils]
import style

const Repo = "https://github.com/Tulip-Labs/Iris-Browser"
const Releases = Repo & "/releases"

const Head = """<!DOCTYPE html>
<html lang="en" data-accent="purple">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>@TITLE@</title>
<meta name="description" content="@DESC@">
<meta name="theme-color" content="#f4f4f5">
<link rel="canonical" href="https://tulip-labs.github.io/Iris-Browser/@PATH@">
<link rel="icon" type="image/svg+xml" href="@UP@assets/iris.svg">
<meta property="og:type" content="website">
<meta property="og:title" content="@TITLE@">
<meta property="og:description" content="@DESC@">
<meta property="og:image" content="https://tulip-labs.github.io/Iris-Browser/assets/screens/split.png">
<link rel="stylesheet" href="@UP@style.css">
<script src="@UP@assets/site.js" defer></script>
</head>
<body>
"""

proc header(up, current: string): string =
  proc item(href, name, key: string): string =
    "<li><a href=\"" & href & "\"" & (if key == current: " aria-current=\"page\"" else: "") & ">" & name & "</a></li>\n"
  "<header class=\"top\"><div class=\"wrap\">\n" &
  "<a class=\"brand\" href=\"" & up & "index.html\" aria-label=\"Iris, home\"><img src=\"" & up & "assets/iris.svg\" alt=\"\">Iris</a>\n<ul class=\"nav\">\n" &
  (if current == "home": item("#features", "Features", "") & item("#look", "Look", "") & item("#made", "How it is made", "") else: "") &
  item(up & "docs/index.html", "Docs", "docs") & item(Repo, "GitHub", "") &
  "<li><a class=\"cta\" href=\"" & up & "index.html#install\">Get Iris</a></li>\n</ul>\n</div></header>\n"

proc footer(up: string): string =
  "<footer class=\"foot\"><div class=\"wrap\">\n<span>Iris, by Tulip Labs. GPL-3.0. Built on Falkon, by KDE.</span>\n<span><a href=\"" & up &
  "docs/index.html\">Docs</a> · <a href=\"" & Repo & "/issues\">Issues</a> · <a href=\"" & Repo & "/blob/main/PRIVACY.md\">Privacy</a> · <a href=\"" &
  Repo & "/blob/main/THIRD_PARTY_NOTICES.md\">Credits</a></span>\n</div></footer>\n"

proc page(title, desc, path, up, body: string): string =
  Head.replace("@TITLE@", title).replace("@DESC@", desc).replace("@PATH@", path).replace("@UP@", up) & body & "</body>\n</html>\n"

proc card(title, text: string, extra = ""): string =
  "<div class=\"card rise\"><div class=\"dot\"><i></i></div><h3>" & title & "</h3><p>" & text & "</p>" & extra & "</div>\n"

proc figure(img, title, text: string): string =
  "<figure class=\"rise\"><img src=\"assets/screens/" & img & "\" alt=\"" & title & "\" loading=\"lazy\" width=\"1440\" height=\"900\"><figcaption><b>" &
  title & ".</b> " & text & "</figcaption></figure>\n"

proc home(): string =
  let chips = "<div class=\"chips\"><span class=\"chip\" style=\"--c:#3b82f6\">Personal</span><span class=\"chip\" style=\"--c:#f59e0b\">Work</span>" &
    "<span class=\"chip\" style=\"--c:#ec4899\">Social</span><span class=\"chip\" style=\"--c:#10b981\">School</span></div>"
  var b = header("", "home")
  b.add """<main>
<div class="hero wrap">
<img class="mark" src="assets/iris.svg" alt="">
<h1>A quiet browser.<br><em>Falkon</em> underneath.</h1>
<p class="lede">Iris is a light, monochrome browser for Linux. Falkon's engine renders the web; an interface of its own, drawn in Odin, stays out of the way. Containers, two ad blockers, split view.</p>
<div class="buttons"><a class="btn primary" href="#install">Get the Flatpak</a><a class="btn quiet" href="""" & Repo & """">Source on GitHub</a></div>
<div class="shot rise"><img src="assets/screens/split.png" alt="Iris with two pages side by side, one of them in the Work container" width="1440" height="900"></div>
</div>

<section id="features"><div class="wrap">
<h2>Used like Falkon. With more.</h2>
<p class="sub">Tabs, an address bar, back and forward: nothing to learn. What Iris adds is about keeping parts of your life apart and the web quiet.</p>
<div class="grid">
""" & card("Containers", "Each has its own cookies, storage and sign-ins, and its colour on the tab. Two accounts on one site, side by side.", chips) &
    card("Temporary containers", "A fresh container in one click (<kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>E</kbd>). It goes with its last tab, and so does everything it kept.") &
    card("Private, as a container", "No private windows. A private tab sits among the others and keeps nothing after its last tab closes, history included.") &
    card("Shields, two engines", "Falkon's AdBlock (EasyList, EasyPrivacy) and Brave's adblock-rust (uBlock Origin's lists) block together. Turn them off for the sites you choose.") &
    card("Split view", "Two tabs side by side, from different containers too. Drag the line between them (<kbd>Ctrl</kbd> <kbd>\\</kbd>).") &
    card("Tabs on top, or at the side", "A strip above the page, or a list beside it. One click in the menu.") &
    card("Searches in AI Mode", "What you type goes to Google's AI Mode by default, answers with their sources. Google, DuckDuckGo, Brave Search or Startpage instead, if you like.") &
    card("Falkon's engine", "Qt WebEngine (Chromium), with Falkon's passwords, form filling and downloads. Chromium's sandbox stays on, in the Flatpak too.") &
    """</div>
</div></section>

<section id="look"><div class="wrap">
<h2>Monochrome. Light. One colour.</h2>
<p class="sub">Greys carry the interface. One accent marks what is active and what is moving: purple, unless you pick another. Menus are frosted; where your desktop blurs behind windows, so does Iris.</p>
<div class="buttons" style="justify-content:flex-start;margin:-14px 0 30px">
<button class="btn quiet" data-pick="purple" style="color:#7c3aed">Purple</button><button class="btn quiet" data-pick="blue" style="color:#2563eb">Blue</button><button class="btn quiet" data-pick="teal" style="color:#0d9488">Teal</button><button class="btn quiet" data-pick="rose" style="color:#e11d48">Rose</button><button class="btn quiet" data-pick="graphite" style="color:#3f3f46">Graphite</button>
</div>
<div class="gallery">
""" & figure("start.png", "New tab", "Search, or one of the sites you open most.") &
    figure("containers.png", "Containers", "Brave's four to start with, temporary ones, a private tab, your own.") &
    figure("shields.png", "Shields", "What was blocked on this page, by which engine, and a switch for the site.") &
    figure("side.png", "Tabs at the side", "The same tabs, as a list beside the page.") &
    figure("settings.png", "Your accent", "Seven solid colours; the details and the motion follow.") &
    figure("private.png", "Private", "A tab like the others that forgets everything.") &
    """</div>
</div></section>

<section id="made"><div class="wrap">
<h2>How it is made</h2>
<p class="sub">Iris shows the engine's pages inside its own window: the engine draws into a private compositor, Iris shows what it draws, and everything else goes over one socket.</p>
<div class="stack">
<div class="lang rise"><b>Odin</b><span>The interface: tabs, toolbar, menus, the new-tab page. Its own Wayland client and OpenGL renderer; no GTK, no X11.</span></div>
<div class="lang rise"><b>C++ (Falkon)</b><span>iris-engine: Falkon's library, kept as an engine, on Qt WebEngine.</span></div>
<div class="lang rise"><b>Rust</b><span>The core: Brave's adblock-rust, and the store of containers, Shields and history.</span></div>
<div class="lang rise"><b>Nim</b><span>The build, the checks between the languages, and this website.</span></div>
<div class="lang rise"><b>Clojure</b><span>The design tokens: one file of colours and sizes, made into the app's and the site's.</span></div>
</div>
</div></section>

<section id="install"><div class="wrap">
<h2>Install</h2>
<p class="sub">Linux, on Wayland. Download <code>Iris-Cef-x86_64.flatpak</code> from the newest release, then:</p>
<div class="install">
<pre><code>flatpak install --user Iris-Cef-x86_64.flatpak
flatpak run io.github.tulip_labs.Iris.Cef</code></pre>
<pre><code># or build it yourself
git clone """ & Repo & """.git
cd Iris-Browser
nim r linux/build.nim release</code></pre>
</div>
<div class="buttons" style="justify-content:flex-start;margin-top:18px"><a class="btn primary" href="""" & Releases & """">Releases</a><a class="btn quiet" href="docs/index.html">Read the docs</a></div>
</div></section>
</main>
"""
  b.add footer("")
  page("Iris: a quiet browser, with Falkon underneath", "A light, monochrome browser for Linux on Falkon's engine: containers, temporary and private containers, two ad blockers, split view.", "", "", b)

proc docs(): string =
  var b = header("../", "docs")
  b.add """<main class="doc">
<h1>Docs</h1>
<p>Everything Iris does, briefly.</p>

<h2>Tabs and the address bar</h2>
<p>Type an address or a search; Enter opens what you typed, and the arrow keys pick a page from your history instead. Searches go to Google's AI Mode unless you choose another engine in the menu. Right-click a tab for its menu (reload, duplicate, mute, split, move to a container, close); middle-click closes it. Right-click <b>+</b> for a new tab in a container.</p>

<h2>Containers</h2>
<p>A container keeps its own cookies, storage, cache and sign-ins. Iris starts with Personal, Work, Social and School, as Brave does; add your own from the menu (<b>New container</b>), and each gets the next colour of the palette. A tab shows its container as a line of its colour, and as a chip at the start of the address bar.</p>
<ul>
<li><b>Temporary containers</b> are made on the spot and go, with everything they kept, when their last tab closes.</li>
<li><b>Private</b> is a container too: it keeps nothing on disk and records no history. There are no private windows.</li>
<li>A link can be opened in any container from the page's right-click menu.</li>
</ul>

<h2>Shields</h2>
<p>Two engines block together: Falkon's AdBlock with EasyList and EasyPrivacy, and Brave's adblock-rust with uBlock Origin's lists (filters, privacy, badware, quick fixes, unbreak; at <b>Aggressive</b> the cookie-notice and annoyance lists too). The shield in the address bar shows how many requests were blocked on the page and by which engine, and turns Shields off for that site (the page reloads). The level for every other site is in the same panel.</p>

<h2>Split view</h2>
<p><kbd>Ctrl</kbd> <kbd>\</kbd>, or the split button, shows another tab beside the current one; they may be in different containers. Click a page to give it the keyboard; drag the line between them to share the width.</p>

<h2>Keys</h2>
<ul class="keys">
<li><span>New tab</span><span><kbd>Ctrl</kbd> <kbd>T</kbd></span></li>
<li><span>Reopen closed tab</span><span><kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>T</kbd></span></li>
<li><span>New private tab</span><span><kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>P</kbd></span></li>
<li><span>New temporary container</span><span><kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>E</kbd></span></li>
<li><span>Close tab</span><span><kbd>Ctrl</kbd> <kbd>W</kbd></span></li>
<li><span>Address bar</span><span><kbd>Ctrl</kbd> <kbd>L</kbd> or <kbd>F6</kbd></span></li>
<li><span>Find in page</span><span><kbd>Ctrl</kbd> <kbd>F</kbd></span></li>
<li><span>Reload (bypass cache)</span><span><kbd>Ctrl</kbd> <kbd>R</kbd> (<kbd>Shift</kbd>)</span></li>
<li><span>Back, forward</span><span><kbd>Alt</kbd> <kbd>←</kbd> <kbd>→</kbd></span></li>
<li><span>Next, previous tab</span><span><kbd>Ctrl</kbd> <kbd>Tab</kbd></span></li>
<li><span>Tab 1 to 8, last</span><span><kbd>Ctrl</kbd> <kbd>1</kbd> to <kbd>9</kbd></span></li>
<li><span>Zoom</span><span><kbd>Ctrl</kbd> <kbd>+</kbd> <kbd>-</kbd> <kbd>0</kbd></span></li>
<li><span>Split view</span><span><kbd>Ctrl</kbd> <kbd>\</kbd></span></li>
<li><span>Save page, view source</span><span><kbd>Ctrl</kbd> <kbd>S</kbd>, <kbd>Ctrl</kbd> <kbd>U</kbd></span></li>
<li><span>Full screen</span><span><kbd>F11</kbd></span></li>
</ul>

<h2>What is kept, and where</h2>
<p>Iris keeps its containers, the sites where Shields are off, your history and the open tabs in one SQLite file in its data folder, readable by you alone. The engine keeps each container's cookies and storage in its own folder. Private and temporary containers keep nothing on disk. Iris asks GitHub once after it starts whether there is a newer release; that is all it sends anywhere on its own. See <a href="""" & Repo & """/blob/main/PRIVACY.md">PRIVACY.md</a>.</p>

<h2>Building</h2>
<pre><code>nim r linux/build.nim          # the core, the engine and the interface
nim r linux/build.nim test     # the tests
nim r linux/build.nim tokens   # design/tokens.edn into Odin and CSS (Babashka)
flatpak-builder --user --install --force-clean build packaging/flatpak/io.github.tulip_labs.Iris.Cef.yml</code></pre>
</main>
"""
  b.add footer("../")
  page("Iris: docs", "How Iris works: containers, Shields, split view, keys, what is kept.", "docs/", "../", b)

proc notFound(): string =
  var b = header("/Iris-Browser/", "")
  b.add "<main class=\"doc\" style=\"text-align:center\"><h1>Not here</h1><p>That page does not exist. <a href=\"/Iris-Browser/index.html\">Home</a>.</p></main>\n"
  b.add footer("/Iris-Browser/")
  page("Iris: not found", "Not found.", "404.html", "/Iris-Browser/", b)

proc main() =
  let here = currentSourcePath().parentDir
  let root = here.parentDir
  let outDir = if paramCount() > 0: paramStr(1) else: here / "_site"
  createDir outDir / "docs"
  createDir outDir / "assets/screens"
  writeFile(outDir / "index.html", home())
  writeFile(outDir / "docs/index.html", docs())
  writeFile(outDir / "404.html", notFound())
  # the tokens first (made from design/tokens.edn), then the site's own rules
  writeFile(outDir / "style.css", readFile(here / "tokens.css") & "\n" & Css)
  writeFile(outDir / "assets/site.js", Js)
  copyFile(root / "linux/resources/icons/hicolor/scalable/apps/io.github.tulip_labs.Iris.svg", outDir / "assets/iris.svg")
  copyFile(root / "linux/resources/fonts/SpaceGrotesk.ttf", outDir / "assets/SpaceGrotesk.ttf")
  for f in walkFiles(here / "assets/screens/*.png"):
    copyFile(f, outDir / "assets/screens" / extractFilename(f))
  echo "site: ", outDir

main()
