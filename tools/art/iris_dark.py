from engine import *
rng = random.Random(11)
INK, PAPER, T1, T2, T3 = "#241010", "#F1D9C8", "#8A3339", "#B44B4B", "#C8664F"
MAROON, CRIMSON, GOLD = "#6E1F26", "#B03C37", "#D9A25F"
CREAM, HAIR, HI = "#EBCDBD", "#0F0708", "#F2B99A"

# ---------------- geometry
face_front = [(575,205),(608,255),(624,310),(628,342),(620,364),(627,392),(652,436),(676,466),(664,478),(640,478),(644,495),(654,510),(642,520),(648,536),(636,552),(642,576),(628,600),(590,612),(548,598)]
neck_front = [(548,598),(554,640),(560,690),(572,722)]
neck_back = [(392,744),(398,650),(388,560),(372,480)]
neckline = catmull([(572,722),(530,756),(480,768),(430,760),(392,744)], n=10)
skin = catmull(face_front + neck_front[1:], n=10) + neckline[1:] + catmull(neck_back, n=10) + [(330,300),(420,170)]

hair_outline = catmull([(612,262),(585,222),(548,190),(490,160),(420,142),(340,150),(262,190),(190,250),(120,300),(60,360),(30,430),(70,420),(120,400),(70,470),(40,540),(110,510),(170,470),(130,560),(110,640),(190,590),(250,540),(210,650),(190,740),(270,690),(310,620),(345,545),(390,510),(430,470),(447,420),(446,372),(470,330),(500,278),(535,246),(575,236)], closed=True, n=10)
ear = catmull([(447,372),(472,366),(488,392),(484,430),(468,468),(448,474),(440,440),(440,400)], closed=True, n=10)

body_front = [(572,722),(626,752),(676,830),(706,940),(716,1100),(718,1250)]
body_back = [(392,744),(330,772),(258,840),(214,960),(196,1100),(190,1250)]
garment = catmull(body_front, n=10) + catmull(body_back[::-1], n=10)

m_skin, m_hair, m_garm, m_ear = mask_of(skin), mask_of(hair_outline), mask_of(garment), mask_of(ear)
m_face = m_skin.copy(); m_face[int(738*SS):, :] = False

def ink(poly, w0, w1, wm=None, op=1.0, col=INK):
    return f'<path d="{path_d(taper(poly, w0, w1, wm), True)}" fill="{col}" opacity="{op}"/>'

out = []
A = out.append

# ---------------- background: paper, halo, rainbow (tint blocks offset like a two-colour print)
A('<defs><linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#4E2A2E"/><stop offset=".55" stop-color="#341B20"/><stop offset="1" stop-color="#1D1115"/></linearGradient><radialGradient id="glow" cx=".62" cy=".36" r=".5"><stop offset="0" stop-color="#9B4A42" stop-opacity=".55"/><stop offset="1" stop-color="#9B4A42" stop-opacity="0"/></radialGradient></defs>')
A(f'<rect width="{W}" height="{H}" fill="url(#bg)"/><rect width="{W}" height="{H}" fill="url(#glow)"/>')
cx, cy = 500, 540
R0, BW, NB = 470, 26, 7
A0, A1 = -168, 38
def arcpts(r, a0=A0, a1=A1, n=90):
    return [(cx + r * math.cos(math.radians(a0 + (a1 - a0) * t / n)), cy + r * math.sin(math.radians(a0 + (a1 - a0) * t / n))) for t in range(n + 1)]
for i in range(NB):
    r1, r0 = R0 - i * BW, R0 - (i + 1) * BW
    tint = ["#6E2A31", "#8A3539", "#A8473F", "#C0603F", "#A8473F", "#8A3539", "#6E2A31"][i]
    poly = arcpts(r1) + arcpts(r0)[::-1]
    A(f'<path d="{path_d(poly, True)}" fill="{tint}" transform="translate(8 7)"/>')
for i in range(NB + 1):
    r = R0 - i * BW
    edge = i in (0, NB)
    A(ink(arcpts(r), 0.8, 0.8, 1.6 if edge else 0.8, op=0.7 if edge else .3, col=CREAM))
for i in range(NB):
    r1, r0 = R0 - i * BW, R0 - (i + 1) * BW
    n = 120 - i * 8
    for t in range(n):
        a = math.radians(A0 + (A1 - A0) * (t + rng.random() * .7) / n)
        if rng.random() < 0.45 + 0.08 * (i % 3):
            p0 = (cx + (r0 + 3) * math.cos(a), cy + (r0 + 3) * math.sin(a)); p1 = (cx + (r1 - 3) * math.cos(a), cy + (r1 - 3) * math.sin(a))
            A(f'<path d="M{p0[0]:.1f} {p0[1]:.1f}L{p1[0]:.1f} {p1[1]:.1f}" stroke="{CREAM}" stroke-width=".7" opacity=".28"/>')
# the end of the arc, cut square
ea = math.radians(A1)
A(ink([(cx + (R0 + 4) * math.cos(ea), cy + (R0 + 4) * math.sin(ea)), (cx + (R0 - NB * BW - 4) * math.cos(ea), cy + (R0 - NB * BW - 4) * math.sin(ea))], 2.0, 2.0, col=CREAM, op=.6))

# ---------------- ribbon (the scarf, the spectrum)
rib_c = catmull([(330,690),(250,720),(150,700),(80,640),(40,560)], n=12)
rib_c2 = catmull([(310,720),(200,780),(90,790),(30,740)], n=12)

# ---------------- garment
A(f'<defs><linearGradient id="gf" x1="0" y1="0" x2="0" y2="1"><stop offset="0.2" stop-color="#8E343B"/><stop offset="0.8" stop-color="#3A1A20" stop-opacity="0"/></linearGradient></defs>')
A(f'<path d="{path_d(garment, True)}" fill="url(#gf)"/>')
# drapery: folds fan down from the chest; a dark edge, then hairlines that fade away from it
def offset_line(poly, d):
    out = []
    n = len(poly)
    for i, (x, y) in enumerate(poly):
        a = poly[max(i-1,0)]; b = poly[min(i+1,n-1)]
        tx, ty = b[0]-a[0], b[1]-a[1]; dd = math.hypot(tx, ty) or 1
        out.append((x - ty/dd*d, y + tx/dd*d))
    return out
fold_specs = [
    ([(560,740),(552,820),(536,930),(520,1050),(512,1250)], 1),
    ([(604,752),(612,830),(618,930),(616,1050),(614,1250)], -1),
    ([(660,800),(682,880),(696,980),(700,1100),(702,1250)], 1),
    ([(500,770),(470,860),(440,960),(420,1080),(412,1250)], 1),
    ([(440,774),(410,850),(372,950),(344,1070),(330,1250)], 1),
    ([(380,780),(340,850),(296,940),(262,1060),(250,1250)], 1),
    ([(530,790),(580,880),(600,980),(590,1100),(584,1250)], -1),
]
grm = lambda y: max(0.0, min(1.0, (1000 - y) / 200))   # fade to paper at the foot
m_garm_c = m_garm
for pts, side in fold_specs:
    f = catmull(pts, n=14)
    f = [(x + 6 * math.sin(y / 53.0 + pts[0][0]), y) for x, y in f]
    # dark edge: a tapered shadow whose width fades with the foot
    wide = taper(f, 0.4, 0.8, 7.5)
    A(f'<path d="{path_d(wide, True)}" fill="#140709" opacity=".6"/>')
    for k in range(1, 9):
        d = side * (5 + k * 3.6)
        o = offset_line(f, d)
        a0 = rng.randint(2, 10); a1 = rng.randint(a0 + 6, len(o) - 2)
        seg = o[a0:a1]
        A(ink(seg, 1.1 - k * 0.06, 0.15, 1.3 - k * 0.1, op=.5, col="#F0A892"))
A(ink(catmull(body_front, n=12), 1.6, 2.6, 2.4, col="#F0B8A4", op=.5))
A(ink(catmull(body_back, n=12), 1.4, 2.4, 2.0, col="#F0B8A4", op=.35))
# neckline
A(ink(neckline, 2.6, 1.0, 2.0, col="#F0B8A4", op=.55))
A(ink(catmull([(572,722),(560,770),(530,830)], n=12), 2.0, 0.6, col='#F0B8A4', op=.4))

# ---------------- skin
A('<defs><linearGradient id="skinG" x1="0.15" y1="0.3" x2="1" y2="0.6"><stop offset="0" stop-color="#6F3629"/><stop offset=".5" stop-color="#B26B47"/><stop offset="1" stop-color="#E3A678"/></linearGradient><filter id="soft" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="13"/></filter><filter id="soft2" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="6"/></filter></defs>')
A(f'<path d="{path_d(skin, True)}" fill="url(#skinG)"/>')
A(f'<clipPath id="skinclip"><path d="{path_d(skin, True)}"/></clipPath>')
A('<g clip-path="url(#skinclip)"><g filter="url(#soft)">'
  '<ellipse cx="540" cy="640" rx="120" ry="40" fill="#2B100C" opacity=".7"/>'
  '<ellipse cx="470" cy="720" rx="150" ry="90" fill="#2B100C" opacity=".6"/>'
  '<ellipse cx="440" cy="440" rx="40" ry="110" fill="#2B100C" opacity=".6"/>'
    '<ellipse cx="596" cy="376" rx="36" ry="16" fill="#3A150F" opacity=".35"/>'
  '</g><g filter="url(#soft)">'
  '<ellipse cx="596" cy="470" rx="40" ry="30" fill="#F7C9A0" opacity=".42"/>'
  '<ellipse cx="606" cy="300" rx="26" ry="56" fill="#F7C9A0" opacity=".34"/>'
  '<ellipse cx="628" cy="575" rx="22" ry="16" fill="#F7C9A0" opacity=".3"/>'
  '</g><g filter="url(#soft2)">'
  '<ellipse cx="634" cy="418" rx="5" ry="34" fill="#FBD7B3" opacity=".35" transform="rotate(-20 634 418)"/>'
  '</g></g>')
face_shade = Shade([
    (500, 505, 30, 30, 1.2, .5), (474, 384, 10, 28, .85), (588, 384, 14, 8, .95),
    (640, 456, 7, 16, .8), (646, 548, 9, 5, 1.0), (606, 340, 18, 8, .7)])
neck_shade = Shade([(520, 635, 70, 24, 1.0, .1), (470, 700, 80, 70, .55), (424, 650, 22, 120, 1.0), (560, 700, 24, 40, .35)])
m_neck = m_skin.copy(); m_neck[:int(596*SS), :] = False
m_head = m_skin.copy(); m_head[int(604*SS):, :] = False
for l in hatch(m_neck, neck_shade, 74, 3.8, 0.1, 0.9, rng, width=0.8, bend=lambda x, y: -8 * math.sin((y - 600) / 70.0)): A(l)
for l in hatch(m_neck, neck_shade, 18, 5.5, 0.62, 1.2, rng, width=0.75): A(l)
# a little blood in the cheek and the lips (a tint, set off the line like a second print)
A(f'<ellipse cx="560" cy="490" rx="44" ry="28" fill="#E0745A" opacity=".2" transform="rotate(-20 548 478)"/>')
# contour
fc = catmull(face_front, n=14)
A(ink(fc[:60], 1.0, 3.4, 3.0))
A(ink(fc[55:], 3.4, 1.2, 2.8))
A(ink(catmull([(548,598),(554,640),(560,690),(572,722)], n=12), 2.4, 1.6))
A(ink(catmull(neck_back, n=12)[::-1], 2.2, 1.0))

# ---------------- ear
A(f'<path d="{path_d(ear, True)}" fill="#A9603F"/>')
for l in hatch(m_ear, Shade([(462, 420, 20, 30, 1.0), (470, 392, 14, 10, .8)]), 80, 3.6, 0.1, 0.9, rng, width=.8): A(l)
A(ink(catmull(list(ear) [::3] + [ear[0]], n=6), 2.6, 1.4, 2.2))
A(ink(catmull([(458,384),(474,392),(472,420),(462,440)], n=10), 1.8, .6))

# ---------------- eye, brow, lips, nose
A(ink(catmull([(546,348),(578,330),(606,332),(624,342)], n=12), 1.2, 3.6, 4.2))
lid = catmull([(610,375),(602,364),(586,359),(570,364)], n=12)
A(f'<path d="{path_d(catmull([(610,375),(602,364),(586,359),(570,364),(580,372),(596,378)], closed=True, n=10), True)}" fill="{PAPER}"/>')
A(f'<clipPath id="eye"><path d="{path_d(catmull([(610,375),(602,364),(586,359),(570,364),(580,372),(596,378)], closed=True, n=10), True)}"/></clipPath>')
A(f'<g clip-path="url(#eye)"><circle cx="597" cy="369" r="10" fill="{GOLD}"/><circle cx="597" cy="369" r="10" fill="none" stroke="{INK}" stroke-width="1.6"/><circle cx="598" cy="369" r="5" fill="{INK}"/><circle cx="594" cy="365" r="2.2" fill="{PAPER}"/></g>')
A(ink(lid, 1.2, 4.4, 5.2))
A(ink(catmull([(572,365),(560,358),(551,352)], n=8), 1.8, .3))
A(ink(catmull([(576,363),(566,352),(560,343)], n=8), 1.8, .3))
A(ink(catmull([(584,360),(578,349),(575,340)], n=8), 1.8, .3))
A(ink(catmull([(610,376),(596,380),(582,376)], n=8), .5, 1.4, .9, op=.8))
A(ink(catmull([(600,392),(588,386),(572,380)], n=8), .3, 1.2, .8, op=.5))
# nose
A(ink(catmull([(660,468),(644,468),(640,456),(648,452)], n=8), 2.6, 1.4))
A(ink(catmull([(630,404),(644,436),(656,454)], n=8), .3, 1.4, .9, op=.4))
# lips
A(f'<path d="{path_d(catmull([(644,495),(654,510),(642,520),(612,524),(590,520),(612,512),(634,500)], closed=True, n=8), True)}" fill="#7E2634" opacity=".85"/>')
A(ink(catmull([(642,521),(624,526),(606,525),(594,521)], n=10), 3.0, 0.6, 2.2))
A(ink(catmull([(648,536),(630,540),(616,536)], n=8), 1.8, .4, 1.4, op=.8))
A(ink(catmull([(636,552),(624,556)], n=6), 1.2, .3, op=.6))
# cheek / jaw lines
A(ink(catmull([(628,600),(588,606),(540,592),(486,560),(448,500)], n=12), 2.2, .5, 1.6, op=.75))

# ---------------- hair: a cap, and locks that run back with the wind; paper strands for light
def flow(x0, y0, L, tilt, wob, up):
    pts = [(x0, y0)]
    x, y = x0, y0
    for k in range(1, 16):
        t = k / 15
        x -= L / 15 * (0.35 + 0.9 * t)
        y += (tilt * 8 * (1 - t) + wob * math.sin(t * 5 + x0) - up * t * 8)
        pts.append((x, y))
    return pts
def bez(p0, p1, p2, p3, n=40):
    out = []
    for i in range(n + 1):
        t = i / n; u = 1 - t
        out.append((u**3*p0[0]+3*u*u*t*p1[0]+3*u*t*t*p2[0]+t**3*p3[0], u**3*p0[1]+3*u*u*t*p1[1]+3*u*t*t*p2[1]+t**3*p3[1]))
    return out
def lock(poly, w):
    n = len(poly); L, R = [], []
    for i, (x, y) in enumerate(poly):
        a = poly[max(i-1,0)]; b = poly[min(i+1,n-1)]
        tx, ty = b[0]-a[0], b[1]-a[1]; d = math.hypot(tx, ty) or 1
        u = i / (n - 1)
        wd = w * (min(1, u * 5) * 0.6 + 0.4) * (1 - u) ** 0.75
        L.append((x - ty/d*wd/2, y + tx/d*wd/2)); R.append((x + ty/d*wd/2, y - tx/d*wd/2))
    return L + R[::-1]
roots = [(450,190),(410,195),(375,250),(362,320),(372,400),(386,470),(384,520)]
tips = [(80,215),(10,290),(25,420),(70,545),(135,655),(215,750),(305,800)]
wid = [105, 160, 165, 155, 140, 125, 105]
locks = []
for k, ((rx, ry), (tx, ty)) in enumerate(zip(roots, tips)):
    sgn = 1 if k % 2 == 0 else -1
    c1 = (rx - 150, ry + (12 if k == 0 else -20 + sgn * 40))
    c2 = (tx + 170, ty - sgn * 60)
    ctr = bez((rx, ry), c1, c2, (tx, ty))
    locks.append((ctr, wid[k]))
A(f'<path d="{path_d(hair_cap := catmull([(612,262),(585,222),(548,190),(490,160),(420,142),(340,150),(280,190),(260,260),(300,340),(340,420),(360,500),(390,510),(430,470),(447,420),(446,372),(470,330),(500,278),(535,246),(575,236)], closed=True, n=10), True)}" fill="{HAIR}"/>')
for ctr, w in locks:
    A(f'<path d="{path_d(lock(ctr, w), True)}" fill="{HAIR}"/>')
A(f'<path d="M350 470L396 496L402 620L374 600Z" fill="{HAIR}"/>')
A(f'<clipPath id="hair"><path d="{path_d(hair_cap, True)}"/>' + "".join(f'<path d="{path_d(lock(c, w), True)}"/>' for c, w in locks) + '</clipPath>')
A('<g clip-path="url(#hair)">')
for ctr, w in locks:
    n = len(ctr)
    for k in range(9):
        off = (k - 4) / 4 * w * 0.34 * rng.uniform(.6, 1.0)
        a0 = rng.randint(1, 8); a1 = rng.randint(a0 + 14, n - 2)
        pts = []
        for i in range(a0, a1):
            x, y = ctr[i]; xn, yn = ctr[min(i + 1, n - 1)]
            tx, ty = xn - x, yn - y; d = math.hypot(tx, ty) or 1
            u = i / (n - 1); sc = (1 - u) ** .75 * (min(1, u * 5) * .6 + .4)
            pts.append((x - ty/d*off*sc + 1.6*math.sin(i*.5+k), y + tx/d*off*sc))
        if len(pts) > 4: A(ink(pts, 0.2, 0.2, rng.uniform(0.9, 2.0), op=rng.uniform(.55, .9), col=HI))
# the crown, lit from above
for k in range(16):
    p = catmull([(580 - k * 7, 212 + k * 3), (520 - k * 8, 176 + k * 3), (430 - k * 8, 168 + k * 3), (350 - k * 6, 196 + k * 5), (310 - k * 3, 250 + k * 6)], n=8)
    A(ink(p, 0.2, 0.2, 1.8 - k * 0.08, op=.7, col=HI))
A('</g>')
# wisps in ink, loose in the wind
for i in range(34):
    x0, y0 = rng.uniform(40, 330), rng.uniform(170, 790)
    s2 = catmull(flow(x0, y0, rng.uniform(50, 170), rng.uniform(-.8, .8), rng.uniform(1, 3), rng.uniform(-.2, 1.2)), n=5)
    A(ink(s2, 1.6, 0.2, 1.1, op=.6, col=HAIR))
# front hairline over the temple
A(ink(catmull([(612,262),(585,226),(548,198),(500,172)], n=10), 2.4, 3.2))

# the circlet (gold) and a small iris bloom at the brow
circ = catmull([(590,240),(540,229),(490,239),(450,267),(420,307)], n=10)
A(ink(circ, 5.2, 3.4, 4.4, col=GOLD))
A(ink(offset_line(circ, 2.4), 0.8, 0.8, 0.8)); A(ink(offset_line(circ, -2.4), 0.8, 0.8, 0.8))
def petal(cx, cy, ang, L, w, col):
    a = math.radians(ang); ux, uy = math.cos(a), math.sin(a); nx, ny = -uy, ux
    p = [(cx, cy), (cx + ux*L*.4 + nx*w, cy + uy*L*.4 + ny*w), (cx + ux*L, cy + uy*L), (cx + ux*L*.4 - nx*w, cy + uy*L*.4 - ny*w)]
    q = catmull(p, closed=True, n=8)
    return f'<path d="{path_d(q, True)}" fill="{col}" stroke="{INK}" stroke-width="1.3"/>'
bx, by = 596, 233
for ang in (-120, -90, -60):
    A(petal(bx, by, ang, 30, 8, CRIMSON))
for ang in (-170, 10, 150):
    A(petal(bx, by, ang, 24, 7, MAROON))
A(f'<circle cx="{bx}" cy="{by}" r="3.2" fill="{GOLD}" stroke="{INK}" stroke-width="1"/>')

# ---------------- small figures of Iris on the arc: running, reading, reaching (the messenger, in other poses)
def fig(kind):
    o = []
    def P(poly, w0, w1, wm=None, col=INK, st=None):
        d = path_d(taper(poly, w0, w1, wm), True)
        o.append(f'<path d="{d}" fill="{col}"' + (f' stroke="{st}" stroke-width="1.1"' if st else '') + '/>')
    def dress(pts, tint=T2):
        q = catmull(pts, closed=True, n=6)
        o.append(f'<path d="{path_d(q, True)}" fill="{tint}" stroke="{INK}" stroke-width="1.4"/>')
    def head(x, y, r=7.5):
        o.append(f'<circle cx="{x}" cy="{y}" r="{r}" fill="{PAPER}" stroke="{INK}" stroke-width="1.5"/>')
    def scroll(x, y, r):
        o.append(f'<rect x="{x}" y="{y}" width="12" height="7" rx="3" fill="{PAPER}" stroke="{INK}" stroke-width="1.2" transform="rotate({r} {x} {y})"/>')
    if kind == "run":
        P(catmull([(-4,-98),(-20,-101),(-38,-94),(-56,-97)], n=8), 3.4, .3, 2.4)
        P(catmull([(2,-80),(-22,-86),(-48,-78),(-70,-88),(-92,-80)], n=8), 5, 1, 3.4, col=CRIMSON)
        P(catmull([(8,-42),(20,-30),(24,-12),(32,-2)], n=6), 6.5, 4, 5.4)
        P(catmull([(-4,-38),(-16,-22),(-30,-12),(-44,-16)], n=6), 6.5, 4, 5.4)
        dress([(-2,-54),(14,-52),(10,-34),(-8,-20),(-40,-27),(-60,-40),(-34,-48)])
        for k in range(5): o.append(f'<path d="M{-6-k*8} {-46+k*3}L{-30-k*5} {-30+k*0.5}" stroke="{INK}" stroke-width=".8" opacity=".7"/>')
        P(catmull([(-2,-52),(2,-70),(7,-84)], n=6), 13, 9, 11, col=T2, st=INK)
        P(catmull([(2,-78),(-12,-72),(-24,-80)], n=6), 3.6, 2.4)
        P(catmull([(6,-82),(20,-86),(32,-80)], n=6), 3.6, 2.4)
        scroll(30, -86, -20); head(5, -95)
    if kind == "read":
        P(catmull([(2,-64),(-10,-62),(-24,-52),(-40,-54)], n=8), 3, .3, 2.2)
        P(catmull([(0,0),(24,2)], n=4), 8, 6, 7)
        P(catmull([(24,2),(27,16),(26,30)], n=5), 6, 4, 5); P(catmull([(18,3),(14,18),(12,32)], n=5), 6, 4, 5)
        dress([(-8,6),(0,-4),(24,-2),(28,16),(4,22),(-14,16)])
        P(catmull([(0,-2),(-2,-28),(4,-48)], n=6), 13, 10, 11, col=T2, st=INK)
        P(catmull([(4,-44),(18,-36),(26,-40)], n=6), 3.6, 2.4)
        o.append(f'<path d="M24 -48L40 -44L38 -26L22 -30Z" fill="{PAPER}" stroke="{INK}" stroke-width="1.3"/><path d="M26 -41L36 -39M26 -36L35 -34" stroke="{INK}" stroke-width=".8"/>')
        head(9, -60)
    if kind == "reach":
        P(catmull([(2,-66),(-12,-66),(-28,-60),(-44,-64)], n=8), 3, .3, 2.2)
        P(catmull([(0,-4),(24,-2)], n=4), 8, 6, 7); P(catmull([(24,-2),(0,2)], n=4), 6, 4, 5)
        dress([(-8,-34),(10,-30),(34,-6),(2,4),(-14,-8)])
        P(catmull([(0,-8),(-4,-34),(-2,-54)], n=6), 13, 10, 11, col=T2, st=INK)
        P(catmull([(-2,-50),(-20,-70),(-34,-88)], n=6), 3.6, 2.4)
        P(catmull([(-2,-46),(12,-60),(22,-74)], n=6), 3.6, 2.4)
        P(catmull([(-30,-86),(-40,-100),(-34,-116)], n=6), 4, 1, 3.4, col=CRIMSON)
        head(0, -64)
    return "".join(o)
# paper
A('<filter id="grain"><feTurbulence type="fractalNoise" baseFrequency=".85" numOctaves="2" seed="4"/><feColorMatrix values="0 0 0 0 .1  0 0 0 0 .05  0 0 0 0 .05  0 0 0 .10 0"/></filter>')
A(f'<rect width="{W}" height="{H}" filter="url(#grain)"/>')

svg = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" style="color:#2B1210">' + "\n".join(out) + '</svg>'
open("iris_hero_dark.svg", "w").write(svg)
print(len(svg) // 1024, "KB")
