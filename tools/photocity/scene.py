"""
scene.py <config.json>

Builds one photo scene's data from its background photo, an optional out-of-focus reference of
the same view, and what heatmaps.py read from its heatmaps. The config names everything:

  name          Swift name of the scene's data (PhotoSceneData.<name>)
  background    linear TIFF of the sharp photo (convert.swift … linear)
  reference     linear TIFF of the out-of-focus photo, or null
  heatmaps      heatmaps.py's output folder
  work          folder for check images
  swift, raw    outputs: the scene's data, and its background as "RGBH" half floats (pack.swift
                compresses it into the .bgh the app loads)
  width         width of the background the app gets
  sdr           true when the photo is SDR: lamp cores are clipped there, so their brightness
                is rebuilt from the size of the clipped core (see `lift`)
  disc_radius   out-of-focus radius as a fraction of the photo's height; null: measured in the reference
  intensity_scale  sharp-photo flux → disc intensity (measured on a scene with a reference); used
                when there is no reference
  trail_level   on a near road, anything brighter than this (linear) or 5× the road's darkest tenth is
                light trail (default 0.06; lower for a darker photo)
  max_lights    the most steady lamps to draw as discs (the brightest); the others stay in the
                background, blurred
  landmarks     [{name, box: [x0, y0, x1, y1] (photo fractions), boost, saturate}]: inside the box,
                lamps give way to the lit structure itself, sampled from the sharp photo on a grid,
                its colours saturated (`saturate` > 1) and its light boosted
"""
import json, os, sys
import numpy as np, tifffile, cv2
from PIL import Image, ImageDraw
from scipy import ndimage as ndi
from scipy.signal import fftconvolve
from scipy.optimize import least_squares
from scipy.spatial import cKDTree
from skimage.segmentation import watershed
from skimage.feature import peak_local_max

cfg = json.load(open(sys.argv[1]))
work = cfg['work']; os.makedirs(work, exist_ok=True)
LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)

bg = tifffile.imread(cfg['background'])[..., :3].astype(np.float32)
bg = np.clip(bg, 0, None)
H, W = bg.shape[:2]
heat = json.load(open(os.path.join(cfg['heatmaps'], 'heatmaps.json')))
near = np.asarray(Image.open(os.path.join(cfg['heatmaps'], 'near_roads.png'))) > 127
assert near.shape == (H, W)

def to8(a, gain=1.0):
    a = np.clip(a * gain, 0, 1)
    a = np.where(a <= 0.0031308, 12.92 * a, 1.055 * np.power(a, 1 / 2.4) - 0.055)
    return (np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8)
def preview(a, name, gain=1.6):
    Image.fromarray(to8(a, gain)).resize((1600, round(1600 * H / W)), Image.LANCZOS).save(os.path.join(work, name))

# ── 1. no long-exposure light trails ───────────────────────────────────────
# A trail is a bright line on dark asphalt. The road surface is the darker part of the road's own
# pixels around each point (a low percentile, taken on the road only); the trail is replaced by it. On a near road (painted edge to edge) everything
# well above the surface is trail; along the other roads only long, thin streaks are, so the
# street lamps beside them stay.
roads_mask = np.asarray(Image.open(os.path.join(cfg['heatmaps'], 'roads.png'))) > 127
trails_found = np.zeros((H, W), bool)
def clear_trails(region, all_bright, size):
    if not region.any(): return 0
    ys, xs = np.nonzero(region)
    y0, y1, x0, x1 = max(ys.min() - size, 0), min(ys.max() + size + 1, H), max(xs.min() - size, 0), min(xs.max() + size + 1, W)
    crop, m = bg[y0:y1, x0:x1], region[y0:y1, x0:x1]
    Lc = crop @ LUM
    # percentile of the road's pixels only (others set high so they never count), at quarter size
    f = 4
    hh, ww = Lc.shape[0] // f * f, Lc.shape[1] // f * f
    road_px = ndi.binary_dilation(m, iterations=2)[:hh, :ww].reshape(hh // f, f, ww // f, f).any((1, 3))
    surface = np.zeros_like(crop)
    for c in range(3):
        sm = crop[:hh, :ww, c].reshape(hh // f, f, ww // f, f).min((1, 3))
        sm = np.where(road_px, sm, 1e3)
        pc = ndi.percentile_filter(sm, 20, size=size // f | 1)
        pc = np.where(pc > 1e2, np.nan, pc)
        # where the window held no road, the nearest value
        idx = ndi.distance_transform_edt(np.isnan(pc), return_distances=False, return_indices=True)
        pc = pc[tuple(idx)]
        up = np.repeat(np.repeat(pc, f, 0), f, 1)
        full = np.pad(up, ((0, crop.shape[0] - hh), (0, crop.shape[1] - ww)), mode='edge')
        surface[..., c] = ndi.gaussian_filter(full, 2)
    if all_bright:
        # a near road is mostly trail: its surface is what the road shows where no trail burns,
        # locally (the median of those pixels within ~100 px), lit by its street lamps as it was
        lab, n = ndi.label(m)
        dark_lvl = np.zeros(n + 1)
        for i in range(1, n + 1):
            dark_lvl[i] = np.percentile(Lc[lab == i], 10)
        quiet = m & (Lc < np.maximum(dark_lvl[lab] * 5, cfg.get('trail_level', 0.06)))
        r = size // 2
        num = np.stack([ndi.uniform_filter(np.where(quiet, crop[..., c], 0), size) for c in range(3)], -1)
        den = ndi.uniform_filter(quiet.astype(np.float32), size)[..., None]
        surface = np.where(den > 0.02, num / np.maximum(den, 1e-6), surface)
    if all_bright:
        # trails burn far above the asphalt; lit pavements and house fronts in the stroke do not
        bright = m & ~quiet
    else:
        bright = m & (Lc > np.maximum((surface @ LUM) * 6, 0.08))       # the streak itself, not its glow
    if not all_bright:
        # along the other roads only streaks: thin bright lines at least ~25 px long (any direction),
        # not lamps (round) or lit walls (wide)
        length = max(int(0.012 * H), 9)
        lines = np.zeros_like(bright)
        for ang in np.arange(0, np.pi, np.pi / 12):
            t = np.arange(-(length // 2), length // 2 + 1)
            fp = np.zeros((length, length), bool)
            fp[np.clip(np.round(t * np.sin(ang)).astype(int) + length // 2, 0, length - 1),
               np.clip(np.round(t * np.cos(ang)).astype(int) + length // 2, 0, length - 1)] = True
            lines |= ndi.binary_opening(bright, structure=fp)
        disk = np.hypot(*np.mgrid[-7:8, -7:8]) <= 7                  # wider than any streak
        wide = ndi.binary_dilation(ndi.binary_opening(bright, structure=disk), iterations=2)
        bright = lines & ~wide
    trail = ndi.binary_dilation(bright, iterations=4 if all_bright else 3) & ndi.binary_dilation(m, iterations=4)
    w = ndi.gaussian_filter(trail.astype(np.float32), 1.5)[..., None]
    bg[y0:y1, x0:x1] = crop * (1 - w) + np.minimum(surface, crop) * w
    trails_found[y0:y1, x0:x1] |= trail
    return int(trail.sum())
n_near = clear_trails(near, True, 101)
n_far = clear_trails(roads_mask & ~near, False, 41)
print(f"light trails cleared: {n_near} px on near roads, {n_far} px along the others")
Image.fromarray((trails_found * 255).astype(np.uint8)).save(os.path.join(work, 'trails.png'))
preview(bg, 'cleared.png')
L = bg @ LUM

# ── 2. point lights in the sharp photo ─────────────────────────────────────
# A lamp is a small bright core over its surroundings (a 13 × 13 top-hat). Its light, summed over
# the core, is what an out-of-focus lens spreads over a disc: the disc's brightness is that sum
# over the disc's area. In an SDR photo the cores clip; `lift` rebuilds them.
opened = np.stack([ndi.grey_opening(bg[..., c], size=(13, 13)) for c in range(3)], -1)
top = np.clip(bg - opened, 0, None)
T = top @ LUM
cand = (T == ndi.maximum_filter(T, size=9)) & (T > 0.03)
ys, xs = np.nonzero(cand)
R = 4
yy, xx = np.mgrid[-R:R + 1, -R:R + 1]
win = np.hypot(xx, yy) <= R

def lift(y, x):
    """SDR: a clipped core hides how bright the lamp is. A lamp's image falls off like a Gaussian
    (σ ≈ 1.2 px here), so a core of A clipped pixels means a peak of exp(A / (π σ²)) times the
    clip level; the light the clip took off is added back."""
    patch = bg[y - R:y + R + 1, x - R:x + R + 1]
    clipped = (patch.max(-1) >= 0.97) & win
    A = float(clipped.sum())
    if A == 0: return 1.0
    sigma2 = 1.2 ** 2
    peak = np.exp(min(A / (np.pi * sigma2), 6.0))
    # half: the camera's shoulder already holds some of it; at most 4×, so no lamp outshines the
    # brightest ones a real HDR photo of the same city shows
    return min(1.0 + (peak - 1.0) * 0.5, 4.0)

sharp = []
for x, y in zip(xs, ys):
    if x < R or y < R or x >= W - R or y >= H - R: continue
    if y < 0.3 * H or near[y, x]: continue
    rgb = top[y - R:y + R + 1, x - R:x + R + 1][win].sum(0)
    if float(rgb @ LUM) <= 0: continue
    # colour from the pixels that did not clip: a clipped core is white whatever the lamp's colour
    unclipped = win & (bg[y - R:y + R + 1, x - R:x + R + 1].max(-1) < 0.95)
    tint = top[y - R:y + R + 1, x - R:x + R + 1][unclipped].sum(0) if unclipped.sum() >= 4 else rgb
    col = tint / max(float(tint.max()), 1e-6)
    if col[0] < 0.45 * col[2]: continue        # sky-blue rims along sharp edges, not lamps
    flux = float(rgb @ LUM) * (lift(y, x) if cfg.get('sdr') else 1.0)
    sharp.append(dict(x=int(x), y=int(y), flux=flux, color=col.tolist()))
print(f"sharp photo: {len(sharp)} point lights")

# ── 3. the reference: registration and its discs ───────────────────────────
ref = None
if cfg.get('reference'):
    ref = tifffile.imread(cfg['reference'])[..., :3].astype(np.float32)
    ref = np.clip(ref, 0, None)
    assert ref.shape[:2] == (H, W)
    Lr = ref @ LUM

    # the disc: isolated discs (nothing within 110 px), each fitted with a flat disc and a
    # logistic edge over the residual of a grey opening wider than any disc. A half-maximum
    # radius over a narrower opening (as this step first did) eats the discs' edges.
    B = ndi.gaussian_filter(ndi.grey_opening(Lr, size=(121, 121)), 10)
    res = Lr - B
    Rs = ndi.uniform_filter(res, 25)
    pk = (Rs == ndi.maximum_filter(Rs, size=61)) & (Rs > 0.02)
    pys, pxs = np.nonzero(pk)
    pts = np.stack([pxs, pys], 1)
    Yq, Xq = np.mgrid[-60:61, -60:61]
    fits = []
    for x, y in pts:
        if x < 70 or y < 70 or x > W - 71 or y > H - 71 or y < 0.45 * H: continue
        if np.sort(np.hypot(*(pts - [x, y]).T))[1] < 110: continue
        patch = res[y - 60:y + 61, x - 60:x + 61]
        def model(t):
            cx, cy, R, w, a, c = t
            return a / (1 + np.exp((np.hypot(Xq - cx, Yq - cy) - R) / w)) + c
        t = least_squares(lambda t: (model(t) - patch).ravel(), [0, 0, 27, 3, float(patch[55:66, 55:66].mean()), 0],
                          bounds=([-15, -15, 5, 0.3, 0, -1], [15, 15, 55, 15, 50, 1])).x
        if t[3] < 2: fits.append([*t, x, y])   # a clean edge: nothing else overlapping it
    fits = np.array(fits)
    disc_ref, edge_ref = float(np.median(fits[:, 2])), float(np.median(fits[:, 3]))


    def small(a, f):
        h, w = a.shape[0] // f * f, a.shape[1] // f * f
        return a[:h, :w].reshape(h // f, f, w // f, f).mean((1, 3))
    cap = np.percentile(L, 99.5)
    # bg coordinates of a reference pixel: s·(x − c) + c + d
    def warp(img, s, dx, dy, shape):
        h, w = shape
        gy, gx = np.mgrid[0:h, 0:w].astype(np.float32)
        X = s * (gx - w / 2) + w / 2 + dx
        Y = s * (gy - h / 2) + h / 2 + dy
        return ndi.map_coordinates(img, [Y, X], order=1, mode='nearest')
    best = None
    for f, scales, span in ((8, np.arange(0.90, 1.1001, 0.004), None), (4, None, 3), (2, None, 2)):
        sb = np.log(small(ndi.gaussian_filter(np.minimum(L, cap), 6), f) + 0.01)
        sr = np.log(small(Lr, f) + 0.01)
        h, w = sr.shape
        m = h // 10
        def ncc(a, b):
            a, b = a[m:-m, m:-m].ravel(), b[m:-m, m:-m].ravel()
            a, b = a - a.mean(), b - b.mean()
            return float((a * b).sum() / np.sqrt((a * a).sum() * (b * b).sum()))
        if scales is not None:
            # coarse: every scale, the shift from an FFT cross-correlation
            for s in scales:
                wb = warp(sb, s, 0, 0, (h, w))
                a, b = wb - wb.mean(), sr - sr.mean()
                xc = np.real(np.fft.ifft2(np.fft.fft2(b) * np.conj(np.fft.fft2(a))))
                iy, ix = np.unravel_index(np.argmax(xc), xc.shape)
                dy = -(iy if iy < h / 2 else iy - h); dx = -(ix if ix < w / 2 else ix - w)
                sc = ncc(warp(sb, s, dx, dy, (h, w)), sr)
                if best is None or sc > best[0]: best = (sc, s, dx * f, dy * f)
        else:
            _, s0, dx0, dy0 = best
            best = (ncc(warp(sb, s0, dx0 / f, dy0 / f, (h, w)), sr), s0, dx0, dy0)   # scores only compare at one resolution
            cands = [(s, dx, dy) for s in np.arange(s0 - 0.004, s0 + 0.0041, 0.001)
                     for dx in np.arange(dx0 / f - span, dx0 / f + span + 0.01, 0.5)
                     for dy in np.arange(dy0 / f - span, dy0 / f + span + 0.01, 0.5)]
            for s, dx, dy in cands:
                sc = ncc(warp(sb, s, dx, dy, (h, w)), sr)
                if sc > best[0]: best = (sc, s, dx * f, dy * f)
        print(f"  registration @1/{f}: ncc {best[0]:.4f} scale {best[1]:.4f} shift ({best[2]:.0f}, {best[3]:.0f}) px")
    _, S, DX, DY = best
    # then a perspective transform (the photo's perspective may have been corrected, the
    # reference's not): ECC on log luminance over the city, at a quarter of the size
    f = 4
    # the sharp photo blurred by the reference's own disc, so both show the same discs
    rd = int(round(disc_ref)); kq = np.mgrid[-rd - 1:rd + 2, -rd - 1:rd + 2]
    kdisc = np.clip(rd + 0.5 - np.hypot(kq[0], kq[1]), 0, 1); kdisc /= kdisc.sum()
    sb = np.log(small(fftconvolve(L, kdisc, mode='same'), f) + 1e-3).astype(np.float32)
    sr = np.log(small(Lr, f) + 1e-3).astype(np.float32)
    D = np.diag([1 / f, 1 / f, 1])
    Hs = np.array([[S, 0, (1 - S) * W / 2 + DX], [0, S, (1 - S) * H / 2 + DY], [0, 0, 1]])
    mask = np.zeros(sb.shape, np.uint8); mask[int(0.42 * sb.shape[0]):int(0.95 * sb.shape[0]), 20:-20] = 1
    warp_ = np.linalg.inv(D @ Hs @ np.linalg.inv(D)).astype(np.float32)        # bg → reference, at 1/f
    cc, warp_ = cv2.findTransformECC(sb, sr, warp_, cv2.MOTION_HOMOGRAPHY,
                                     (cv2.TERM_CRITERIA_EPS | cv2.TERM_CRITERIA_COUNT, 500, 1e-8), mask, 5)
    HREF = np.linalg.inv(D) @ np.linalg.inv(warp_.astype(np.float64)) @ D       # reference px → bg px
    HREF /= HREF[2, 2]
    S = float(np.sqrt(abs(np.linalg.det(HREF[:2, :2]))))
    print(f"  perspective: ecc {cc:.3f}, scale {S:.4f}, rotation {np.degrees(np.arctan2(HREF[1, 0], HREF[0, 0])):.2f}°")
    def ref_to_bg(x, y):
        p = cv2.perspectiveTransform(np.array([[[x, y]]], np.float64), HREF)[0, 0]
        return float(p[0]), float(p[1])
    # check: the isolated discs' centres, moved, against the sharp photo's bright lamps
    tl = L - ndi.grey_opening(L, size=(13, 13))
    lys, lxs = np.nonzero((tl == ndi.maximum_filter(tl, size=7)) & (tl > 0.05))
    miss, _ = cKDTree(np.stack([lxs, lys], 1)).query(
        cv2.perspectiveTransform((fits[:, 6:8] + fits[:, :2])[None].astype(np.float64), HREF)[0])
    print(f"  isolated discs' centres to the nearest sharp lamp: median {np.median(miss):.1f} px")
    disc_px, edge_px = disc_ref * S, edge_ref * S
    print(f"  disc radius {disc_px:.1f} px (edge {edge_px:.1f} px) from {len(fits)} isolated discs")
    json.dump(dict(reference_to_background=HREF.tolist()), open(os.path.join(work, 'registration.json'), 'w'), indent=1)

else:
    disc_px = cfg['disc_radius'] * H

# ── 4. the background: the drawn lamps taken out, lens blur ────────────────
def lens_blur(img, r):
    r = int(round(r))
    k = np.mgrid[-r - 1:r + 2, -r - 1:r + 2]
    kern = np.clip(r + 0.5 - np.hypot(k[0], k[1]), 0, 1).astype(np.float32); kern /= kern.sum()
    pad = r + 2
    return np.stack([fftconvolve(np.pad(img[..., c], pad, mode='reflect'), kern, mode='same')[pad:-pad, pad:-pad]
                     for c in range(img.shape[-1])], -1)

def remove_cores(img, points, bright=False):
    """The lamps that become discs leave the background: their cores, filled from around them.
    With `bright`, so does every bright lamp core (as for Plovdiv: 0.08 over its surroundings and
    0.25 overall), drawn or not, so the blur bakes no discs of its own into the background; the
    faint ones stay and blur into glow. Landmarks keep their pixels: their discs add to them."""
    mask = np.zeros((H, W), bool)
    core = (T > 0.03) & (L > 0.05)
    for p in points:
        x, y = p
        mask[max(y - 5, 0):y + 6, max(x - 5, 0):x + 6] |= core[max(y - 5, 0):y + 6, max(x - 5, 0):x + 6]
    if bright:
        mask |= (T > 0.08) & (L > 0.25)
        for _, (x0, y0, x1, y1) in boxes:
            mask[int(y0):int(y1) + 1, int(x0):int(x1) + 1] = False
    mask = ndi.binary_dilation(mask, iterations=2)
    keep = (~mask).astype(np.float32)
    num = np.stack([ndi.gaussian_filter(img[..., c] * keep, 5) for c in range(3)], -1)
    den = ndi.gaussian_filter(keep, 5)[..., None]
    w = ndi.gaussian_filter(mask.astype(np.float32), 1.0)[..., None]
    return img * (1 - w) + num / np.maximum(den, 1e-4) * w

# ── 5. lights ──────────────────────────────────────────────────────────────
area = np.pi * disc_px ** 2
boxes = [(lm, [lm['box'][0] * W, lm['box'][1] * H, lm['box'][2] * W, lm['box'][3] * H]) for lm in cfg.get('landmarks', [])]
in_box = lambda x, y: any(b[0] <= x <= b[2] and b[1] <= y <= b[3] for _, b in boxes)

def sharp_discs(exclude):
    """Discs from the sharp photo's lamps, brightest first, away from `exclude` (discs already
    placed). Lamps closer than 0.6 disc radii merge into one disc, as the lens would show them."""
    order = sorted(range(len(sharp)), key=lambda i: -sharp[i]['flux'])
    taken = np.zeros(len(sharp), bool)
    sxy = np.array([(p['x'], p['y']) for p in sharp], np.float32)
    if len(exclude):
        ex = np.array(exclude, np.float32)
        for i in range(len(sharp)):
            taken[i] = np.min(np.hypot(ex[:, 0] - sxy[i, 0], ex[:, 1] - sxy[i, 1])) < disc_px * 0.8
    lights = []
    for i in order:
        if taken[i]: continue
        p = sharp[i]
        if in_box(p['x'], p['y']): taken[i] = True; continue
        grp = np.nonzero(~taken & (np.hypot(sxy[:, 0] - p['x'], sxy[:, 1] - p['y']) < disc_px * 0.6))[0]
        taken[grp] = True
        flux = sum(sharp[j]['flux'] for j in grp)
        rgb = sum(np.array(sharp[j]['color']) * sharp[j]['flux'] for j in grp)
        lights.append(dict(x=p['x'], y=p['y'], i=scale * flux / area, color=rgb / max(float(rgb.max()), 1e-6)))
    return lights

if ref is not None:
    # The lamps are the reference's light, taken apart into its discs (as tools/plovdiv/lamps.py):
    #  • the light the reference has over the lamp-free, lens-blurred background (every point
    #    light of the sharp photo out of it), on the background's pixels, at its exposure (the
    #    open sky's median ratio)
    #  • less the haze: wider than a disc (grey opening 3 disc radii, smoothed over 3.6), the
    #    city's own glow rather than lamps
    #  • deconvolved (Richardson-Lucy, 80 rounds) with the reference's disc as measured (flat,
    #    logistic edge): one point for a lone lamp, several for a cluster, a scatter of faint
    #    ones over the far city
    #  • cut into lamps (a watershed around each peak, 0.35 disc radii apart at least): a lamp's
    #    light is the sum in its basin, made the scene's intensity through the scene's disc
    #    (bokehFragment: core 0.72, brighter towards the rim), its colour the reference's under it
    # Left alone: the top 30 % (sky), near roads (cars caught passing), landmark boxes (done
    # below), lamps fainter than the city's background and sky-blue light.
    lamp_free = lens_blur(np.minimum(remove_cores(bg, [(p['x'], p['y']) for p in sharp], bright=True), 1.2), disc_px)
    ref_on_bg = cv2.warpPerspective(ref, HREF, (W, H), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
    mid = (slice(int(H * 0.05), int(H * 0.4)), slice(int(W * 0.25), int(W * 0.7)))
    ratio = float(np.median((lamp_free[mid] @ LUM) / np.maximum(ref_on_bg[mid] @ LUM, 1e-4)))
    print(f"  background / reference exposure: {ratio:.3f}")
    gy, gx = np.mgrid[0:H, 0:W]
    cb = ((gy // 160 + gx // 160) % 2).astype(bool)[..., None]
    preview(np.where(cb, ref_on_bg * ratio, np.minimum(bg, 1.5)), 'registration.png', gain=3)
    light = ref_on_bg * ratio - lamp_free
    hz = int(3 * disc_px) | 1
    haze = np.stack([ndi.uniform_filter(ndi.grey_opening(light[..., c], size=(hz, hz)), int(3.6 * disc_px) | 1)
                     for c in range(3)], -1)
    light = np.clip(light - haze, 0, None)
    open_ = (gy >= 0.3 * H) & ~ndi.binary_dilation(near, iterations=int(disc_px))
    for _, (x0, y0, x1, y1) in boxes:
        open_[int(y0):int(y1) + 1, int(x0):int(x1) + 1] = False
    data = (light @ LUM) * open_
    R = int(disc_px + 6 * edge_px) + 2
    yk, xk = np.mgrid[-R:R + 1, -R:R + 1]
    psf = 1 / (1 + np.exp((np.hypot(xk, yk) - disc_px) / max(edge_px, 0.5))); psf = (psf / psf.sum()).astype(np.float32)
    est = np.full_like(data, data.mean() + 1e-6)
    for _ in range(80):
        est *= fftconvolve(data / np.maximum(fftconvolve(est, psf, mode='same'), 1e-6), psf[::-1, ::-1], mode='same')
        est *= open_
    smooth = ndi.gaussian_filter(est, 0.17 * disc_px)
    pks = peak_local_max(smooth, min_distance=max(int(0.35 * disc_px), 1), threshold_abs=1e-5, exclude_border=False)
    markers = np.zeros((H, W), int); markers[pks[:, 0], pks[:, 1]] = np.arange(1, len(pks) + 1)
    basins = watershed(-smooth, markers, mask=est > 1e-6)
    ids = np.arange(1, len(pks) + 1)
    mass, centres = ndi.sum(est, basins, ids), ndi.center_of_mass(est, basins, ids)
    kd = np.hypot(*np.mgrid[-int(disc_px) - 2:int(disc_px) + 3, -int(disc_px) - 2:int(disc_px) + 3]) / disc_px
    per_intensity = float((np.clip((1.035 - kd) / 0.07, 0, 1) * (0.72 + np.clip((kd - 0.55) / 0.42, 0, 1) * 0.55)).sum())
    # the faintest lamp kept: as bright as the city's background (its median), as for Plovdiv
    # (0.03 there): fainter than that, a disc doesn't show against the city
    floor = float(np.median((lamp_free @ LUM)[int(0.55 * H):int(0.9 * H)]))
    lights, blue = [], 0
    for m, (y, x) in zip(mass, centres):
        lum = m / per_intensity
        if lum < floor: continue
        yi, xi = int(round(y)), int(round(x))
        y0, x0 = max(yi - R, 0), max(xi - R, 0)
        p = light[y0:yi + R + 1, x0:xi + R + 1]
        q = psf[R - (yi - y0):R - (yi - y0) + p.shape[0], R - (xi - x0):R - (xi - x0) + p.shape[1]]
        col = (p * q[..., None]).sum((0, 1)); col = col / max(float(col.max()), 1e-6)
        if col[0] < 0.45 * col[2]: blue += 1; continue
        lights.append(dict(x=int(round(x)), y=int(round(y)), i=lum / max(float(col @ LUM), 1e-3), color=col))
    print(f"  {len(lights)} lamps from the reference's light, as bright as the city's background ({floor:.4f}) or brighter "
          f"({blue} sky-blue left out)")
    # the sharp photo's flux → disc intensity, for the landmarks: each lamp's light against the
    # summed flux of the sharp lamps under it (within 0.8 disc radii)
    sxy = np.array([(p['x'], p['y']) for p in sharp], np.float32); st = cKDTree(sxy)
    pairs = []
    for l in lights:
        under = st.query_ball_point((l['x'], l['y']), 0.8 * disc_px)
        if under: pairs.append((l['i'] * float(l['color'] @ LUM), sum(sharp[j]['flux'] for j in under)))
    scale = float(np.median([a / b for a, b in pairs])) * area if pairs else cfg.get('intensity_scale', 10.0)
    print(f"  intensity = {scale:.2f} × flux / disc area (median over {len(pairs)} lamps)")
else:
    scale = cfg['intensity_scale']
    lights = sharp_discs([])
if ref is None: lights = [l for l in lights if l['i'] > 0.02]    # with a reference, the floor above

# landmarks: the lit structure itself, on a grid, saturated and boosted
marks = []
for lm, (x0, y0, x1, y1) in boxes:
    step = max(disc_px * 0.55, 4)
    lit = top                                                # the lit surfaces over their surroundings
    n0 = len(marks)
    cells = []
    for cy in np.arange(y0 + step / 2, y1, step):
        for cx in np.arange(x0 + step / 2, x1, step):
            a, b = int(cy - step / 2), int(cx - step / 2)
            cell = lit[a:a + int(step), b:b + int(step)].reshape(-1, 3)
            rgb = cell.sum(0)
            lum = float(rgb @ LUM)
            c = rgb / max(float(rgb.max()), 1e-6)
            c = np.power(c, lm.get('saturate', 1.0)); c /= c.max()
            f = lum * (lift(int(cy), int(cx)) if cfg.get('sdr') and 4 <= cy < H - 4 and 4 <= cx < W - 4 else 1)
            cells.append(dict(x=int(cx), y=int(cy), f=f, color=c))
    # only the cells that are really lit: a tenth of the brightest one's light or more
    top_f = max((c['f'] for c in cells), default=0)
    for c in cells:
        if c['f'] >= 0.1 * top_f and c['f'] > 0:
            marks.append(dict(x=c['x'], y=c['y'], i=scale * c['f'] / area * lm.get('boost', 1.0), color=c['color'], landmark=lm['name']))
    print(f"  {lm['name']}: {len(marks) - n0} discs")

# keep the brightest; the rest stay in the background
lights.sort(key=lambda l: -l['i'])
lights = lights[:cfg.get('max_lights', 400)]
drawn = lights + marks
print(f"lights: {len(lights)} lamps + {len(marks)} landmark discs; intensity 50/90/99 %: "
      f"{[round(float(np.percentile([l['i'] for l in drawn], q)), 2) for q in (50, 90, 99)]}, max {max(l['i'] for l in drawn):.2f}")

# flickering lamps: the drawn lamps on each green patch flicker; a patch with none gets its own lamp
groups = {}
for fl in heat['flickers']: groups.setdefault(fl['group'], []).append(fl)
flick, steady = [], list(range(len(lights)))
reach = (0.8 if ref is not None else 1.3) * disc_px    # the reference's lamps are dense: only those on the patch
for lamps in groups.values():
    mine = [i for i in steady if any(np.hypot(lights[i]['x'] - fl['position'][0] * W, lights[i]['y'] - fl['position'][1] * H) <= reach for fl in lamps)]
    if mine:
        for i in mine: flick.append(lights[i])
        steady = [i for i in steady if i not in mine]
    else:
        for fl in lamps:
            x, y = int(fl['position'][0] * W), int(fl['position'][1] * H)
            sub = [p for p in sharp if abs(p['x'] - x) <= 6 and abs(p['y'] - y) <= 6]
            flux = max((p['flux'] for p in sub), default=fl['peak'] * 4)
            flick.append(dict(x=x, y=y, i=min(scale * flux / area, float(np.percentile([l['i'] for l in lights], 90))),
                              color=np.array(fl['color'])))
steady_l = [lights[i] for i in steady]

# background: every drawn lamp out, the landmarks' own pixels stay (their discs add to them)
if ref is not None:
    blurred = lamp_free                      # every point light out: the reference's light is the lamps
else:
    clean = remove_cores(bg, [(l['x'], l['y']) for l in steady_l + flick], bright=True)
    clean = np.minimum(clean, 1.2)
    blurred = lens_blur(clean, disc_px)
preview(blurred, 'background_preview.png')

# check image: every disc on the blurred background
ov = Image.fromarray(to8(blurred, 1.6)).resize((1600, round(1600 * H / W)), Image.LANCZOS)
d = ImageDraw.Draw(ov); f = 1600 / W
for l in drawn + flick:
    col = tuple(int(255 * v) for v in np.clip(l['color'], 0, 1))
    r = 1.5 + min(6, l['i'] * 1.5)
    d.ellipse([l['x'] * f - r, l['y'] * f - r, l['x'] * f + r, l['y'] * f + r], outline=col)
ov.save(os.path.join(work, 'lights.png'))

# ── 6. write ───────────────────────────────────────────────────────────────
name = cfg['name']
enum = name[0].upper() + name[1:] + 'Data'
def light_rows(ls):
    rows = sorted(((l['x'] / W, l['y'] / H, l['i'], *np.clip(l['color'], 0, 1)) for l in ls), key=lambda r: (r[1], r[0]))
    return "".join("        .init({:.5f}, {:.5f}, {:.3f}, {:.3f}, {:.3f}, {:.3f}),\n".format(*r) for r in rows)
kinds = dict(street='.street', medium='.medium', highway='.highway')
with open(cfg['swift'], 'w') as out:
    out.write(f"""//
//  {os.path.basename(cfg['swift'])}
//  rain
//
//  Generated by tools/photocity from a photograph{' and an out-of-focus reference of the same view' if ref is not None else ''},
//  and heatmaps painted over it. Do not edit by hand.
//

import simd

extension PhotoSceneData {{
    static let {name} = PhotoSceneData(
        photoAspect: {W / H:.5f},
        discRadius: {disc_px / H:.5f},
        lights: {enum}.lights,
        flickers: {enum}.flickers,
        roads: {enum}.roads,
        stops: {enum}.stops)
}}

private enum {enum} {{

    static let lights: [PhotoSceneData.Light] = [
{light_rows(steady_l + marks)}    ]

    static let flickers: [PhotoSceneData.Light] = [
{light_rows(flick)}    ]

    static let roads: [PhotoSceneData.Road] = [
""")
    for r in heat['roads']:
        pts = ", ".join("SIMD2({:.5f}, {:.5f})".format(*p) for p in r['points'])
        out.write(f"        .init({kinds[r['kind']]}, width: {r['width']:.4f}, [{pts}]),\n")
    out.write("    ]\n\n    static let stops: [PhotoSceneData.Stop] = [\n")
    for s in heat['stops']:
        out.write("        .init([" + ", ".join("SIMD2({:.5f}, {:.5f})".format(*h) for h in s['heads']) + "]),\n")
    out.write("    ]\n}\n")

w = cfg['width']; h = round(w * H / W)
chans = [np.asarray(Image.fromarray(blurred[..., c]).resize((w, h), Image.BOX), np.float32) for c in range(3)]
rgba = np.stack(chans + [np.ones_like(chans[0])], -1).astype(np.float16)
bits = rgba.view(np.uint16)
rgba = (((bits.astype(np.uint32) + 4) & 0xFFF8).astype(np.uint16)).view(np.float16)
import struct
with open(cfg['raw'], 'wb') as out:
    out.write(b"RGBH" + struct.pack("<II", w, h)); out.write(rgba.tobytes())
print(f"wrote {cfg['swift']}: {len(steady_l)} steady, {len(marks)} landmark, {len(flick)} flickering; "
      f"disc radius {disc_px / H:.5f}; background {w}x{h}")
