"""
analyze.py <bg_lin.tiff> <ref_lin.tiff> <outdir>

1. registers the out-of-focus reference onto the sharp background (scale + shift)
2. detects the reference's bokeh discs: centre, intensity, colour, size
3. builds the scene's background: the sharp photo with its point lights removed,
   then lens-blurred (a disc kernel the size of the reference's bokeh)
"""
import json, sys, os
import numpy as np, tifffile
from scipy import ndimage as ndi
from scipy.signal import fftconvolve

bg_path, ref_path, out = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)
LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)

bg = tifffile.imread(bg_path)[..., :3].astype(np.float32)
ref = tifffile.imread(ref_path)[..., :3].astype(np.float32)
H, W = bg.shape[:2]
assert ref.shape[:2] == (H, W)
Lb, Lr = bg @ LUM, ref @ LUM

# ── 1. registration: ref(x) ≈ blur(bg)(s·(x−c)+c+d) ─────────────────────────
def small(L, f=4):
    h, w = L.shape[0] // f * f, L.shape[1] // f * f
    return L[:h, :w].reshape(h // f, f, w // f, f).mean((1, 3))

f = 4
sb = np.log(small(ndi.gaussian_filter(Lb, 6)) + 0.01)
sr = np.log(small(Lr) + 0.01)
h, w = sr.shape
yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
cy, cx = h / 2, w / 2
m = 40 // f + 10
def score(s, dx, dy):
    X = s * (xx - cx) + cx + dx
    Y = s * (yy - cy) + cy + dy
    warped = ndi.map_coordinates(sb, [Y, X], order=1, mode='nearest')
    a, b = warped[m:-m, m:-m].ravel(), sr[m:-m, m:-m].ravel()
    a, b = a - a.mean(), b - b.mean()
    return float((a * b).sum() / np.sqrt((a * a).sum() * (b * b).sum()))
best = (-2, 1, 0, 0)
for s in np.arange(0.985, 1.0151, 0.0025):
    for dx in np.arange(-10, 10.1, 1):
        for dy in np.arange(-10, 10.1, 1):
            sc = score(s, dx, dy)
            if sc > best[0]: best = (sc, s, dx, dy)
_, s0, dx0, dy0 = best
for s in np.arange(s0 - 0.002, s0 + 0.0021, 0.0005):        # refine
    for dx in np.arange(dx0 - 1, dx0 + 1.01, 0.25):
        for dy in np.arange(dy0 - 1, dy0 + 1.01, 0.25):
            sc = score(s, dx, dy)
            if sc > best[0]: best = (sc, s, dx, dy)
corr, S, DX, DY = best
DX, DY = DX * f, DY * f
print(f"registration: ncc={corr:.4f} scale={S:.4f} shift=({DX:.1f},{DY:.1f}) px @{W}")
def ref_to_bg(x, y):
    return S * (x - W / 2) + W / 2 + DX, S * (y - H / 2) + H / 2 + DY

# ── 2. bokeh discs in the reference ─────────────────────────────────────────
# local background: a grey opening wider than a disc removes the discs
B = np.stack([ndi.gaussian_filter(ndi.grey_opening(ref[..., c], size=(45, 45)), 6) for c in range(3)], -1)
res = np.clip(ref - B, 0, None)
R = res @ LUM
Rs = ndi.gaussian_filter(R, 3)
peaks = (Rs == ndi.maximum_filter(Rs, size=17)) & (Rs > 0.035)
ys, xs = np.nonzero(peaks)
print("raw peaks:", len(xs))

# disc size: half-maximum radius of bright, isolated discs
def radial(x, y, rmax=30):
    yy, xx = np.mgrid[-rmax:rmax + 1, -rmax:rmax + 1]
    rr = np.hypot(xx, yy)
    patch = R[y - rmax:y + rmax + 1, x - rmax:x + rmax + 1]
    return np.array([patch[(rr >= r - 0.5) & (rr < r + 0.5)].mean() for r in range(rmax)])
radii = []
order = np.argsort(-Rs[ys, xs])
for i in order[:400]:
    x, y = xs[i], ys[i]
    if x < 40 or y < 40 or x > W - 41 or y > H - 41: continue
    near = np.hypot(xs - x, ys - y)
    if np.sort(near)[1] < 45: continue                      # not isolated
    prof = radial(x, y)
    half = prof[0] * 0.5
    below = np.nonzero(prof < half)[0]
    if len(below): radii.append(below[0])
disc_r = float(np.median(radii)) if radii else 16.0
print(f"disc radius (half max) ≈ {disc_r:.1f} px from {len(radii)} isolated discs; by row:")
# discs nearer the camera (bottom) are larger; fit r(v)
rv = []
for i in order[:400]:
    x, y = xs[i], ys[i]
    if x < 40 or y < 40 or x > W - 41 or y > H - 41: continue
    if np.sort(np.hypot(xs - x, ys - y))[1] < 45: continue
    prof = radial(x, y); below = np.nonzero(prof < prof[0] * 0.5)[0]
    if len(below): rv.append((y / H, below[0]))
rv = np.array(rv)
for lo in np.arange(0.2, 1.0, 0.1):
    sel = rv[(rv[:, 0] >= lo) & (rv[:, 0] < lo + 0.1)]
    if len(sel): print(f"   v {lo:.1f}-{lo + 0.1:.1f}: n={len(sel):3d} r={np.median(sel[:, 1]):.1f}")

lights = []
yy, xx = np.mgrid[-6:7, -6:7]
core = np.hypot(xx, yy) <= 6
for x, y in zip(xs, ys):
    if x < 6 or y < 6 or x > W - 7 or y > H - 7: continue
    patch = res[y - 6:y + 7, x - 6:x + 7][core]          # residual colour in the disc core
    rgb = patch.mean(0)
    lum = float(rgb @ LUM)
    if lum <= 0: continue
    color = rgb / max(rgb.max(), 1e-6)
    if color[0] < 0.45 * color[2] or lum < 0.03:          # sky-blue residue along sharp branches, not a lamp
        continue
    if y / H < 0.38:                                       # nothing but sky (and branches) up there
        continue
    bx, by = ref_to_bg(float(x), float(y))
    lights.append(dict(u=bx / W, v=by / H, i=lum, r=float(color[0]), g=float(color[1]), b=float(color[2])))
lights.sort(key=lambda l: -l['i'])
print("lights:", len(lights), " intensity pct 50/90/99:",
      [round(float(np.percentile([l['i'] for l in lights], q)), 3) for q in (50, 90, 99)])
json.dump(dict(width=W, height=H, disc_radius_px=disc_r, registration=dict(scale=S, dx=DX, dy=DY, ncc=corr),
               r_by_v=rv.tolist(), lights=lights), open(os.path.join(out, 'lights.json'), 'w'))

# overlay for checking: detected centres on the reference
from PIL import Image, ImageDraw
def to8(a, gain=1.0):
    a = np.clip(a * gain, 0, 1)
    a = np.where(a <= 0.0031308, 12.92 * a, 1.055 * np.power(a, 1 / 2.4) - 0.055)
    return (np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8)
ov = Image.fromarray(to8(ref, 1.6)).resize((1600, 1066), Image.LANCZOS)
d = ImageDraw.Draw(ov)
for l in lights:
    x, y = (l['u'] * W - DX - W / 2) / S + W / 2, (l['v'] * H - DY - H / 2) / S + H / 2
    x, y = x / 2, y / 2
    rr = 2 + min(6, l['i'] * 3)
    d.ellipse([x - rr, y - rr, x + rr, y + rr], outline=(255, 0, 255))
ov.save(os.path.join(out, 'overlay.png'))

# ── 3. background: point lights removed, lens blur ──────────────────────────
opened = np.stack([ndi.grey_opening(bg[..., c], size=(13, 13)) for c in range(3)], -1)
th = Lb - opened @ LUM
mask = ndi.binary_dilation((th > 0.08) & (Lb > 0.25), iterations=2)
# fill the light cores from their surroundings (normalized convolution), keep their lit surroundings
keep = (~mask).astype(np.float32)
num = np.stack([ndi.gaussian_filter(bg[..., c] * keep, 5) for c in range(3)], -1)
den = ndi.gaussian_filter(keep, 5)[..., None]
fill = num / np.maximum(den, 1e-4)
mask_s = ndi.gaussian_filter(mask.astype(np.float32), 1.0)[..., None]
clean = bg * (1 - mask_s) + fill * mask_s
clean = np.minimum(clean, 1.2)
r = int(round(disc_r * 1.0))
k = np.mgrid[-r - 1:r + 2, -r - 1:r + 2]
dist = np.hypot(k[0], k[1])
kern = np.clip(r + 0.5 - dist, 0, 1).astype(np.float32)          # anti-aliased disc
kern /= kern.sum()
pad = r + 2
blurred = np.stack([fftconvolve(np.pad(clean[..., c], pad, mode='reflect'), kern, mode='same')[pad:-pad, pad:-pad]
                    for c in range(3)], -1)
np.save(os.path.join(out, 'bg_blurred.npy'), blurred.astype(np.float32))
Image.fromarray(to8(blurred, 1.6)).resize((1600, 1066), Image.LANCZOS).save(os.path.join(out, 'bg_blurred_preview.png'))
print("background:", blurred.shape, "max", float(blurred.max()), "masked px", int(mask.sum()))
