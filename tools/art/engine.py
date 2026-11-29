import numpy as np, random, math
from PIL import Image, ImageDraw

W, H = 1000, 1250
SS = 2  # mask supersampling

def catmull(pts, closed=False, n=14, alpha=0.5):
    """Smooth polyline through pts (centripetal Catmull-Rom), returns dense list."""
    P = [np.array(p, float) for p in pts]
    if closed: P = [P[-1]] + P + [P[0], P[1]]
    else: P = [P[0] * 2 - P[1]] + P + [P[-1] * 2 - P[-2]]
    out = []
    for i in range(1, len(P) - 2):
        p0, p1, p2, p3 = P[i - 1], P[i], P[i + 1], P[i + 2]
        t0 = 0
        t1 = t0 + max(np.linalg.norm(p1 - p0), 1e-6) ** alpha
        t2 = t1 + max(np.linalg.norm(p2 - p1), 1e-6) ** alpha
        t3 = t2 + max(np.linalg.norm(p3 - p2), 1e-6) ** alpha
        for k in range(n):
            t = t1 + (t2 - t1) * k / n
            A1 = (t1 - t) / (t1 - t0) * p0 + (t - t0) / (t1 - t0) * p1
            A2 = (t2 - t) / (t2 - t1) * p1 + (t - t1) / (t2 - t1) * p2
            A3 = (t3 - t) / (t3 - t2) * p2 + (t - t2) / (t3 - t2) * p3
            B1 = (t2 - t) / (t2 - t0) * A1 + (t - t0) / (t2 - t0) * A2
            B2 = (t3 - t) / (t3 - t1) * A2 + (t - t1) / (t3 - t1) * A3
            out.append((t2 - t) / (t2 - t1) * B1 + (t - t1) / (t2 - t1) * B2)
    if not closed: out.append(P[-2])
    return [tuple(map(float, q)) for q in out]

def path_d(poly, close=False):
    s = "M" + " L".join(f"{x:.1f} {y:.1f}" for x, y in poly)
    return s + ("Z" if close else "")

def mask_of(poly, w=W, h=H):
    im = Image.new("L", (w * SS, h * SS), 0)
    ImageDraw.Draw(im).polygon([(x * SS, y * SS) for x, y in poly], fill=255)
    return np.array(im) > 127

def inside(mask, x, y):
    ix, iy = int(x * SS), int(y * SS)
    if ix < 0 or iy < 0 or iy >= mask.shape[0] or ix >= mask.shape[1]: return False
    return mask[iy, ix]

class Shade:
    """Darkness field built from gaussians: (x, y, sx, sy, strength, angle)"""
    def __init__(self, blobs): self.b = blobs
    def __call__(self, x, y):
        v = 0.0
        for bx, by, sx, sy, s, *a in self.b:
            ang = a[0] if a else 0
            c, sn = math.cos(ang), math.sin(ang)
            dx, dy = x - bx, y - by
            u, w = dx * c + dy * sn, -dx * sn + dy * c
            v += s * math.exp(-0.5 * ((u / sx) ** 2 + (w / sy) ** 2))
        return min(v, 1.0)

def hatch(mask, shade, angle, spacing, lo, hi, rng, width=1.1, jitter=0.7, bend=None, minlen=4, color="currentColor", opac=1.0):
    """Lines at `angle` (deg) every `spacing`; each drawn only where shade > its own threshold
    (threshold in lo..hi), so dark places get more and longer lines. bend(x,y)->extra angle."""
    th = math.radians(angle)
    dx, dy = math.cos(th), math.sin(th)
    nx, ny = -dy, dx
    diag = math.hypot(W, H)
    out = []
    k = -diag
    while k < diag:
        k += spacing * (1 + rng.uniform(-0.18, 0.18))
        thr = rng.uniform(lo, hi)
        ox, oy = W / 2 + nx * k, H / 2 + ny * k
        seg = []
        t = -diag
        step = 3.0
        while t < diag:
            t += step
            x, y = ox + dx * t, oy + dy * t
            if bend:
                a = math.radians(bend(x, y))
                ca, sa = math.cos(a), math.sin(a)
                x, y = ox + (dx * ca - dy * sa) * t, oy + (dx * sa + dy * ca) * t
            ok = 0 <= x < W and 0 <= y < H and inside(mask, x, y) and shade(x, y) > thr
            if ok:
                seg.append((x + rng.uniform(-jitter, jitter) * 0.3, y + rng.uniform(-jitter, jitter) * 0.3))
            else:
                if len(seg) * step >= minlen: out.append(seg)
                seg = []
        if len(seg) * step >= minlen: out.append(seg)
    return [f'<path d="{path_d(s)}" fill="none" stroke="{color}" stroke-width="{width * rng.uniform(0.8, 1.25):.2f}" stroke-linecap="round" opacity="{opac}"/>' for s in out]

def taper(poly, w0, w1, wmid=None):
    """A stroke as a filled polygon whose width goes w0 -> (wmid) -> w1 along the line."""
    n = len(poly)
    L, R = [], []
    for i, (x, y) in enumerate(poly):
        a = poly[max(i - 1, 0)]; b = poly[min(i + 1, n - 1)]
        tx, ty = b[0] - a[0], b[1] - a[1]
        d = math.hypot(tx, ty) or 1
        nx, ny = -ty / d, tx / d
        u = i / max(n - 1, 1)
        if wmid is None: w = w0 + (w1 - w0) * u
        else: w = (w0 + (wmid - w0) * u * 2) if u < .5 else (wmid + (w1 - wmid) * (u - .5) * 2)
        L.append((x + nx * w / 2, y + ny * w / 2)); R.append((x - nx * w / 2, y - ny * w / 2))
    return L + R[::-1]
