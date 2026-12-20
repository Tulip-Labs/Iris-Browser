## The website: Nim writes every page and the stylesheet (site/tokens.css
## holds the colours and radii, the same as the app's). Nothing it makes is
## committed; CI builds it and publishes it.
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
<meta property="og:image" content="https://tulip-labs.github.io/Iris-Browser/assets/screens/tableau.png">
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
  "<footer class=\"foot\"><div class=\"wrap\">\n<span>Iris, by Tulip Labs. GPL-3.0. Pages by Chromium, through CEF.</span>\n<span><a href=\"" & up &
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
  let chips = "<div class=\"chips\"><span class=\"chip\" style=\"--c:#6b9cf5\">@personal</span><span class=\"chip\" style=\"--c:#f2b25c\">@work</span>" &
    "<span class=\"chip\" style=\"--c:#e98bbd\">@shopping</span><span class=\"chip\" style=\"--c:#5cc5a0\">@dev</span><span class=\"chip\" style=\"--c:#6d6a8e\">@private</span></div>"
  var b = header("", "home")
  b.add """<main>
<div class="hero wrap">
<img class="mark" src="assets/iris.svg" alt="">
<h1>A calm browser.<br><em>#tags</em> and <em>@containers</em>.</h1>
<p class="lede">Iris is a light, airy browser for Linux, written in Rust. Chromium renders the web (CEF 158, with H.264 and AAC); an interface drawn with iced stays out of the way. No bookmark folders, no private windows: saved pages carry tags, and every tab lives in a container.</p>
<div class="buttons"><a class="btn primary" href="#install">Run it with Nix</a><a class="btn quiet" href="""" & Repo & """">Source on GitHub</a></div>
<div class="shot rise"><img src="assets/screens/tableau.png" alt="The Tableau: spaces, tags and saved pages on a new tab" width="1440" height="900"></div>
</div>

<section id="features"><div class="wrap">
<h2>One bar. Two prefixes.</h2>
<p class="sub">Tabs, a bar, back and forward: nothing to learn. In the bar, <b>#</b> means what a page is about and <b>@</b> means which session it lives in.</p>
<div class="grid">
""" & card("@containers", "Each keeps its own cookies, storage and sign-ins, and shows its colour on the tab. Type <code>@work</code> in the bar to open there; type a new name and it is made.", chips) &
    card("@private", "Private is a container, not a window. Its tabs sit among the others, keep everything in memory, and take it with them when the last one closes. <code>@anon:bank</code> makes another.") &
    card("#tags, not folders", "<kbd>Ctrl</kbd> <kbd>D</kbd> saves a page with a few tags. <code>#rust #docs</code> in the bar finds it again, with <code>@work</code> to narrow it down.") &
    card("The Tableau", "A new tab is a calm page of your spaces, your tags, pinned tags, and what you saved last.") &
    card("Shields", "Brave's adblock-rust with uBlock Origin's lists and EasyList, before every request. Off for the sites you choose.") &
    card("Split view", "Two tabs side by side, from different containers too (<kbd>Ctrl</kbd> <kbd>\\</kbd>).") &
    card("Tabs on top, or at the side", "A strip above the page, or a sidebar grouped by container.") &
    card("Every video plays", "CEF built from source with the proprietary codecs: H.264, AAC and HEVC, where most builds have none.") &
    """</div>
</div></section>

<section id="look"><div class="wrap">
<h2>Light. Airy. One colour.</h2>
<p class="sub">Soft off-whites, hairlines, room to breathe. One accent marks what is active: purple, unless you pick another solid colour. Containers keep soft pastels of their own.</p>
<div class="buttons" style="justify-content:flex-start;margin:-14px 0 30px">
<button class="btn quiet" data-pick="purple" style="color:#7c3aed">Purple</button><button class="btn quiet" data-pick="blue" style="color:#2563eb">Blue</button><button class="btn quiet" data-pick="teal" style="color:#0d9488">Teal</button><button class="btn quiet" data-pick="rose" style="color:#e11d48">Rose</button><button class="btn quiet" data-pick="graphite" style="color:#3f3f46">Graphite</button>
</div>
<div class="gallery">
""" & figure("bar.png", "The bar", "@ opens the container switcher; # completes your tags.") &
    figure("menu.png", "Open a link in any container", "Right-click a link, pick a container.") &
    figure("split.png", "Split view", "Two pages side by side; the one with the keyboard is outlined.") &
    figure("side.png", "Tabs at the side", "Grouped by container.") &
    figure("settings.png", "Your accent", "Seven solid colours, or any you type.") &
    figure("private.png", "@private", "A tab like the others, drawn dashed, that forgets everything.") &
    """</div>
</div></section>

<section id="made"><div class="wrap">
<h2>How it is made</h2>
<p class="sub">One language, one process for the interface. CEF renders each page off screen into a GPU texture; Iris draws that texture inside its own window and sends it the mouse and the keys.</p>
<div class="stack">
<div class="lang rise"><b>Rust</b><span>All of it: the interface (iced on wgpu), the engine glue (the cef crate), the store (SQLite), Shields (adblock-rust).</span></div>
<div class="lang rise"><b>CEF 158</b><span>Chromium Embedded Framework, built with <code>proprietary_codecs=true</code> by anomalyco/cef-builds.</span></div>
<div class="lang rise"><b>Nix</b><span>A flake: the CEF binaries patched for NixOS, the browser built against them, a development shell.</span></div>
</div>
</div></section>

<section id="install"><div class="wrap">
<h2>Install</h2>
<p class="sub">NixOS, or any Linux with Nix and flakes.</p>
<div class="install">
<pre><code>nix run github:Tulip-Labs/Iris-Browser</code></pre>
<pre><code># in your NixOS configuration (flake)
inputs.iris.url = "github:Tulip-Labs/Iris-Browser";
environment.systemPackages = [ inputs.iris.packages.${pkgs.system}.default ];</code></pre>
</div>
<div class="buttons" style="justify-content:flex-start;margin-top:18px"><a class="btn primary" href="""" & Repo & """">GitHub</a><a class="btn quiet" href="docs/index.html">Read the docs</a></div>
</div></section>
</main>
"""
  b.add footer("")
  page("Iris: a calm browser with #tags and @containers", "A light, airy browser for Linux in Rust on CEF: tags instead of bookmark folders, containers instead of private windows, Shields, split view.", "", "", b)

proc docs(): string =
  var b = header("../", "docs")
  b.add """<main class="doc">
<h1>Docs</h1>
<p>Everything Iris does, briefly.</p>

<h2>The bar</h2>
<p>While you read, the bar shows the page's domain only, with its container at the left and its tags at the right. Click it (or <kbd>Ctrl</kbd> <kbd>L</kbd>) and it opens into the full address. Type an address or words to search; Enter opens it, the arrow keys pick a suggestion, <kbd>Tab</kbd> completes a <code>#tag</code> or an <code>@container</code>. Searches go to Google's AI Mode unless you choose another engine in Settings.</p>
<ul>
<li><code>@work example.com</code> opens the address in @work.</li>
<li><code>@work</code> alone opens the current page again in @work.</li>
<li><code>#rust #docs</code> finds saved pages with both tags; add <code>@dev</code> or words to narrow it.</li>
</ul>

<h2>@containers</h2>
<p>A container keeps its own cookies, storage, cache and sign-ins, in its own folder. Iris starts with @personal, @work, @shopping and @dev; type <code>@anyname</code> and it is made, with the next pastel colour. A tab shows its container as a line of its colour; the bar shows it as a chip. Containers live in <code>~/.config/iris/containers.toml</code>.</p>
<ul>
<li><code>@default</code> is the everyday session.</li>
<li><code>@private</code> and <code>@anon:name</code> keep nothing on disk and record no history. They are tabs like the others, drawn with a dashed line, and their cookies and storage go when the last of their tabs closes.</li>
<li>Right-click a link to open it in any container.</li>
</ul>

<h2>#tags</h2>
<p>There are no bookmark folders. <kbd>Ctrl</kbd> <kbd>D</kbd> saves the page with the tags you type (<code>#read #rust</code>); saving again changes them. Saved pages show up in the bar's suggestions and on the Tableau, the page a new tab shows: your spaces, your tags, pinned tags, and what you saved last.</p>

<h2>Shields</h2>
<p>Brave's adblock-rust checks every request a page makes against uBlock Origin's lists (filters, privacy, badware, quick fixes, unbreak), EasyList and EasyPrivacy. The page itself is never blocked. The shield in the toolbar counts what was blocked and turns Shields off for that site; Settings turns them off everywhere. The lists are fetched again every four days.</p>

<h2>Keys</h2>
<ul class="keys">
<li><span>New tab</span><span><kbd>Ctrl</kbd> <kbd>T</kbd></span></li>
<li><span>New @private tab</span><span><kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>P</kbd></span></li>
<li><span>Reopen closed tab</span><span><kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>T</kbd></span></li>
<li><span>Close tab</span><span><kbd>Ctrl</kbd> <kbd>W</kbd></span></li>
<li><span>The bar</span><span><kbd>Ctrl</kbd> <kbd>L</kbd>, <kbd>F6</kbd>, <kbd>Alt</kbd> <kbd>D</kbd></span></li>
<li><span>Save with tags</span><span><kbd>Ctrl</kbd> <kbd>D</kbd></span></li>
<li><span>Find in page</span><span><kbd>Ctrl</kbd> <kbd>F</kbd></span></li>
<li><span>Reload</span><span><kbd>Ctrl</kbd> <kbd>R</kbd>, <kbd>F5</kbd></span></li>
<li><span>Back, forward</span><span><kbd>Alt</kbd> <kbd>←</kbd> <kbd>→</kbd></span></li>
<li><span>Next, previous tab</span><span><kbd>Ctrl</kbd> <kbd>Tab</kbd></span></li>
<li><span>Tab 1 to 8, last</span><span><kbd>Ctrl</kbd> <kbd>1</kbd> to <kbd>9</kbd></span></li>
<li><span>Zoom</span><span><kbd>Ctrl</kbd> <kbd>+</kbd> <kbd>-</kbd> <kbd>0</kbd></span></li>
<li><span>Split view</span><span><kbd>Ctrl</kbd> <kbd>\</kbd></span></li>
<li><span>Settings</span><span><kbd>Ctrl</kbd> <kbd>,</kbd></span></li>
<li><span>Full screen, developer tools</span><span><kbd>F11</kbd>, <kbd>F12</kbd></span></li>
</ul>

<h2>What is kept, and where</h2>
<p>Saved pages and their tags, history and the sites where Shields are off live in one SQLite file, <code>~/.local/share/iris/iris.db</code>, readable by you alone; settings and containers in <code>~/.config/iris</code>. Each persistent container's cookies and storage are in <code>~/.local/share/iris/containers/&lt;name&gt;</code>. Private containers keep nothing on disk. Iris itself sends nothing anywhere but the Shields lists it fetches; Chromium's sync, component updates and background networking are switched off. See <a href="""" & Repo & """/blob/main/PRIVACY.md">PRIVACY.md</a>.</p>

<h2>Building</h2>
<pre><code>nix build                  # the browser, against CEF with the codecs
nix develop                # cargo, cmake and CEF_PATH set
cd browser && cargo run
cargo test</code></pre>
</main>
"""
  b.add footer("../")
  page("Iris: docs", "How Iris works: the bar, #tags, @containers, Shields, keys, what is kept.", "docs/", "../", b)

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
  # the tokens first, then the site's own rules
  writeFile(outDir / "style.css", readFile(here / "tokens.css") & "\n" & Css)
  writeFile(outDir / "assets/site.js", Js)
  copyFile(root / "browser/assets/iris.svg", outDir / "assets/iris.svg")
  copyFile(root / "browser/assets/SpaceGrotesk-Regular.ttf", outDir / "assets/SpaceGrotesk.ttf")
  for f in walkFiles(here / "assets/screens/*.png"):
    copyFile(f, outDir / "assets/screens" / extractFilename(f))
  echo "site: ", outDir

main()
