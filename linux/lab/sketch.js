// Iris Lab: the one place Iris uses JavaScript for show. The window is Odin; this
// page (opened by /lab in a tab) animates the portrait with p5.js. The portrait is
// the same 230 by 124 cells as the empty chat: a character for the density and one
// of eight colours for each cell (DATA, written in at build time).
//
// What moves:
//   the rainbow   a band of the spectrum sweeps across the picture, diagonally
//   the pointer   characters near it are pushed away and turn gold
//   a click       a ring runs out from it and scrambles the characters it crosses
//   the stars     a few cells flash, like the stars on the artwork
const COLS = DATA.cols, ROWS = DATA.rows;
const dark = (new URLSearchParams(location.search).get('theme') || (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light')) === 'dark';
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
const art = dark ? DATA.dark : DATA.light;
const BG = dark ? [11, 4, 5] : [248, 243, 232];
const GOLD = dark ? [216, 170, 108] : [169, 118, 31];
const INK = dark ? [241, 212, 196] : [59, 4, 9];
const PAL = art.pal.map(h => [parseInt(h.slice(0, 2), 16), parseInt(h.slice(2, 4), 16), parseInt(h.slice(4, 6), 16)]);
const cells = []; // the cells that have a character: x, y, character, colour, u (along the diagonal)
art.txt.forEach((line, y) => {
  for (let x = 0; x < line.length; x++) {
    if (line[x] !== ' ') cells.push({ x, y, c: line[x], k: parseInt(art.cls[y][x] || '0', 16), u: x / COLS * 0.75 + y / ROWS * 0.25 });
  }
});
const FONT = 'monospace'; // one word: p5 quotes a family name that has spaces
const SCRAMBLE = '01#@%&*+=<>/\\|';
let base, cw, ch, ox, oy, fs, rings = [], stars = [];

function layout() {
  ch = height / ROWS; cw = ch * 0.517; fs = cw / 0.602;
  if (cw * COLS > width) { cw = width / COLS; ch = cw / 0.517; fs = cw / 0.602; } // the whole picture, never cropped
  ox = (width - cw * COLS) / 2; oy = (height - ch * ROWS) / 2;
  base = createGraphics(width, height);
  base.pixelDensity(1);
  base.background(BG);
  base.textFont(FONT);
  base.textSize(fs); base.textAlign(LEFT, TOP); base.noStroke();
  for (const c of cells) { base.fill(PAL[c.k]); base.text(c.c, ox + c.x * cw, oy + c.y * ch); }
}

function setup() {
  pixelDensity(1);
  createCanvas(windowWidth, windowHeight);
  textFont(FONT);
  textAlign(LEFT, TOP); noStroke();
  layout();
  if (calm) frameRate(4);
}
function windowResized() { resizeCanvas(windowWidth, windowHeight); layout(); }

function put(c, col, dx = 0, dy = 0, ch_ = c.c) {
  const x = ox + c.x * cw + dx, y = oy + c.y * ch + dy;
  fill(BG); rect(ox + c.x * cw, oy + c.y * ch, cw, ch);   // rub out the cell, then write it again
  fill(col); textSize(fs); text(ch_, x, y);
}

function draw() {
  textFont(FONT);
  image(base, 0, 0);
  const t = millis() / 1000;

  // the rainbow: a band of the spectrum, drifting across and starting again
  if (!calm) {
    const u0 = (t * 0.07) % 1.5 - 0.25, w = 0.07;
    colorMode(HSB, 360, 100, 100);
    for (const c of cells) {
      const d = c.u - u0;
      if (d > -w && d < w) put(c, color(((d + w) / (2 * w)) * 300, 70, dark ? 100 : 85));
    }
    colorMode(RGB, 255);
  }

  // the pointer: push away, and turn gold
  if (mouseX > 0 && mouseY > 0 && !calm) {
    const R = Math.min(width, height) * 0.09;
    const cx = (mouseX - ox) / cw, cy = (mouseY - oy) / ch, rx = R / cw, ry = R / ch;
    fill(BG); circle(mouseX, mouseY, R * 2.1);
    for (const c of cells) {
      if (Math.abs(c.x - cx) > rx || Math.abs(c.y - cy) > ry) continue;
      const dx = (c.x + 0.5) * cw + ox - mouseX, dy = (c.y + 0.5) * ch + oy - mouseY, d = Math.hypot(dx, dy);
      if (d > R) continue;
      const k = 1 - d / R, push = k * k * R * 0.5;
      fill(GOLD); textSize(fs); text(c.c, ox + c.x * cw + (dx / (d + 1)) * push, oy + c.y * ch + (dy / (d + 1)) * push);
    }
  }

  // a click: a ring that scrambles what it crosses
  rings = rings.filter(r => t - r.t < 2.2);
  for (const r of rings) {
    const rad = (t - r.t) * Math.max(width, height) * 0.45, band = 16 + (t - r.t) * 8;
    for (const c of cells) {
      const d = Math.abs(Math.hypot((c.x + 0.5) * cw + ox - r.x, (c.y + 0.5) * ch + oy - r.y) - rad);
      if (d < band) put(c, d < band / 3 ? GOLD : INK, 0, 0, SCRAMBLE[(c.x * 7 + c.y * 13 + Math.floor(t * 18)) % SCRAMBLE.length]);
    }
  }

  // the stars: a few cells flash and fade
  if (!calm && frameCount % 3 === 0 && stars.length < 28) stars.push({ c: cells[Math.floor(Math.random() * cells.length)], t0: t, life: 0.7 + Math.random() * 0.8 });
  stars = stars.filter(s => t - s.t0 < s.life);
  for (const s of stars) {
    const k = 1 - (t - s.t0) / s.life;
    put(s.c, [GOLD[0], GOLD[1], GOLD[2]], 0, 0, k > 0.5 ? '*' : '+');
  }

  // the caption: small, flush left
  fill(dark ? [11, 4, 5, 200] : [248, 243, 232, 220]); rect(18, height - 64, 300, 46);
  fill(GOLD); textSize(13); text('ΙΡΙΣ  ΑΓΓΕΛΟΣ', 28, height - 58);
  fill(INK); text('move the pointer, click', 28, height - 38);
}

function mousePressed() { rings.push({ x: mouseX, y: mouseY, t: millis() / 1000 }); }
function touchStarted() { rings.push({ x: mouseX, y: mouseY, t: millis() / 1000 }); return false; }
