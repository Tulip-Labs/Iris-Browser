const out = { version: Services.appinfo.version, name: Services.appinfo.name, prefs: {}, chain: [], docs: {} };
for (const n of Services.prefs.getChildList('zen.')) {
  try {
    const t = Services.prefs.getPrefType(n);
    out.prefs[n] = t === 32 ? Services.prefs.getStringPref(n) : t === 64 ? Services.prefs.getIntPref(n) : Services.prefs.getBoolPref(n);
  } catch (e) {}
}
const br = gBrowser.selectedBrowser;
const win = br.ownerGlobal;
out.window = { w: win.innerWidth, h: win.innerHeight };
out.browser = JSON.stringify(br.getBoundingClientRect());
let el = br;
while (el && el.nodeType === 1) {
  const cs = win.getComputedStyle(el);
  const r = el.getBoundingClientRect();
  out.chain.push({
    tag: el.localName, id: el.id, cls: String(el.getAttribute('class') || ''),
    rect: [r.x, r.y, r.width, r.height].map(Math.round).join(','),
    margin: cs.margin, padding: cs.padding, border: cs.borderWidth, radius: cs.borderRadius,
    bg: cs.backgroundColor, shadow: cs.boxShadow, pos: cs.position, disp: cs.display,
  });
  el = el.parentElement;
}
const root = win.document.documentElement;
const cs = win.getComputedStyle(root);
for (const k of ['--zen-element-separation', '--zen-border-radius', '--zen-content-element-separation', '--zen-sidebar-width', '--tab-min-height']) out.docs[k] = cs.getPropertyValue(k);
out.rootAttrs = Array.from(root.attributes).map(a => a.name + '=' + a.value).join(' ');
IOUtils.writeUTF8(arguments[0], JSON.stringify(out, null, 1));
return 1;
