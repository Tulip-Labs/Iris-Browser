// The script every page gets before its own scripts (Page.addScriptToEvaluateOnNewDocument),
// in the page's main world: where Chromium has no protocol event for something Iris draws or
// decides itself, the page tells Iris through a binding (Runtime.addBinding).
//
//   permissions   geolocation, notifications and the camera and microphone ask Iris, whose
//                 chrome shows the question; Chromium's own bubble (which no protocol event
//                 reveals) never appears for these
//   notifications a page's notification is a toast of Iris's (Chromium's would need the
//                 desktop's notification service, which Iris keeps away from the page)
//   menu          a right click is Iris's context menu, not Chromium's
//   fullscreen    a page that goes fullscreen tells Iris (the window follows)
//   sound         which pages play sound, and the tab's mute (media elements)
//   privacy       navigator.globalPrivacyControl when the option is on
//
// What the page cannot do: reach the binding (it is taken out of the window at once), call
// the answer functions (they want a secret only Iris and the closure hold), or tell this
// script from a native one by anything but toString (that shows source, never the secret).
package iris

import "core:strings"

@(private="file") SHIM_JS :: `(() => {
'use strict';
const W = window, B = '@BRIDGE@', S = '@SECRET@';
const send = W[B];
if (typeof send !== 'function') return;
try { delete W[B]; } catch (e) {}
const post = (o) => { try { send(JSON.stringify(o)); } catch (e) {} };
const pend = new Map(); const known = {}; let seq = 0;
const ask = (p, extra) => new Promise((res) => {
  if (p in known) { res(known[p]); return; }
  const id = ++seq; pend.set(id, [p, res]);
  post(Object.assign({k: 'perm', p, req: id, o: location.origin, top: W === W.top}, extra));
});
const reply = (id, ok) => { const e = pend.get(id); if (!e) return; pend.delete(id); known[e[0]] = !!ok; e[1](!!ok); };
Object.defineProperty(W, B + 'a', {value: (id, ok, s) => { if (s === S) reply(id, ok); }, configurable: true});

let muted = false; const orig = new WeakMap();
const apply = (m) => { if (muted) { if (!orig.has(m)) orig.set(m, m.muted); m.muted = true; } else if (orig.has(m)) { m.muted = orig.get(m); orig.delete(m); } };
Object.defineProperty(W, B + 'm', {value: (on, s) => { if (s !== S) return; muted = !!on; for (const m of document.querySelectorAll('video,audio')) apply(m); }, configurable: true});

const playing = new Set(); let was = false;
const audible = (m) => !m.paused && !m.ended && m.readyState > 2 && m.volume > 0 && !(orig.has(m) ? orig.get(m) : m.muted);
const media = (e) => {
  const m = e.target; if (!(m instanceof HTMLMediaElement)) return;
  if (muted && e.type === 'playing') apply(m);
  if (audible(m)) playing.add(m); else playing.delete(m);
  const on = playing.size > 0; if (on !== was) { was = on; post({k: 'audio', on}); }
};
for (const n of ['playing', 'pause', 'ended', 'emptied', 'volumechange']) W.addEventListener(n, media, true);

const geo = W.Geolocation && W.Geolocation.prototype;
if (geo) {
  const gcp = geo.getCurrentPosition, gwp = geo.watchPosition, gcw = geo.clearWatch;
  const watches = new Map(); let wid = 0;
  const denied = (err) => { if (typeof err === 'function') setTimeout(() => err({code: 1, message: 'User denied Geolocation', PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3}), 0); };
  geo.getCurrentPosition = function (ok, err, opt) { const self = this; ask('geolocation').then((y) => y ? gcp.call(self, ok, err, opt) : denied(err)); };
  geo.watchPosition = function (ok, err, opt) {
    const self = this, id = ++wid; watches.set(id, undefined);
    ask('geolocation').then((y) => { if (!watches.has(id)) return; if (!y) { watches.delete(id); denied(err); return; } watches.set(id, gwp.call(self, ok, err, opt)); });
    return id;
  };
  geo.clearWatch = function (id) { const r = watches.get(id); watches.delete(id); if (r !== undefined) gcw.call(this, r); };
}

if (W.Notification) {
  let perm = W.Notification.permission;
  const note = (t, o) => post({k: 'note', t: String(t).slice(0, 200), b: String((o && o.body) || '').slice(0, 500)});
  class N extends EventTarget {
    constructor(title, o) { super(); o = o || {}; this.title = String(title); this.body = String(o.body || ''); this.tag = String(o.tag || ''); this.onclick = this.onclose = this.onerror = this.onshow = null; if (perm === 'granted') note(title, o); }
    close() {}
    static get permission() { return perm; }
    static get maxActions() { return 0; }
    static requestPermission(cb) {
      const done = (p) => { if (typeof cb === 'function') cb(p); return p; };
      if (perm !== 'default') return Promise.resolve(done(perm));
      return ask('notifications').then((y) => done(perm = y ? 'granted' : 'denied'));
    }
  }
  Object.defineProperty(W, 'Notification', {value: N, writable: true, configurable: true});
  const R = W.ServiceWorkerRegistration && W.ServiceWorkerRegistration.prototype;
  if (R) R.showNotification = function (t, o) { if (perm === 'granted') note(t, o); return Promise.resolve(); };
}

const md = W.MediaDevices && W.MediaDevices.prototype;
if (md && md.getUserMedia) {
  const gum = md.getUserMedia;
  md.getUserMedia = function (c) {
    const self = this, cam = !!(c && c.video), mic = !!(c && c.audio);
    return ask('media:' + (cam ? 'c' : '') + (mic ? 'm' : ''), {cam, mic}).then((y) => {
      if (!y) throw new DOMException('Permission denied', 'NotAllowedError');
      return gum.call(self, c);
    });
  };
}

W.addEventListener('contextmenu', (e) => {
  if (e.defaultPrevented) return;
  let el = e.target; if (el && el.nodeType !== 1) el = el.parentElement;
  const up = (sel) => (el && el.closest ? el.closest(sel) : null);
  const a = up('a[href]'), im = up('img'), me = up('video,audio');
  const str = (v) => (v && typeof v === 'object' && 'baseVal' in v) ? String(v.baseVal) : String(v || '');
  const ed = !!(el && (el.isContentEditable || /^(input|textarea)$/i.test(el.tagName)));
  const sel = String(W.getSelection ? W.getSelection() : '').length > 0;
  e.preventDefault();
  post({k: 'menu', link: a ? str(a.href) : '', image: im ? (im.currentSrc || im.src || '') : '', media: me ? (me.currentSrc || me.src || '') : '', ed, sel});
}, false);

if (W === W.top) {
  let last = null, tm = 0;
  const title = () => { tm = 0; const t = document.title || ''; if (t !== last) { last = t; post({k: 'title', t}); } };
  const soon = () => { if (!tm) tm = setTimeout(title, 60); };
  const start = () => { title(); new MutationObserver(soon).observe(document.head || document.documentElement, {childList: true, subtree: true, characterData: true}); };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start, {once: true}); else start();
}

document.addEventListener('fullscreenchange', () => post({k: 'fs', on: !!document.fullscreenElement}), true);

if (@GPC@) { try { Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', {get: () => true, configurable: true}); } catch (e) {} }
})();`

/// the script, with this run's names in it (the same string every time in one run)
shim_source :: proc() -> string {
	@(static) cached: string
	@(static) gpc: bool
	if len(cached) > 0 && gpc == engine_opts.global_privacy_control do return cached
	s, _ := strings.replace_all(SHIM_JS, "@BRIDGE@", ce.bridge, context.temp_allocator)
	s, _ = strings.replace_all(s, "@SECRET@", ce.secret, context.temp_allocator)
	s, _ = strings.replace_all(s, "@GPC@", engine_opts.global_privacy_control ? "true" : "false", context.temp_allocator)
	delete(cached)
	cached = strings.clone(s)
	gpc = engine_opts.global_privacy_control
	return cached
}

/// the call that reaches one of the shim's functions (suffix "a": an answer, "m": mute) in a page
shim_call :: proc(suffix, args: string) -> string {
	return strings.concatenate({"window['", ce.bridge, suffix, "'](", args, ",'", ce.secret, "')"}, context.temp_allocator)
}
