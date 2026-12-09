"""
trees.py <bg_lin.tiff> <outdir>

Tears the two trees out of the sharp background, so the scene can sway them in the wind:

1. the sky behind them: a smooth model fitted to the open sky
2. their matte: against the sky, how far each pixel darkens the sky towards the bark; below it,
   the soft, dark ridges and limbs that carry on from the branches above
3. the photo without them: the sky model under the branches in the sky, the surroundings
   filled in (normalized convolution) over the city
4. the trees themselves: what is left of the photo once the tree-free photo is taken away
   (premultiplied colour, alpha)

Both are then lens-blurred like the background in analyze.py (lamp cores taken out of the
tree-free photo first, and the floodlight in the bushes at the bottom right with them) and area-resampled like export.py's background. Writes:
  • background.raw: the tree-free background (replaces export.py's <raw_out>); its alpha carries
                    the trees' sharp matte, unblurred, for the lamps behind them: a branch cuts the
                    shape of its own silhouette out of a disc, as in the out-of-focus photo, not a
                    lens-blurred smudge
  • trees.raw:      the trees, premultiplied linear RGBA half floats
  • trees_check.png, trees_matte.png: for checking
Both raws have the 12-byte header ("RGBH", width, height; little endian), uncompressed.
"""
import sys, os, struct
import numpy as np, tifffile
from scipy import ndimage as ndi
from scipy.signal import fftconvolve
from skimage.filters import sato
from skimage.graph import MCP_Geometric
from PIL import Image

bg_path, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)
DISC_R = 14             # the reference's bokeh radius at 3200 px (analyze.py)
WIDTH = 1920

bg = tifffile.imread(bg_path)[..., :3].astype(np.float32)
H, W = bg.shape[:2]
L = np.maximum(bg @ LUM, 0)
yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
u, v = xx / W, yy / H

# Where each tree may be: the left one stays left of 0.3, the right one right of 0.6; neither
# goes into the bushes along the bottom, which stay where they are.
SKY_END = 0.405                          # below this, the hill, the haze and the city
left_zone = (u < 0.30) & (v < 0.80)
right_zone = (u > 0.60) & (v < 0.86)
zone = left_zone | right_zone

# ── 1. the sky: a smooth polynomial fitted to the open sky ──────────────────
def basis(uu, vv):
    return np.stack([uu ** i * vv ** j for i in range(4) for j in range(5)], -1)
sky_dom = v < SKY_END
fit = sky_dom                                     # start with everything in the sky
for _ in range(4):
    A = basis(u[fit][::7], v[fit][::7])
    coef = [np.linalg.lstsq(A, bg[..., c][fit][::7], rcond=None)[0] for c in range(3)]
    S = np.stack([basis(u, v) @ coef[c] for c in range(3)], -1).astype(np.float32)
    Ls = S @ LUM
    fit = sky_dom & (L > 0.93 * Ls)                 # branches only darken the sky: drop them
print("sky fit on", int(fit.sum()), "px; residual rms",
      float(np.sqrt(np.mean(((L - Ls) / Ls)[fit] ** 2))))

# ── 2. the matte ─────────────────────────────────────────────────────────────
# the bark: the darkest, thickest parts of the branches against the sky
dark = sky_dom & zone & (L < 0.12 * Ls)
T = np.median(bg[dark], 0) if dark.sum() > 100 else np.zeros(3, np.float32)
print("bark colour", T, "from", int(dark.sum()), "px")
d = S - T
a_sky = ((S - bg) * d).sum(-1) / np.maximum((d * d).sum(-1), 1e-6)
a_sky = np.clip((a_sky - 0.04) / 0.96, 0, 1) * (sky_dom & zone)

# Below the sky line the branches carry on over the haze and the city, down to where the right
# tree's main limb leaves the frame. The city is full of dark lines too; three things tell a branch
# from them:
#  - it is a dark ridge (Sato on log luminance, σ 2–15); the thickest limbs, wider than that, are
#    simply very dark, and much darker than the 81 px around them (a dark hill is not);
#  - it is soft: the trees are close to the lens and out of focus, the city is sharp (fine over
#    coarse gradient, pooled);
#  - it keeps away from lit windows and lamps, whose dark rims look like ridges.
# A branch is grown from the branches in the sky along the cheapest path through those cues
# (geodesic distance at quarter resolution, so that a short weak stretch does not cut it off), and
# kept only if it is still connected to them at full resolution. Below the sky, the left tree may
# be left of 0.12 and above 0.68; the right one right of 0.74 and above 0.72.
city_zone = ((u < 0.12) & (v < 0.68)) | ((u > 0.74) & (v < 0.72))
tree_zone = (zone & sky_dom) | city_zone
y0 = int(0.30 * H)
lg = np.log(L + 0.003)
ridge = np.zeros_like(L)
ridge[y0:] = sato(lg[y0:], sigmas=[2, 3.5, 6, 10, 15], black_ridges=True)
sharp = ndi.gaussian_filter(ndi.gaussian_gradient_magnitude(lg, 1.0), 6) / \
        (ndi.gaussian_filter(ndi.gaussian_gradient_magnitude(lg, 4.0), 6) + 1e-3)
darker = 1 - L / np.maximum(ndi.gaussian_filter(ndi.grey_closing(L, size=(81, 81)), 3), 1e-4)
lit = ndi.binary_dilation(L > 0.5, iterations=12)

Q = 4
def quarter(x, order=1):
    return ndi.zoom(x.astype(np.float32), 1 / Q, order=order)
rq, sq, dq, Lq, vq = quarter(ridge), quarter(sharp), quarter(darker), quarter(L), quarter(v)
zq, lq = quarter(tree_zone, 0) > 0.5, quarter(lit, 0) > 0.5
thin = np.clip(rq / 0.9, 0, 1) * np.clip((dq - 0.6) / 0.3, 0, 1)
thick = np.clip((0.04 - Lq) / 0.025, 0, 1) * np.clip((dq - 0.55) / 0.25, 0, 1)
soft = np.clip((4.0 - sq) / 2.0, 0, 1)
cost = 1 + 30 * (1 - np.maximum(thin, thick) * soft * ~lq) ** 2
cost[~zq] = 1e6
seed_q = zq & (vq > 0.33) & (vq < SKY_END) & (rq > 0.8)
dist, _ = MCP_Geometric(cost).find_costs(np.argwhere(seed_q))
reach = np.zeros((H, W), bool)
up = ndi.zoom((dist < 5000).astype(np.float32), Q, order=0) > 0.5
reach[:up.shape[0], :up.shape[1]] = up[:H, :W]

below = city_zone & ~sky_dom & ~lit & reach & \
        (((ridge > 0.35) & (darker > 0.6)) | ((L < 0.03) & (darker > 0.55) & (sharp < 3.0)))
sky_seed = zone & sky_dom & (v > 0.36) & (ridge > 0.6)
lab, _ = ndi.label(below | sky_seed, structure=np.ones((3, 3)))
ids = np.unique(lab[sky_seed])
below &= np.isin(lab, ids[ids > 0])
below = ndi.binary_dilation(below, iterations=2) & city_zone & ~sky_dom & ~lit
a_city = np.clip((darker - 0.3) / 0.55, 0, 1) * below
alpha = np.maximum(a_sky, a_city).astype(np.float32)
print("matte: sky px", int((a_sky > 0.05).sum()), "city px", int((a_city > 0.05).sum()))

# ── 3. the photo without the trees ───────────────────────────────────────────
mask = ndi.binary_dilation(alpha > 0.04, iterations=2)
keep = (~mask).astype(np.float32)
def ncfill(img, sigma, keep=keep):
    num = np.stack([ndi.gaussian_filter(img[..., c] * keep, sigma) for c in range(3)], -1)
    den = ndi.gaussian_filter(keep, sigma)[..., None]
    return num / np.maximum(den, 1e-4)
# over the city, fill from what is between the lights, so no window spreads into a limb's place
dim = keep * (L < 0.25)
fill_sky = S + ncfill(bg - S, 25)                   # the sky model, with the sky's own drift around it
# inside the thickest limbs nothing is near enough for σ 6: a wider fill takes over there
den6 = ndi.gaussian_filter(dim, 6)[..., None]
fill_city = ncfill(bg, 6, dim) * np.clip(den6 / 0.2, 0, 1) + ncfill(bg, 30, dim) * (1 - np.clip(den6 / 0.2, 0, 1))
w_sky = np.clip((SKY_END + 0.01 - v) / 0.02, 0, 1)[..., None]
fill = fill_sky * w_sky + fill_city * (1 - w_sky)
mask_s = ndi.gaussian_filter(mask.astype(np.float32), 1.0)[..., None]
clean = bg * (1 - mask_s) + fill * mask_s

# ── 4. the trees: photo = trees + (1 − alpha) · tree-free photo ──────────────
tree_rgb = np.clip(bg - (1 - alpha[..., None]) * clean, 0, None) * (alpha[..., None] > 0)

# ── the floodlight ───────────────────────────────────────────────────────────
# A floodlight in the bushes at the bottom right glares straight at the camera: a blob far too big
# for the lamp removal below, which would leave a white disc. It goes, glow and all, filled in from
# the bushes around it (export.py drops its disc from the lamps too).
FLOODLIGHT = (0.9443, 0.8994)
fx, fy = int(FLOODLIGHT[0] * W), int(FLOODLIGHT[1] * H)
Lc = np.maximum(clean @ LUM, 0)
lab, _ = ndi.label(Lc > 0.6)
flood = (lab == lab[fy, fx]) & (np.hypot(xx - fx, yy - fy) < 150)
flood = ndi.binary_dilation(flood, iterations=25)
fkeep = (~flood).astype(np.float32)
num = np.stack([ndi.gaussian_filter(clean[..., c] * fkeep, 15) for c in range(3)], -1)
den = ndi.gaussian_filter(fkeep, 15)[..., None]
flood_s = ndi.gaussian_filter(flood.astype(np.float32), 4)[..., None]
clean = clean * (1 - flood_s) + num / np.maximum(den, 1e-4) * flood_s
print("floodlight:", int(flood.sum()), "px filled in")

# ── lens blur (analyze.py step 3) and resample (export.py) ───────────────────
Lc = clean @ LUM
opened = np.stack([ndi.grey_opening(clean[..., c], size=(13, 13)) for c in range(3)], -1)
th = Lc - opened @ LUM
lamps = ndi.binary_dilation((th > 0.08) & (Lc > 0.25), iterations=2)
lkeep = (~lamps).astype(np.float32)
num = np.stack([ndi.gaussian_filter(clean[..., c] * lkeep, 5) for c in range(3)], -1)
den = ndi.gaussian_filter(lkeep, 5)[..., None]
lamps_s = ndi.gaussian_filter(lamps.astype(np.float32), 1.0)[..., None]
clean = np.minimum(clean * (1 - lamps_s) + num / np.maximum(den, 1e-4) * lamps_s, 1.2)

k = np.mgrid[-DISC_R - 1:DISC_R + 2, -DISC_R - 1:DISC_R + 2]
kern = np.clip(DISC_R + 0.5 - np.hypot(k[0], k[1]), 0, 1).astype(np.float32)
kern /= kern.sum()
pad = DISC_R + 2
def lens(ch):
    return fftconvolve(np.pad(ch, pad, mode='reflect'), kern, mode='same')[pad:-pad, pad:-pad]
h = round(WIDTH * H / W)
def resample(ch):
    return np.asarray(Image.fromarray(ch.astype(np.float32)).resize((WIDTH, h), Image.BOX), np.float32)
clean_b = np.stack([resample(lens(clean[..., c])) for c in range(3)], -1)
trees_b = np.stack([resample(np.clip(lens(ch), 0, None)) for ch in
                    [tree_rgb[..., 0], tree_rgb[..., 1], tree_rgb[..., 2], alpha]], -1)
trees_b[..., 3] = np.clip(trees_b[..., 3], 0, 1)
trees_b[trees_b[..., 3] < 1 / 512] = 0              # nothing but zeros where there is no tree

def write(path, rgba):
    rgba = rgba.astype(np.float16)
    # drop the 3 lowest mantissa bits (noise, and incompressible), as export.py does
    bits = rgba.view(np.uint16)
    rgba = (((bits.astype(np.uint32) + 4) & 0xFFF8).astype(np.uint16)).view(np.float16)
    with open(path, 'wb') as f:
        f.write(b"RGBH" + struct.pack("<II", WIDTH, h))
        f.write(rgba.tobytes())
sharp = np.clip(resample(alpha), 0, 1)[..., None]
write(os.path.join(out, 'background.raw'), np.concatenate([clean_b, sharp], -1))
write(os.path.join(out, 'trees.raw'), trees_b)

def to8(a, gain=1.6):
    a = np.clip(a * gain, 0, 1)
    a = np.where(a <= 0.0031308, 12.92 * a, 1.055 * np.power(a, 1 / 2.4) - 0.055)
    return (np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8)
check = np.concatenate([to8(clean_b), to8(trees_b[..., :3] + (1 - trees_b[..., 3:]) * clean_b)], 0)
Image.fromarray(check).save(os.path.join(out, 'trees_check.png'))
Image.fromarray((alpha * 255).astype(np.uint8)).resize((1600, 1066), Image.LANCZOS).save(
    os.path.join(out, 'trees_matte.png'))
print(f"wrote {WIDTH}x{h}: tree-free background and trees")
