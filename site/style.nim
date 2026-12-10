## The stylesheet of the site: eight light themes (dawn, mist, mint, citrus, lilac, sand, sky,
## peach), each a white-to-colour gradient with a grid of characters behind it. There is no dark
## mode. Written out by site/build.nim.
import std/strutils
import themes

proc themeBlocks(): string =
  ## one block of variables per theme, from the table in themes.nim, and a swatch colour for its button
  for t in Themes:
    let p = paletteOf(t.name)
    result.add "html[data-theme=\"" & t.name & "\"] {\n  --wash: " & hex6(p.wash) & "; --paper2: " & hex6(p.paper2) &
      "; --ink: " & hex6(p.ink) & "; --ink2: " & hex6(p.ink2) & "; --ink3: " & hex6(p.ink3) &
      ";\n  --red: " & hex6(p.accent) & "; --red2: " & hex6(p.accent2) & "; --gold: " & hex6(p.gold) & "; --edge: " & hex6(p.edge) & ";\n}\n"
    result.add ".pick[data-pick=\"" & t.name & "\"] { --sw: " & hex6(p.accent) & "; }\n"

const Base = """/* Iris: the website, in characters. Eight light themes: white at the top to a tint of the
   theme's colour at the foot, a faint grid of characters behind everything, no dark mode.
   One monospace face (the visitor's own: DejaVu Sans Mono, Menlo, Consolas), a grid of cells,
   rules made of lines. No pictures but the icon (an SVG of characters) and the portrait
   (characters on a canvas, drawn by portrait.nim, in the pose of the theme). */
:root {
  --paper: #FFFFFF;
  --mono: "DejaVu Sans Mono", ui-monospace, "SF Mono", Menlo, Consolas, "Liberation Mono", monospace;
  --cell: 0.5ch; --col: 78ch;
}
* { box-sizing: border-box; }
html { background: #FFFFFF; color-scheme: light; scroll-behavior: smooth; }
body { margin: 0; color: var(--ink); font: 15px/1.6 var(--mono); -webkit-font-smoothing: antialiased; min-height: 100vh;
  background-color: #FFFFFF;
  background-image: radial-gradient(color-mix(in srgb, var(--edge) 70%, transparent) 0.7px, transparent 0.9px), linear-gradient(180deg, #FFFFFF 0%, #FFFFFF 12%, var(--wash) 100%);
  background-size: 9px 18px, 100% 100%; background-attachment: scroll, fixed; }
a { color: var(--red); text-decoration: none; border-bottom: 1px solid color-mix(in srgb, var(--red) 40%, transparent); }
a:hover { color: var(--red2); border-bottom-color: currentColor; }
a:focus-visible, button:focus-visible { outline: 2px solid var(--gold); outline-offset: 3px; }
::selection { background: var(--red2); color: #fff; }
code, pre, kbd { font-family: var(--mono); }
code { background: var(--paper2); padding: 0 .4ch; border: 1px solid var(--edge); }
pre { background: var(--paper2); border: 1px solid var(--edge); padding: 1em 1.4ch; overflow-x: auto; line-height: 1.5; margin: 1.2em 0; }
pre code { background: none; border: 0; padding: 0; }
.skip { position: absolute; left: -999px; } .skip:focus { left: 8px; top: 8px; background: var(--paper); padding: 4px 8px; z-index: 9; }

/* the frame */
.wrap { width: min(100% - 6ch, 118ch); margin: 0 auto; }
@media (min-width: 1500px) { .wrap { width: min(100% - 10ch, 150ch); } }
.top { position: sticky; top: 0; z-index: 5; background: color-mix(in srgb, #FFFFFF 78%, transparent); border-bottom: 1px solid var(--edge); backdrop-filter: blur(6px); }
.top .wrap { display: flex; align-items: center; gap: 3ch; height: 56px; }
.brand { display: flex; align-items: center; gap: 1.4ch; border: 0; color: var(--ink); font-weight: 700; letter-spacing: .3em; }
.brand img { width: 30px; height: 30px; display: block; }
.brand small { color: var(--gold); letter-spacing: .12em; font-weight: 400; }
.nav { display: flex; gap: 3ch; margin: 0 0 0 auto; padding: 0; list-style: none; font-size: 13px; }
.nav a { color: var(--ink2); border: 0; text-transform: uppercase; letter-spacing: .08em; }
.nav a:hover, .nav a[aria-current] { color: var(--red); }
.themes { display: flex; flex-wrap: wrap; gap: 0 1.6ch; margin: 0 0 0 auto; padding: 0; font-size: 12px; }
.nav + .themes { margin-left: 3ch; }
.pick { font: inherit; background: none; border: 0; color: var(--sw, var(--ink2)); padding: 4px 0; cursor: pointer; letter-spacing: .04em; }
.pick:hover { text-decoration: underline; }
.pick[aria-pressed="true"] { font-weight: 700; }
.pick[aria-pressed="true"]::before { content: "["; }
.pick[aria-pressed="true"]::after { content: "]"; }

/* the first screen */
.hero { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1.12fr); gap: 5ch; align-items: center; padding: 56px 0 40px; }
.hero > div { min-width: 0; }
.art { display: grid; gap: 28px; }
.art figure { margin: 0; min-width: 0; }
/* the portrait is as wide as its column allows, and no taller than about 70% of the window */
#portrait { position: relative; width: 100%; max-width: min(100%, 67vh); margin: 0 auto; min-height: 160px; cursor: crosshair; user-select: none; -webkit-user-select: none; }
#portrait canvas { display: block; width: 100% !important; height: auto !important; }
figure.portrait .cap { max-width: min(100%, 67vh); margin-left: auto; margin-right: auto; }
.eyebrow { color: var(--gold); letter-spacing: .14em; text-transform: uppercase; font-size: 13px; display: flex; gap: 2ch; align-items: center; }
.eyebrow::after { content: ""; flex: 1; border-top: 1px dotted var(--edge); }
h1.banner { font: 700 clamp(44px, 8.4vw, 104px)/.95 var(--mono); letter-spacing: -.04em; margin: .35em 0 .3em; color: var(--ink); }
h1.banner span { color: var(--red); }
.lede { color: var(--ink2); max-width: 46ch; font-size: 17px; }
.cta { display: flex; flex-wrap: wrap; gap: 1.6ch; margin: 2em 0 0; }
.btn { display: inline-block; font: 700 14px var(--mono); letter-spacing: .1em; text-transform: uppercase; padding: .75em 2.4ch; border: 1px solid var(--red); color: var(--red); background: transparent; }
.btn:hover { background: var(--red); color: var(--paper); border-color: var(--red); }
.btn.solid { background: var(--red2); border-color: var(--red2); color: #fff; }
.btn.solid:hover { background: var(--red); border-color: var(--red); color: #fff; }
pre.meander { background: none; border: 0; padding: 0; color: var(--gold); letter-spacing: 0; line-height: 1.1; font-size: 16px; margin: 1.6em 0 0; overflow-x: hidden; overflow-y: visible; white-space: pre; user-select: none; max-width: 100%; }
pre.sample { margin: 0; font-size: 13px; line-height: 1.5; white-space: pre; background: var(--paper); }
pre.sample b { color: var(--red); font-weight: 700; }
pre.sample i { color: var(--ink3); font-style: normal; }
pre.sample u { color: var(--gold); text-decoration: none; }
.cap { margin: .6em 0 0; color: var(--ink3); font-size: 12px; letter-spacing: .06em; display: flex; justify-content: space-between; }

/* sections: a lettered label beside the text, as in the app */
section.s { border-top: 1px solid var(--edge); padding: 56px 0; display: grid; grid-template-columns: 16ch minmax(0, 1fr); gap: 3ch; }
.s > h2 { margin: 0; font: 400 13px var(--mono); letter-spacing: .14em; text-transform: uppercase; color: var(--ink3); }
.s > h2 b { color: var(--gold); margin-right: 1.2ch; }
.s h3 { font: 700 20px/1.3 var(--mono); margin: 0 0 .5em; color: var(--ink); }
.s p { margin: 0 0 1em; max-width: 72ch; color: var(--ink2); }
.s p strong, .s li strong { color: var(--ink); }
.cols { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 4ch; }
.cols > div { border-left: 1px solid var(--edge); padding-left: 2ch; }
.cols p { font-size: 14px; }
table { border-collapse: collapse; width: 100%; font-size: 14px; }
th, td { text-align: left; padding: .5em 2ch .5em 0; border-bottom: 1px dotted var(--edge); vertical-align: top; }
th { font-weight: 400; color: var(--ink3); text-transform: uppercase; letter-spacing: .1em; font-size: 12px; }
td:first-child { white-space: nowrap; color: var(--red); font-weight: 700; }
ul.plain { list-style: none; padding: 0; margin: 0 0 1em; }
ul.plain li { padding-left: 3ch; position: relative; margin: .5em 0; color: var(--ink2); }
ul.plain li::before { content: "+"; position: absolute; left: 0; color: var(--gold); }
.fine { color: var(--ink3); font-size: 13px; }

.foot { border-top: 1px solid var(--edge); padding: 36px 0 56px; color: var(--ink3); font-size: 13px; display: flex; flex-wrap: wrap; gap: 2ch 4ch; justify-content: space-between; }
.foot a { color: var(--ink2); }

/* the docs: one long page and a short index beside it */
.docs { display: grid; grid-template-columns: 24ch minmax(0, 1fr); gap: 5ch; padding: 48px 0 24px; }
.docs nav { position: sticky; top: 80px; align-self: start; font-size: 13px; }
.docs nav p { margin: 0 0 1em; color: var(--ink3); text-transform: uppercase; letter-spacing: .12em; font-size: 12px; }
.docs nav a { display: block; border: 0; color: var(--ink2); padding: .25em 0; }
.docs nav a:hover { color: var(--red); }
.prose { max-width: 80ch; }
.prose h1 { font: 700 34px/1.15 var(--mono); margin: 0 0 .6em; }
.prose h2 { font: 700 20px/1.3 var(--mono); margin: 2.6em 0 .6em; padding-top: 1.2em; border-top: 1px solid var(--edge); }
.prose h2 .l { color: var(--gold); margin-right: 1.2ch; }
.prose p, .prose li { color: var(--ink2); }
.prose li { margin: .35em 0; }
.prose kbd { border: 1px solid var(--edge); background: var(--paper2); padding: 0 .6ch; }

section.s > *, .docs > * { min-width: 0; }
@media (max-width: 900px) {
  td:first-child { white-space: normal; word-break: break-word; }
  .hero { grid-template-columns: 1fr; padding-top: 32px; }
  section.s { grid-template-columns: 1fr; gap: 1.2em; padding: 40px 0; }
  .cols { grid-template-columns: 1fr; gap: 2em; }
  .docs { grid-template-columns: 1fr; }
  .docs nav { position: static; }
  .nav { display: none; }
  .top .wrap { flex-wrap: wrap; height: auto; min-height: 56px; padding: 6px 0; gap: 0 2ch; }
  .themes { margin-left: auto; }
}
@media (prefers-reduced-motion: reduce) { html { scroll-behavior: auto; } }
"""

proc css*(): string =
  ## the whole stylesheet: the themes' variables, then the rules
  themeBlocks() & Base
