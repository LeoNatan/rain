"""
rebase.py <old Data.swift> <new bg_linear.tiff> <out_dir> [<config.json>]

Moves a photo scene onto a new photograph of the same view (another exposure, the perspective
corrected, cropped differently) when the heatmaps painted over the old one are gone: what the old
scene's data kept of them (roads, flickering lamps, traffic lights) is carried over.

1. Registration. The old scene's lamps are matched to the new photo's point lights (13 × 13
   top-hat peaks, the 4000 brightest): first a scale and a shift (the lamps drawn as blobs at a
   quarter of the size, every scale from 1.0 to 1.25, the shift from an FFT cross-correlation),
   then a perspective transform (homography), refined on nearest neighbours closer and closer
   (RANSAC, 3 px), and fitted at last by least squares on the pairs within 1.5 px. Not every old
   lamp is a point of the new photo (many were discs found in the out-of-focus reference, or
   merged lamps), so only some of them pair up; those that do leave no drift anywhere in the
   frame.
2. The data, moved through it: road centre lines (a near road's width scaled with the photo
   around it), the flickering lamps (lamps closer than 30 px of the new photo make one group, as
   a painted patch did), the traffic lights.
3. Written as heatmaps.py writes them: <out_dir>/heatmaps.json, and the two trail masks,
   near_roads.png (near roads at their width, grown by 6 px) and roads.png (every road, a brush
   line wide, grown by 10 px), plus <out_dir>/rebase.png to check.
   With <config.json>, its landmark boxes are moved too (printed; the config is left alone).
"""
import json, os, re, sys
import numpy as np, tifffile, cv2
from scipy import ndimage as ndi
from scipy.spatial import cKDTree
from PIL import Image, ImageDraw

swift, bg_path, out = sys.argv[1:4]
cfg = json.load(open(sys.argv[4])) if len(sys.argv) > 4 else {}
os.makedirs(out, exist_ok=True)
LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)
BRUSH = 12                      # a road stroke's width, px at 3200 (the painted strokes are gone)

bg = tifffile.imread(bg_path)[..., :3].astype(np.float32)
H, W = bg.shape[:2]
L = bg @ LUM

# ── the old data ──────────────────────────────────────────────────────────
src = open(swift).read()
num = r'(-?[\d.]+)'
light = re.compile(r'\.init\(' + ', '.join([num] * 6) + r'\)')
a, f, r_, s_ = (src.index(k) for k in ('static let lights', 'static let flickers', 'static let roads', 'static let stops'))
lights = np.array([tuple(map(float, m)) for m in light.findall(src[a:f])])
flick = np.array([tuple(map(float, m)) for m in light.findall(src[f:r_])])
pair = re.compile(r'SIMD2\(' + num + ', ' + num + r'\)')
roads = []
for line in src[r_:s_].split('\n'):
    m = re.match(r'\s*\.init\(\.(\w+), width: ([\d.]+), \[(.*)\]\),', line)
    if m: roads.append(dict(kind=m.group(1), width=float(m.group(2)),
                            points=np.array([tuple(map(float, p)) for p in pair.findall(m.group(3))])))
stops = [np.array([tuple(map(float, p)) for p in pair.findall(line)]) for line in src[s_:].split('\n') if '.init([' in line]
print(f"old data: {len(lights)} lamps, {len(flick)} flickering, {len(roads)} roads, {len(stops)} stops")

# ── 1. registration (old photo fractions at the new photo's size → new pixels) ──
top = L - ndi.grey_opening(L, size=(13, 13))
pk = (top == ndi.maximum_filter(top, size=7)) & (top > 0.02)
ys, xs = np.nonzero(pk)
o = np.argsort(-top[ys, xs])[:4000]
new = np.stack([xs[o], ys[o]], 1).astype(np.float64); new_w = np.sqrt(top[ys[o], xs[o]])
old = np.concatenate([lights, flick])
oldp = old[:, :2] * [W, H]; old_w = np.sqrt(old[:, 2])

q4 = 4; h4, w4 = H // q4, W // q4
def blobs(p, wt):
    im = np.zeros((h4, w4), np.float32); c = (p / q4).astype(int)
    ok = (c[:, 0] >= 0) & (c[:, 0] < w4) & (c[:, 1] >= 0) & (c[:, 1] < h4)
    np.add.at(im, (c[ok, 1], c[ok, 0]), wt[ok]); im = ndi.gaussian_filter(im, 2)
    return im - im.mean()
B = blobs(new, new_w); FB = np.fft.fft2(B)
best = None
for s in np.arange(1.0, 1.2501, 0.005):
    A = blobs((oldp - [W / 2, H / 2]) * s + [W / 2, H / 2], old_w)
    xc = np.real(np.fft.ifft2(FB * np.conj(np.fft.fft2(A))))
    iy, ix = np.unravel_index(xc.argmax(), xc.shape)
    sc = xc.max() / np.sqrt((A * A).sum() * (B * B).sum())
    if best is None or sc > best[0]:
        best = (sc, s, (ix if ix < w4 / 2 else ix - w4) * q4, (iy if iy < h4 / 2 else iy - h4) * q4)
_, s, dx, dy = best
Hm = np.array([[s, 0, (1 - s) * W / 2 + dx], [0, s, (1 - s) * H / 2 + dy], [0, 0, 1]], np.float64)
tree = cKDTree(new)
move = lambda p, M=None: cv2.perspectiveTransform(np.asarray(p, np.float64)[None], Hm if M is None else M)[0]
for rad in (30, 15, 8, 5, 4, 3, 3, 3):
    d, j = tree.query(move(oldp), distance_upper_bound=rad); ok = np.isfinite(d)
    Hm, _ = cv2.findHomography(oldp[ok], new[j[ok]], cv2.RANSAC, 3.0)
d, j = tree.query(move(oldp), distance_upper_bound=1.5); ok = np.isfinite(d)
Hm, _ = cv2.findHomography(oldp[ok], new[j[ok]], 0)
res = move(oldp[ok]) - new[j[ok]]
d2, _ = tree.query(move(oldp))
print(f"registration: scale {s:.3f} to start; {ok.sum()} pairs, median miss of every old lamp {np.median(d2):.1f} px, "
      f"{np.mean(d2 < 2):.0%} within 2 px; mean residual left/right of centre "
      f"{res[new[j[ok]][:, 0] < W / 2].mean(0).round(2)} / {res[new[j[ok]][:, 0] >= W / 2].mean(0).round(2)} px")
print("old fractions × (W, H) → new pixels:\n", np.array2string(Hm / Hm[2, 2], precision=6))

def local_scale(p):             # how much the photo is magnified around a point
    e = move([p, p + [1, 0], p + [0, 1]])
    u, v = e[1] - e[0], e[2] - e[0]
    return float(np.sqrt(abs(u[0] * v[1] - u[1] * v[0])))
frac = lambda p: [round(float(p[0]) / W, 5), round(float(p[1]) / H, 5)]

# ── 2. the data, moved ─────────────────────────────────────────────────────
out_roads = []
near_mask = Image.new('L', (W, H)); road_mask = Image.new('L', (W, H))
dn, dr = ImageDraw.Draw(near_mask), ImageDraw.Draw(road_mask)
for r in roads:
    p = move(r['points'] * [W, H])
    near = r['width'] > 0
    width = r['width'] * H * local_scale(r['points'].mean(0) * [W, H]) if near else 0.0
    line = [tuple(v) for v in p]
    if near: dn.line(line, fill=255, width=int(round(width)), joint='curve')
    dr.line(line, fill=255, width=int(round(width)) if near else BRUSH, joint='curve')
    out_roads.append(dict(kind=r['kind'], near=near, width=width / H, points=[frac(v) for v in p]))

fp = move(flick[:, :2] * [W, H]) if len(flick) else np.zeros((0, 2))
group = np.arange(len(fp))
for i in range(len(fp)):
    for k in range(i):
        if np.hypot(*(fp[i] - fp[k])) < 30: group[group == group[i]] = group[k]
peak = lambda p: float(L[min(max(int(p[1]), 0), H - 1), min(max(int(p[0]), 0), W - 1)])
out_flick = [dict(position=frac(p), color=[float(v) for v in fl[3:]], peak=peak(p), group=int(g))
             for p, fl, g in zip(fp, flick, group)]
out_stops = [dict(heads=[frac(v) for v in move(st * [W, H])]) for st in stops]

json.dump(dict(width=W, height=H, roads=out_roads, flickers=out_flick, stops=out_stops),
          open(os.path.join(out, 'heatmaps.json'), 'w'), indent=1)
near_m = ndi.binary_dilation(np.asarray(near_mask) > 127, iterations=6)
road_m = ndi.binary_dilation(np.asarray(road_mask) > 127, iterations=10)
Image.fromarray((near_m * 255).astype(np.uint8)).save(os.path.join(out, 'near_roads.png'))
Image.fromarray((road_m * 255).astype(np.uint8)).save(os.path.join(out, 'roads.png'))
print(f"moved: {len(out_roads)} roads ({sum(r['near'] for r in out_roads)} near), "
      f"{len(out_flick)} flickering lamps in {len(set(group.tolist()))} groups, {len(out_stops)} stops")

for lm in cfg.get('landmarks', []):
    x0, y0, x1, y1 = lm['box']
    c = move(np.array([[x0, y0], [x1, y0], [x0, y1], [x1, y1]]) * [W, H])
    print(f"landmark {lm['name']}: box {[round(float(v), 4) for v in (c[:, 0].min() / W, c[:, 1].min() / H, c[:, 0].max() / W, c[:, 1].max() / H)]}")

# check image: the moved data on the new photo
im = np.clip(bg * 3, 0, 1)
im = (np.where(im <= 0.0031308, 12.92 * im, 1.055 * np.power(im, 1 / 2.4) - 0.055) * 255).astype(np.uint8)
im = Image.fromarray(im); d = ImageDraw.Draw(im)
colours = dict(street=(255, 220, 0), medium=(255, 140, 0), highway=(255, 30, 30))
for r in out_roads: d.line([(x * W, y * H) for x, y in r['points']], fill=colours[r['kind']], width=3)
for p in move(lights[:, :2] * [W, H]): d.ellipse([p[0] - 5, p[1] - 5, p[0] + 5, p[1] + 5], outline=(0, 255, 255))
for p in fp: d.ellipse([p[0] - 7, p[1] - 7, p[0] + 7, p[1] + 7], outline=(0, 255, 80), width=2)
for st in out_stops:
    for x, y in st['heads']: d.rectangle([x * W - 6, y * H - 6, x * W + 6, y * H + 6], outline=(60, 120, 255), width=2)
im.resize((1600, round(1600 * H / W)), Image.LANCZOS).save(os.path.join(out, 'rebase.png'))
