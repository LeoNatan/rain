"""
heatmaps.py <bg_linear.tiff> <heatmap1_linear.tiff> [<heatmap2_linear.tiff> …] <out.json> [overlay.png]

Reads hand-painted heatmaps drawn over the background (same framing, transparent elsewhere):
  green   sources of random occasional flickers (the lamps under the paint)
  yellow  roads with occasional traffic
  red     highway with heavy traffic
  blue    traffic lights
and writes their geometry, in fractions of the photo, for export.py.
Roads are the centre lines of the painted strokes, oriented from their far end (higher in the
picture) to their near end.
"""
import json, sys
import numpy as np, tifffile
from scipy import ndimage as ndi
from skimage.morphology import skeletonize

args = sys.argv[1:]
overlay = args.pop() if args[-1].endswith('.png') else None
bg_path, maps, out = args[0], args[1:-1], args[-1]
LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)

bg = tifffile.imread(bg_path)[..., :3].astype(np.float32)
H, W = bg.shape[:2]
L = bg @ LUM

cls = {k: np.zeros((H, W), bool) for k in ('green', 'yellow', 'red', 'blue')}
for p in maps:
    a = tifffile.imread(p).astype(np.float32)
    assert a.shape[:2] == (H, W), p
    alpha = a[..., 3]
    rgb = a[..., :3] / np.maximum(alpha[..., None], 1e-4)
    rgb = rgb / np.maximum(rgb.max(-1, keepdims=True), 1e-4)
    on = alpha > 0.35
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    cls['yellow'] |= on & (r > 0.7) & (g > 0.7) & (b < 0.3)
    cls['green'] |= on & (g > 0.7) & (r < 0.3) & (b < 0.3)
    cls['red'] |= on & (r > 0.7) & (g < 0.3) & (b < 0.3)
    cls['blue'] |= on & (b > 0.7) & (r < 0.3) & (g < 0.3)

def components(mask, min_px):
    lab, n = ndi.label(mask)
    out = []
    for i, sl in enumerate(ndi.find_objects(lab), 1):
        m = lab[sl] == i
        if m.sum() >= min_px: out.append((sl, m))
    return out

def frac(x, y): return [float(x) / W, float(y) / H]

# ── roads: centre line of each stroke ───────────────────────────────────────
def longest_path(skel):
    ys, xs = np.nonzero(skel)
    if len(xs) < 2: return None
    idx = {(y, x): i for i, (y, x) in enumerate(zip(ys, xs))}
    nbr = [[idx[(y + dy, x + dx)] for dy in (-1, 0, 1) for dx in (-1, 0, 1)
            if (dy or dx) and (y + dy, x + dx) in idx] for y, x in zip(ys, xs)]
    def bfs(s):
        dist, prev, q = {s: 0}, {s: -1}, [s]
        for u in q:
            for v in nbr[u]:
                if v not in dist: dist[v] = dist[u] + 1; prev[v] = u; q.append(v)
        far = max(dist, key=dist.get)
        return far, prev
    a, _ = bfs(0); b, prev = bfs(a)
    path = []
    while b != -1: path.append((xs[b], ys[b])); b = prev[b]
    return np.array(path, np.float32)

def rdp(pts, eps):
    if len(pts) < 3: return pts
    a, b = pts[0], pts[-1]
    ab = b - a; n = np.linalg.norm(ab) + 1e-9
    d = np.abs(ab[0] * (pts[:, 1] - a[1]) - ab[1] * (pts[:, 0] - a[0])) / n
    i = int(np.argmax(d))
    if d[i] > eps: return np.vstack([rdp(pts[:i + 1], eps)[:-1], rdp(pts[i:], eps)])
    return np.array([a, b])

roads = []
for kind in ('yellow', 'red'):
    for sl, m in components(cls[kind], 40):
        y0, x0 = sl[0].start, sl[1].start
        ys, xs = np.nonzero(m)
        pts = np.stack([xs, ys], 1).astype(np.float32)
        c = pts.mean(0)
        evals, evecs = np.linalg.eigh(np.cov((pts - c).T))
        elong = np.sqrt(evals[1] / max(evals[0], 1e-6))
        path = None
        if elong > 1.8:
            path = longest_path(skeletonize(m))
        if path is None or len(path) < 8:
            # a round dab: a short stretch of road along its longer axis
            ax = evecs[:, 1]; half = 1.6 * np.sqrt(evals[1])
            path = np.array([c - ax * half, c + ax * half])
        else:
            path = rdp(path, 2.5)
        path = path + np.array([x0, y0], np.float32)
        if path[0, 1] > path[-1, 1]: path = path[::-1]          # far (higher up) → near
        roads.append(dict(kind='highway' if kind == 'red' else 'street',
                          points=[frac(x, y) for x, y in path]))
roads.sort(key=lambda r: (r['kind'] != 'highway', r['points'][0][1], r['points'][0][0]))

# ── flicker sources: the lamps under the green paint ────────────────────────
sky_like = lambda c: c[0] < 0.5 * c[2]
flickers = []
for group, (sl, m) in enumerate(components(cls['green'], 4)):
    full = np.zeros((H, W), bool); full[sl] = m
    zone = ndi.binary_dilation(full, iterations=4)
    Lz = np.where(zone, L, 0)
    peaks = (Lz == ndi.maximum_filter(Lz, size=9)) & zone
    ys, xs = np.nonzero(peaks)
    cands = []
    for x, y in zip(xs, ys):
        patch = bg[max(y - 1, 0):y + 2, max(x - 1, 0):x + 2].reshape(-1, 3).mean(0)
        around = np.median(L[max(y - 12, 0):y + 13, max(x - 12, 0):x + 13])
        if L[y, x] > max(0.25, 1.8 * around) and not sky_like(patch):
            cands.append((float(L[y, x]), x, y, patch))
    cands.sort(key=lambda c: -c[0])
    chosen = []
    for c in cands:
        if all(np.hypot(c[1] - d[1], c[2] - d[2]) >= 8 for d in chosen): chosen.append(c)
        if len(chosen) == 6: break
    if not chosen:
        # no lamp visible under the paint: the brightest non-sky pixel nearby gives the colour
        cy, cx = ndi.center_of_mass(full)
        cx, cy = int(round(cx)), int(round(cy))
        best = None
        for y in range(max(cy - 20, 0), min(cy + 21, H)):
            for x in range(max(cx - 20, 0), min(cx + 21, W)):
                if not sky_like(bg[y, x]) and (best is None or L[y, x] > best[0]): best = (float(L[y, x]), x, y, bg[y, x])
        col = best[3] if best else np.array([1.0, 0.78, 0.5], np.float32)
        chosen = [(best[0] if best else 0.3, cx, cy, col)]
    for peak, x, y, col in chosen:
        col = np.clip(col, 0, None); col = col / max(float(col.max()), 1e-6)
        flickers.append(dict(position=frac(x, y), color=[float(v) for v in col], peak=peak, group=group))

# ── traffic lights ──────────────────────────────────────────────────────────
signals = []
for sl, m in components(cls['blue'], 3):
    full = np.zeros((H, W), bool); full[sl] = m
    cy, cx = ndi.center_of_mass(full)
    signals.append(dict(position=frac(cx, cy)))

json.dump(dict(width=W, height=H, roads=roads, flickers=flickers, signals=signals), open(out, 'w'), indent=1)
print(f"roads: {sum(r['kind'] == 'street' for r in roads)} streets, {sum(r['kind'] == 'highway' for r in roads)} highway; "
      f"flicker sources: {len(flickers)}; traffic lights: {len(signals)}")

if overlay:
    from PIL import Image, ImageDraw
    v = np.clip(bg * 1.6, 0, 1)
    v = np.where(v <= 0.0031308, 12.92 * v, 1.055 * np.power(v, 1 / 2.4) - 0.055)
    im = Image.fromarray((v * 255).astype(np.uint8)).resize((1600, 1066), Image.LANCZOS)
    d = ImageDraw.Draw(im)
    s = np.array([1600, 1066])
    for r in roads:
        p = [tuple(np.array(q) * s) for q in r['points']]
        d.line(p, fill=(255, 40, 40) if r['kind'] == 'highway' else (255, 230, 0), width=2)
        d.ellipse([p[0][0] - 3, p[0][1] - 3, p[0][0] + 3, p[0][1] + 3], outline=(255, 255, 255))   # far end
    for f in flickers:
        x, y = np.array(f['position']) * s
        d.ellipse([x - 4, y - 4, x + 4, y + 4], outline=(0, 255, 80), width=2)
    for g in signals:
        x, y = np.array(g['position']) * s
        d.rectangle([x - 4, y - 4, x + 4, y + 4], outline=(60, 120, 255), width=2)
    im.save(overlay)
