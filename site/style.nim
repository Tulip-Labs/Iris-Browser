## The site's stylesheet: monochrome and light, one accent (purple), Space
## Grotesk. The colours and radii come from design/tokens.edn, through
## site/tokens.css (made by design/tokens.clj); build.nim puts the two together.

const Css* = """/* Iris: the website. Monochrome and light, purple details, Space Grotesk. */
@font-face { font-family: "Space Grotesk"; src: url("assets/SpaceGrotesk.ttf") format("truetype"); font-weight: 300 700; font-display: swap; }
* { box-sizing: border-box; }
html { background: var(--window); color: var(--ink-normal); scroll-behavior: smooth; }
body { margin: 0; font: 17px/1.6 var(--font); -webkit-font-smoothing: antialiased; letter-spacing: -0.005em; }
a { color: var(--accent-strong); text-decoration: none; }
a:hover { color: var(--accent); }
a:focus-visible, button:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; border-radius: 6px; }
::selection { background: var(--accent-soft); color: var(--ink-strong); }
code, pre, kbd { font-family: ui-monospace, "SF Mono", Menlo, Consolas, monospace; font-size: 0.88em; }
code { background: var(--sunken); padding: 0.1em 0.4em; border-radius: 6px; }
pre { background: var(--card); border: 1px solid var(--line); border-radius: var(--radius-menu); padding: 1em 1.2em; overflow-x: auto; margin: 1em 0; }
pre code { background: none; padding: 0; }
kbd { background: var(--card); border: 1px solid var(--line); border-bottom-width: 2px; border-radius: 6px; padding: 0.05em 0.45em; }
.wrap { max-width: 1120px; margin: 0 auto; padding: 0 28px; }

/* the bar: frosted over the page as it scrolls */
.top { position: sticky; top: 0; z-index: 5; background: color-mix(in srgb, var(--window) 78%, transparent); backdrop-filter: blur(18px) saturate(1.4); -webkit-backdrop-filter: blur(18px) saturate(1.4); border-bottom: 1px solid color-mix(in srgb, var(--line) 70%, transparent); }
.top .wrap { display: flex; align-items: center; gap: 28px; height: 60px; }
.brand { display: flex; align-items: center; gap: 10px; color: var(--ink-strong); font-weight: 600; font-size: 18px; }
.brand img { width: 28px; height: 28px; }
.nav { display: flex; gap: 22px; margin: 0 0 0 auto; padding: 0; list-style: none; font-size: 15px; }
.nav a { color: var(--ink-soft); }
.nav a:hover, .nav a[aria-current] { color: var(--ink-strong); }
.cta { background: var(--ink-strong); color: #fff !important; padding: 8px 16px; border-radius: 999px; font-size: 14px; font-weight: 500; transition: background .2s; }
.cta:hover { background: var(--accent); }

/* the first screen */
.hero { padding: 96px 0 40px; text-align: center; position: relative; }
.hero::before { content: ""; position: absolute; inset: 40px 20% auto; height: 280px; background: radial-gradient(closest-side, var(--accent-soft), transparent); filter: blur(20px); z-index: -1; animation: breathe 7s ease-in-out infinite; }
@keyframes breathe { 50% { transform: scale(1.08); opacity: .75; } }
.hero img.mark { width: 96px; height: 96px; filter: drop-shadow(0 10px 22px rgb(24 24 27 / .14)); }
.hero h1 { font-size: clamp(44px, 7vw, 76px); line-height: 1.02; letter-spacing: -0.035em; color: var(--ink-strong); margin: 22px 0 14px; font-weight: 600; }
.hero h1 em { font-style: normal; color: var(--accent); }
.hero p.lede { font-size: 20px; color: var(--ink-soft); max-width: 640px; margin: 0 auto 30px; }
.buttons { display: flex; gap: 12px; justify-content: center; flex-wrap: wrap; }
.btn { display: inline-flex; align-items: center; gap: 8px; padding: 12px 22px; border-radius: 999px; font-weight: 500; font-size: 16px; transition: transform .15s, background .2s, box-shadow .2s; }
.btn.primary { background: var(--accent); color: #fff; box-shadow: 0 8px 24px color-mix(in srgb, var(--accent) 35%, transparent); }
.btn.primary:hover { background: var(--accent-strong); color: #fff; transform: translateY(-1px); }
.btn.quiet { background: var(--card); color: var(--ink-strong); border: 1px solid var(--line); }
.btn.quiet:hover { color: var(--ink-strong); transform: translateY(-1px); }

/* the window, as a picture */
.shot { margin: 56px auto 0; max-width: 1080px; border-radius: 18px; overflow: hidden; border: 1px solid var(--line); box-shadow: 0 30px 80px rgb(24 24 27 / .14), 0 2px 6px rgb(24 24 27 / .06); background: var(--card); }
.shot img { display: block; width: 100%; height: auto; }

section { padding: 88px 0 0; }
section > .wrap > h2 { font-size: clamp(30px, 4vw, 42px); letter-spacing: -0.025em; color: var(--ink-strong); margin: 0 0 10px; font-weight: 600; }
section > .wrap > p.sub { color: var(--ink-soft); font-size: 19px; max-width: 680px; margin: 0 0 36px; }

.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(250px, 1fr)); gap: 16px; }
.card { background: var(--card); border: 1px solid var(--line); border-radius: 16px; padding: 22px 22px 20px; transition: transform .2s, box-shadow .2s, border-color .2s; }
.card:hover { transform: translateY(-2px); box-shadow: 0 14px 34px rgb(24 24 27 / .08); border-color: color-mix(in srgb, var(--accent) 30%, var(--line)); }
.card h3 { margin: 12px 0 6px; font-size: 18px; color: var(--ink-strong); font-weight: 600; letter-spacing: -0.01em; }
.card p { margin: 0; color: var(--ink-soft); font-size: 15.5px; line-height: 1.55; }
.dot { width: 34px; height: 34px; border-radius: 10px; background: var(--accent-soft); display: grid; place-items: center; }
.dot i { width: 12px; height: 12px; border-radius: 50%; background: var(--accent); display: block; }
.chips { display: flex; gap: 6px; flex-wrap: wrap; margin-top: 12px; }
.chip { font-size: 13px; padding: 3px 10px 3px 8px; border-radius: 999px; background: color-mix(in srgb, var(--c) 14%, transparent); color: var(--ink-strong); display: inline-flex; align-items: center; gap: 6px; }
.chip::before { content: ""; width: 8px; height: 8px; border-radius: 50%; background: var(--c); }

.gallery { display: grid; grid-template-columns: repeat(auto-fit, minmax(320px, 1fr)); gap: 18px; }
.gallery figure { margin: 0; background: var(--card); border: 1px solid var(--line); border-radius: 16px; overflow: hidden; transition: transform .2s, box-shadow .2s; }
.gallery figure:hover { transform: translateY(-2px); box-shadow: 0 16px 40px rgb(24 24 27 / .10); }
.gallery img { display: block; width: 100%; height: auto; border-bottom: 1px solid var(--line); }
.gallery figcaption { padding: 12px 16px 14px; font-size: 15px; color: var(--ink-soft); }
.gallery figcaption b { color: var(--ink-strong); font-weight: 600; }

.stack { display: grid; grid-template-columns: repeat(auto-fill, minmax(200px, 1fr)); gap: 12px; }
.lang { background: var(--card); border: 1px solid var(--line); border-radius: 14px; padding: 16px 18px; }
.lang b { display: block; color: var(--ink-strong); font-size: 17px; }
.lang span { color: var(--ink-soft); font-size: 14.5px; }

.install { display: grid; grid-template-columns: 1fr 1fr; gap: 18px; }
@media (max-width: 820px) { .install { grid-template-columns: 1fr; } .nav li:not(:last-child) { display: none; } }

.keys { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 8px 22px; padding: 0; list-style: none; }
.keys li { display: flex; justify-content: space-between; gap: 12px; border-bottom: 1px solid var(--line); padding: 8px 0; font-size: 15.5px; }

.doc { max-width: 760px; padding: 56px 28px 0; margin: 0 auto; }
.doc h1 { font-size: 44px; letter-spacing: -0.03em; color: var(--ink-strong); margin: 0 0 8px; }
.doc h2 { font-size: 26px; color: var(--ink-strong); margin: 44px 0 8px; letter-spacing: -0.015em; }
.doc p, .doc li { color: var(--ink-normal); }

.foot { margin-top: 110px; border-top: 1px solid var(--line); padding: 28px 0 40px; color: var(--ink-faint); font-size: 14px; }
.foot .wrap { display: flex; gap: 16px; justify-content: space-between; flex-wrap: wrap; }
.foot a { color: var(--ink-soft); }

/* things come in as they scroll into view */
.rise { opacity: 0; transform: translateY(14px); transition: opacity .6s ease, transform .6s ease; }
.rise.seen { opacity: 1; transform: none; }
@media (prefers-reduced-motion: reduce) { .rise { opacity: 1; transform: none; transition: none; } .hero::before { animation: none; } * { scroll-behavior: auto; } }
"""

const Js* = """// the site's only script: things rise into view, and the accent changes when you pick one
(function () {
  var io = 'IntersectionObserver' in window ? new IntersectionObserver(function (es) {
    es.forEach(function (e) { if (e.isIntersecting) { e.target.classList.add('seen'); io.unobserve(e.target); } });
  }, { rootMargin: '0px 0px -8% 0px' }) : null;
  document.addEventListener('DOMContentLoaded', function () {
    document.querySelectorAll('.rise').forEach(function (el) { io ? io.observe(el) : el.classList.add('seen'); });
    document.querySelectorAll('[data-pick]').forEach(function (b) {
      b.addEventListener('click', function () { document.documentElement.setAttribute('data-accent', b.getAttribute('data-pick')); });
    });
  });
})();
"""
