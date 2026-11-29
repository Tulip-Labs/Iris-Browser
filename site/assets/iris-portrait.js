// Iris's portrait, in characters, moving. The only script of the site: p5.js (loaded
// from a CDN, pinned by its hash) draws the portrait from iris-art.js, 160 by 86 cells.
//
//   the rainbow   a band of the spectrum drifts across the picture, diagonally
//   the pointer   characters near it are pushed away and turn gold
//   a click       a ring runs out and scrambles the characters it crosses
//   the stars     a few cells flash and fade
//
// It sleeps while it is off screen, and holds still for people who ask for less motion.
(function () {
  "use strict";
  var host = document.getElementById("portrait");
  if (!host || !window.p5 || !window.IRIS_ART) return;

  var ART = window.IRIS_ART, COLS = ART.w, ROWS = ART.h;
  var ALPHA = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
  var RAMP = " .:-=+*#%@", SCRAMBLE = "01#@%&*+=<>/\\|";
  var CELL = 0.517; // a character's width over its height
  var calm = matchMedia("(prefers-reduced-motion: reduce)").matches;

  var theme = {
    light: { bg: [248, 243, 232], gold: [169, 118, 31], ink: [59, 4, 9], v: 85 },
    dark: { bg: [17, 6, 7], gold: [216, 170, 108], ink: [241, 212, 196], v: 100 }
  };
  var isDark = function () { return document.documentElement.getAttribute("data-theme") === "dark"; };

  var sk = function (p) {
    var cells = [], pal = [], T = theme.light, base, cw, ch, fs, rings = [], stars = [], visible = true;

    function load() {
      var dark = isDark(), art = dark ? ART.dark : ART.light;
      T = dark ? theme.dark : theme.light;
      pal = art.pal.map(function (h) { return [parseInt(h.slice(0, 2), 16), parseInt(h.slice(2, 4), 16), parseInt(h.slice(4, 6), 16)]; });
      cells = [];
      art.rows.forEach(function (row, y) {
        for (var x = 0; x < row.length; x++) {
          var i = ALPHA.indexOf(row[x]);
          if (i < 0) continue;
          cells.push({ x: x, y: y, c: RAMP[Math.floor(i / 6) + 1], k: i % 6, u: x / COLS * 0.75 + y / ROWS * 0.25 });
        }
      });
    }

    function layout() {
      var w = host.clientWidth || 640;
      cw = w / COLS; ch = cw / CELL; fs = cw / 0.602;
      p.resizeCanvas(w, Math.round(ch * ROWS));
      base = p.createGraphics(p.width, p.height);
      base.pixelDensity(1);
      base.background(T.bg);
      base.textFont("monospace"); base.textSize(fs); base.textAlign(p.LEFT, p.TOP); base.noStroke();
      cells.forEach(function (c) { base.fill(pal[c.k]); base.text(c.c, c.x * cw, c.y * ch); });
    }

    function put(c, col, ch_, dx, dy) {
      p.fill(T.bg); p.rect(c.x * cw, c.y * ch, cw, ch);
      p.fill(col); p.text(ch_ || c.c, c.x * cw + (dx || 0), c.y * ch + (dy || 0));
    }

    p.setup = function () {
      p.pixelDensity(Math.min(2, window.devicePixelRatio || 1));
      p.createCanvas(host.clientWidth || 640, 400);
      p.textFont("monospace"); p.textAlign(p.LEFT, p.TOP); p.noStroke();
      load(); layout();
      if (calm) p.frameRate(2);
    };

    p.windowResized = function () { layout(); };
    // the theme button changes the picture
    p.retheme = function () { load(); layout(); };

    p.draw = function () {
      if (!visible) return;
      p.textFont("monospace"); p.textSize(fs);
      p.image(base, 0, 0, p.width, p.height);
      if (calm) return;
      var t = p.millis() / 1000;

      var u0 = (t * 0.07) % 1.5 - 0.25, bw = 0.07;
      p.colorMode(p.HSB, 360, 100, 100);
      cells.forEach(function (c) {
        var d = c.u - u0;
        if (d > -bw && d < bw) put(c, p.color(((d + bw) / (2 * bw)) * 300, 70, T.v));
      });
      p.colorMode(p.RGB, 255);

      if (p.mouseX > 0 && p.mouseY > 0 && p.mouseX < p.width && p.mouseY < p.height) {
        var R = p.width * 0.07, cx = p.mouseX / cw, cy = p.mouseY / ch, rx = R / cw, ry = R / ch;
        p.fill(T.bg); p.circle(p.mouseX, p.mouseY, R * 2.1);
        cells.forEach(function (c) {
          if (Math.abs(c.x - cx) > rx || Math.abs(c.y - cy) > ry) return;
          var dx = (c.x + 0.5) * cw - p.mouseX, dy = (c.y + 0.5) * ch - p.mouseY, d = Math.hypot(dx, dy);
          if (d > R) return;
          var k = 1 - d / R, push = k * k * R * 0.5;
          p.fill(T.gold); p.text(c.c, c.x * cw + dx / (d + 1) * push, c.y * ch + dy / (d + 1) * push);
        });
      }

      rings = rings.filter(function (r) { return t - r.t < 2.2; });
      rings.forEach(function (r) {
        var rad = (t - r.t) * Math.max(p.width, p.height) * 0.45, band = 12 + (t - r.t) * 6;
        cells.forEach(function (c) {
          var d = Math.abs(Math.hypot((c.x + 0.5) * cw - r.x, (c.y + 0.5) * ch - r.y) - rad);
          if (d < band) put(c, d < band / 3 ? T.gold : T.ink, SCRAMBLE[(c.x * 7 + c.y * 13 + Math.floor(t * 18)) % SCRAMBLE.length]);
        });
      });

      if (p.frameCount % 3 === 0 && stars.length < 24) stars.push({ c: cells[Math.floor(Math.random() * cells.length)], t0: t, life: 0.7 + Math.random() * 0.8 });
      stars = stars.filter(function (s) { return t - s.t0 < s.life; });
      stars.forEach(function (s) { put(s.c, T.gold, 1 - (t - s.t0) / s.life > 0.5 ? "*" : "+"); });
    };

    p.mousePressed = function () {
      if (p.mouseX >= 0 && p.mouseY >= 0 && p.mouseX < p.width && p.mouseY < p.height) rings.push({ x: p.mouseX, y: p.mouseY, t: p.millis() / 1000 });
    };

    if ("IntersectionObserver" in window) {
      new IntersectionObserver(function (e) { visible = e[0].isIntersecting; }, { threshold: 0 }).observe(host);
    }
  };

  var inst = new p5(sk, host);
  host.classList.add("is-live");
  document.addEventListener("iris-theme", function () { inst.retheme(); });
})();
