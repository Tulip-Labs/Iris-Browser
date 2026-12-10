## The theme of the site: one of eight light themes (dawn, mist, mint, citrus, lilac, sand, sky,
## peach). There is no dark mode and the visitor's colour scheme is not asked: the theme is the
## one chosen with the buttons (kept in localStorage), or ?theme=NAME in the address, or dawn.
## Choosing one sets data-theme on the page, marks its button, and tells the portrait (the
## "iris-theme" event), which draws the goddess in the pose of that theme.
## Compiled to JavaScript by site/build.nim (nim js).
import std/dom
import themes

const Key = cstring"iris-theme"

proc stored(k: cstring): cstring {.importjs: "(function(){try{return localStorage.getItem(#)}catch(e){return null}})()".}
proc store(k, v: cstring) {.importjs: "(function(){try{localStorage.setItem(#,#)}catch(e){}})()".}
proc isNull(s: cstring): bool {.importjs: "(# === null)".}
proc queryTheme(): cstring {.importjs: "(function(){try{return new URLSearchParams(location.search).get('theme')}catch(e){return null}})()".}
proc fireThemeEvent() {.importjs: "document.dispatchEvent(new Event('iris-theme'))".}

let root = document.documentElement

proc known(s: cstring): bool =
  if s.isNull: return false
  isTheme($s)

proc markPicks(name: cstring) {.importjs: "(function(n){document.querySelectorAll('.pick').forEach(function(b){b.setAttribute('aria-pressed', b.getAttribute('data-pick') === n ? 'true' : 'false');});})(#)".}
proc onPick(cb: proc (name: cstring)) {.importjs: "(function(f){document.querySelectorAll('.pick').forEach(function(b){b.addEventListener('click', function(){f(b.getAttribute('data-pick'));});});})(#)".}

block start:
  let q = queryTheme()
  let saved = stored(Key)
  let first = if known(q): q elif known(saved): saved else: cstring"dawn"
  root.setAttribute(cstring"data-theme", first)

document.addEventListener(cstring"DOMContentLoaded", proc(e: Event) =
  markPicks(root.getAttribute(cstring"data-theme"))
  onPick(proc (name: cstring) =
    if not known(name): return
    root.setAttribute(cstring"data-theme", name)
    markPicks(name)
    store(Key, name)
    fireThemeEvent()))
