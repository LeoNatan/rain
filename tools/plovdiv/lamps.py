"""
lamps.py <analysis_dir> <ref_lin.tiff> <trees_dir> <PlovdivData.swift>

The steady lamps, taken again from the whole of the reference, and the flickering lamps' brightness
set to what the reference shows of them.

analyze.py finds the lamps one disc at a time, as peaks. That loses most of the city: where lamps
crowd (a lit facade, a row of street lights, the far suburbs) the reference's discs overlap into one
glowing patch, and the farther the lamps the dimmer and the more of them there are. Fitting discs
of the scene's own shape into what was still missing (this step's first version) did not work
either: the reference's discs are wider and flatter than the scene's, so a ring of light was left
around every lamp, and it was filled with more discs, crowding every bright lamp.

So the light is taken apart with the reference's own disc instead:
  • the light the reference has over the tree-free background (trees.py's), lined up with the
    photo and brought to its exposure (as export.py). The lamps are all behind the trees, and the
    reference shows the trees as a blurred veil over them: the trees' matte and colour, blurred by
    its disc, are taken back out (light = (reference − blurred trees) / (1 − blurred matte), the
    matte at most 0.7), so a lamp behind a branch comes out as bright as one in the open. The
    scene draws the trees sharp over it, and a branch hides it where it passes.
  • less the haze: the reference's city is a little brighter all over than the background, a light
    much wider than a disc (grey opening, 25 px, smoothed over 31): that is not lamps
  • deconvolved (Richardson-Lucy, 80 rounds) with the reference's disc: flat, its edge at 8.6 px of
    the 1280 px photo (11 px wide), as measured on its isolated lamps. The light gathers into the
    lamps that drew it: one point for a lone lamp, several for a cluster, a scatter of faint ones
    over the far city.
  • cut into lamps (watershed around each peak, 3 px apart at least): each lamp's light is the sum
    in its basin, made the scene's intensity by the scene's disc (same light in all), its colour is
    the reference's under its disc.

Left alone: above 0.40 of the height (sky and haze), lamps fainter than 0.03 (luminance) and sky-blue light (red < 0.45
blue, as analyze.py). The floodlight in the bushes at the bottom right, gone from the background
(trees.py), comes back as the several lamps the reference shows.

The flickering lamps (heatmaps.json) stay where they are: the lamps found on one of them (within
0.8 of a disc radius), or on a group of them (closer than 2 radii to each other), are taken out,
and the group's brightness is scaled to their light. A group with none found keeps its own.

Rewrites PlovdivData.swift's steady lamps and the flickering lamps' brightness.
"""
import sys, json, re
import numpy as np, tifffile
from scipy import ndimage as ndi
from scipy.signal import fftconvolve
from skimage.segmentation import watershed
from skimage.feature import peak_local_max
from PIL import Image

an, ref_path, trees_dir, swift = sys.argv[1:5]
LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)
FLOOR = 0.03

def raw(path):
    r = open(path, 'rb').read()
    w, h = int.from_bytes(r[4:8], 'little'), int.from_bytes(r[8:12], 'little')
    return np.frombuffer(r[12:], dtype=np.float16).reshape(h, w, 4).astype(np.float32)
clean, trees = raw(f"{trees_dir}/background.raw"), raw(f"{trees_dir}/trees.raw")
h, w = clean.shape[:2]

# the reference on the photo's pixels and at its exposure (as export.py measures them)
meta = json.load(open(f"{an}/lights.json")); reg = meta['registration']
bgb = np.load(f"{an}/bg_blurred.npy"); H, W = bgb.shape[:2]
ref = tifffile.imread(ref_path)[..., :3].astype(np.float32)
mid = (slice(int(H * 0.05), int(H * 0.4)), slice(int(W * 0.25), int(W * 0.7)))
ratio = float(np.median((bgb[mid] @ LUM) / np.maximum(ref[mid] @ LUM, 1e-4)))
yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
rx = (xx - reg['dx'] - W / 2) / reg['scale'] + W / 2
ry = (yy - reg['dy'] - H / 2) / reg['scale'] + H / 2
target = np.stack([np.asarray(Image.fromarray(
    ndi.map_coordinates(ref[..., c], [ry, rx], order=1, mode='nearest') * ratio).resize((w, h), Image.BOX))
    for c in range(3)], -1)

# the reference's disc, and the scene's (bokehFragment, without its fine texture): its light per intensity
s = h / 1280
yk, xk = np.mgrid[-int(16 * s):int(16 * s) + 1, -int(16 * s):int(16 * s) + 1]
psf = 1 / (1 + np.exp((np.hypot(xk, yk) - 8.6 * s) / (1.1 * s))); psf = (psf / psf.sum()).astype(np.float32)
src = open(swift).read()
r = float(re.search(r"discRadius: Float = ([\d.]+)", src).group(1)) * h
k = np.mgrid[-int(r) - 2:int(r) + 3, -int(r) - 2:int(r) + 3]
d = np.hypot(k[0], k[1]) / r
per_intensity = float((np.clip((1.035 - d) / 0.07, 0, 1) * (0.72 + np.clip((d - 0.55) / 0.42, 0, 1) * 0.55)).sum())

# the light behind the trees' blurred veil, less the haze
veil = np.stack([fftconvolve(trees[..., c], psf, mode='same') for c in range(4)], -1)
through = 1 - np.clip(veil[..., 3:], 0, 0.7)
light = (target - veil[..., :3]) / through - clean[..., :3]
size = int(25 * s) | 1
haze = np.stack([ndi.uniform_filter(ndi.grey_opening(light[..., c], size=(size, size)), int(31 * s) | 1)
                 for c in range(3)], -1)
light = (light - haze).clip(0)
Y = np.arange(h)[:, None]
city = np.broadcast_to(Y / h >= 0.40, (h, w))
data = (light @ LUM) * city

est = np.full_like(data, data.mean() + 1e-6)
for _ in range(80):
    est *= fftconvolve(data / np.maximum(fftconvolve(est, psf, mode='same'), 1e-6), psf[::-1, ::-1], mode='same')
    est *= city

smooth = ndi.gaussian_filter(est, 1.5 * s)
peaks = peak_local_max(smooth, min_distance=max(int(3 * s), 1), threshold_abs=1e-4, exclude_border=False)
markers = np.zeros(est.shape, int); markers[peaks[:, 0], peaks[:, 1]] = np.arange(1, len(peaks) + 1)
basins = watershed(-smooth, markers, mask=est > 1e-5)
ids = np.arange(1, len(peaks) + 1)
mass, centres = ndi.sum(est, basins, ids), ndi.center_of_mass(est, basins, ids)

R = psf.shape[0] // 2
found = []                                   # (u, v, luminance intensity, colour)
for m, (y, x) in zip(mass, centres):
    yi, xi = int(round(y)), int(round(x))
    y0, x0 = max(yi - R, 0), max(xi - R, 0)
    p = light[y0:yi + R + 1, x0:xi + R + 1]
    q = psf[R - (yi - y0):R - (yi - y0) + p.shape[0], R - (xi - x0):R - (xi - x0) + p.shape[1]]
    col = (p * q[..., None]).sum((0, 1)); col = col / max(float(col.max()), 1e-6)
    found.append(((x + 0.5) / w, (y + 0.5) / h, m / per_intensity, col))

# the flickering lamps, in groups
num = r'(-?[\d.]+)'
lamp = re.compile(r'Light\(' + ', '.join([num] * 6) + r'\)')
a, b, e = src.index('static let lights'), src.index('static let flickers'), src.index('static let roads')
flick = [list(map(float, m)) for m in lamp.findall(src[b:e])]
group = list(range(len(flick)))
def root(i):
    while group[i] != i: i = group[i]
    return i
for i in range(len(flick)):
    for j in range(i):
        if np.hypot((flick[i][0] - flick[j][0]) * w, (flick[i][1] - flick[j][1]) * h) < 2 * r:
            group[root(i)] = root(j)
taken = set()
for g in {root(i) for i in range(len(flick))}:
    mine = [f for i, f in enumerate(flick) if root(i) == g]
    on = {n for n, l in enumerate(found)
          if any(np.hypot((l[0] - f[0]) * w, (l[1] - f[1]) * h) <= 0.8 * r for f in mine)}
    if not on: continue
    taken |= on
    have = sum(f[2] * float(np.array(f[3:]) @ LUM) for f in mine)
    scale = sum(found[n][2] for n in on) / max(have, 1e-6)
    for f in mine: f[2] *= scale

steady, blue = [], 0
for n, (u, v, lum, col) in enumerate(found):
    if n in taken: continue
    if lum < FLOOR: continue
    i = lum / max(float(col @ LUM), 1e-3)     # the brightest channel's
    if col[0] < 0.45 * col[2]: blue += 1; continue
    steady.append((u, v, float(i), *map(float, col)))
steady.sort(key=lambda l: (l[1], l[0]))
inten = np.array([l[2] for l in steady])
print(f"lamps: {len(steady)} steady ({blue} sky-blue left out), intensity median {np.median(inten):.2f}, "
      f"max {inten.max():.2f}; {len(taken)} found on the {len(flick)} flickering ones")

def rows(lst):
    return "".join("        Light({:.5f}, {:.5f}, {:.3f}, {:.3f}, {:.3f}, {:.3f}),\n".format(*l) for l in lst)
def replace(block, lst):
    o, c = block.index('[\n') + 2, block.rindex('    ]')
    return block[:o] + rows(lst) + block[c:]
src = src[:a] + replace(src[a:b], steady) + replace(src[b:e], flick) + src[e:]
src = src.replace("//  every light below is a bokeh disc found in the out-of-focus one, placed on the sharp one.",
                  "//  the lamps below are the out-of-focus one's light, taken apart into its bokeh discs.")
src = src.replace("//  The flickering lamps, roads and traffic lights come from heatmaps painted over the sharp one.",
                  "//  The flickering lamps, roads and traffic lights come from heatmaps painted over the sharp one\n"
                  "//  (the flickering lamps as bright as the out-of-focus one shows them).")
open(swift, 'w').write(src)
print(f"PlovdivData: {len(steady)} steady lamps, {len(flick)} flickering")
