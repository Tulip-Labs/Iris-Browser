## The theme of the site: the visitor's own (light or dark), or the one they
## chose with the button. Compiled to JavaScript by site/build.nim (nim js).
import std/dom

const Key = cstring"iris-theme"

proc stored(k: cstring): cstring {.importjs: "(function(){try{return localStorage.getItem(#)}catch(e){return null}})()".}
proc store(k, v: cstring) {.importjs: "(function(){try{localStorage.setItem(#,#)}catch(e){}})()".}
proc prefersDark(): bool {.importjs: "matchMedia('(prefers-color-scheme: dark)').matches".}
proc isNull(s: cstring): bool {.importjs: "(# === null)".}
proc fireThemeEvent() {.importjs: "document.dispatchEvent(new Event('iris-theme'))".}

let root = document.documentElement
let saved = stored(Key)
let dark = if isNull(saved): prefersDark() else: saved == cstring"dark"
root.setAttribute(cstring"data-theme", if dark: cstring"dark" else: cstring"light")

document.addEventListener(cstring"DOMContentLoaded", proc(e: Event) =
  let b = document.querySelector(cstring".theme")
  if b.isNil: return
  proc label() =
    b.innerText = if root.getAttribute(cstring"data-theme") == cstring"dark": cstring"[ Day ]" else: cstring"[ Night ]"
  label()
  b.addEventListener(cstring"click", proc(e: Event) =
    let next = if root.getAttribute(cstring"data-theme") == cstring"dark": cstring"light" else: cstring"dark"
    root.setAttribute(cstring"data-theme", next)
    store(Key, next)
    label()
    fireThemeEvent()))
