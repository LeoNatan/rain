"""
heatmaps.py <bg_linear.tiff> <heatmap_linear.tiff> [<heatmap_linear.tiff> …] <out_dir>

Reads hand-painted heatmaps drawn over the background (same framing, transparent elsewhere):
  green   sources of random occasional flickers (the lamps under the paint)
  yellow  streets: occasional traffic
  orange  medium traffic (colours are read as painted: gamma-encoded Display P3)
  red     highway: heavy traffic
  blue    traffic lights: each dab is one stop, with its own signal
and writes their geometry, in fractions of the photo, to <out_dir>/heatmaps.json, a check image
(<out_dir>/heatmaps.png), and two masks for the background's long-exposure light trails:
<out_dir>/near_roads.png (the near roads' strokes: everything bright on them is trail) and
<out_dir>/roads.png (every road's stroke: long thin streaks on them are trails).

Roads are the centre lines of the painted strokes. A stroke that branches is cut at each fork:
the two arms that continue most nearly straight stay one road, every other arm is a road of its
own. Each road runs from its far end (higher in the picture) to its near end. A stroke much wider
than a brush line (a road painted edge to edge, close to the camera) is a near road: its painted
width is kept, so cars can use its lanes.
"""
import json, os, sys
import numpy as np, tifffile
from scipy import ndimage as ndi
from skimage.morphology import skeletonize

args = sys.argv[1:]
bg_path, maps, out = args[0], args[1:-1], args[-1]
os.makedirs(out, exist_ok=True)
LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)

bg = tifffile.imread(bg_path)[..., :3].astype(np.float32)
H, W = bg.shape[:2]
L = bg @ LUM

NAMES = ('green', 'yellow', 'orange', 'red', 'blue')
# linear sRGB (the converted heatmaps) → linear Display P3
SRGB_TO_P3 = np.array([[0.8225, 0.1774, 0.0000],
                       [0.0332, 0.9669, 0.0000],
                       [0.0171, 0.0724, 0.9108]], np.float32)
cls = {k: np.zeros((H, W), bool) for k in NAMES}
for p in maps:
    a = tifffile.imread(p).astype(np.float32)
    assert a.shape[:2] == (H, W), p
    alpha = a[..., 3]
    rgb = a[..., :3] / np.maximum(alpha[..., None], 1e-4)
    # classify the colours as they were painted: Display P3, gamma-encoded. In linear light an
    # orange's green all but vanishes (P3 (0.71, 0.17, 0) is linear (0.46, 0.025, 0)).
    rgb = np.clip(rgb @ SRGB_TO_P3.T, 0, None)
    rgb = np.where(rgb <= 0.0031308, 12.92 * rgb, 1.055 * np.power(rgb, 1 / 2.4) - 0.055)
    rgb = rgb / np.maximum(rgb.max(-1, keepdims=True), 1e-4)
    on = alpha > 0.35
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    cls['yellow'] |= on & (r > 0.7) & (g > 0.7) & (b < 0.3)
    cls['orange'] |= on & (r > 0.7) & (g > 0.12) & (g < 0.65) & (b < 0.3)
    cls['green'] |= on & (g > 0.7) & (r < 0.3) & (b < 0.3)
    cls['red'] |= on & (r > 0.7) & (g < 0.1) & (b < 0.3)
    cls['blue'] |= on & (b > 0.7) & (r < 0.3) & (g < 0.3)
# where a yellow stroke runs into a red one, the soft brush blends them: that is not orange paint
for a, b in (('yellow', 'red'), ('yellow', 'orange'), ('orange', 'red')):
    seam = ndi.binary_dilation(cls[a], iterations=4) & ndi.binary_dilation(cls[b], iterations=4)
    for k in NAMES:
        if k not in (a, b): cls[k] &= ~seam

def components(mask, min_px):
    lab, n = ndi.label(mask)
    res = []
    for i, sl in enumerate(ndi.find_objects(lab), 1):
        m = lab[sl] == i
        if m.sum() >= min_px: res.append((sl, m))
    return res

def frac(x, y): return [float(x) / W, float(y) / H]

# ── roads ───────────────────────────────────────────────────────────────────
NB = [(dy, dx) for dy in (-1, 0, 1) for dx in (-1, 0, 1) if dy or dx]

def skeleton_graph(skel):
    """Pixels of a skeleton → (nodes, edges): nodes are ends and forks, edges pixel paths between them."""
    ys, xs = np.nonzero(skel)
    pix = set(zip(ys.tolist(), xs.tolist()))
    nbrs = {p: [(p[0] + dy, p[1] + dx) for dy, dx in NB if (p[0] + dy, p[1] + dx) in pix] for p in pix}
    nodes = {p for p in pix if len(nbrs[p]) != 2}
    # forks are often a clump of pixels: treat each clump as one node
    clump = {}
    for p in nodes:
        if p in clump: continue
        stack, members = [p], []
        clump[p] = p
        while stack:
            q = stack.pop(); members.append(q)
            for n in nbrs[q]:
                if n in nodes and n not in clump: clump[n] = p; stack.append(n)
    edges, seen = [], set()
    for p in nodes:
        for n in nbrs[p]:
            if n in nodes:
                if clump[n] != clump[p] and (p, n) not in seen and (n, p) not in seen:
                    seen.add((p, n)); edges.append((clump[p], clump[n], [p, n]))
                continue
            if (p, n) in seen: continue
            path, prev, cur = [p, n], p, n
            while cur not in nodes:
                nxt = [m for m in nbrs[cur] if m != prev]
                if not nxt: break
                prev, cur = cur, nxt[0]
                path.append(cur)
            # the walk from the other end starts with these two pixels the other way round
            seen.add((path[-1], path[-2])); seen.add((p, n))
            if cur in nodes and clump[cur] == clump[p] and len(path) < 4: continue
            edges.append((clump[p], clump.get(cur, cur), path))
    if not nodes and pix:       # a closed loop: cut it anywhere
        p0 = next(iter(pix)); path, prev, cur = [p0], None, p0
        while True:
            nxt = [m for m in nbrs[cur] if m != prev and m not in path[-3:]]
            if not nxt or nxt[0] == p0: break
            prev, cur = cur, nxt[0]; path.append(cur)
        edges.append((p0, path[-1], path))
    return edges

def plen(path): return float(np.sum(np.hypot(*np.diff(np.array(path, np.float32), axis=0).T))) if len(path) > 1 else 0.0

def prune(edges, min_len):
    """Drops short spurs (an edge with a free end, shorter than min_len) until none are left."""
    while True:
        deg = {}
        for a, b, _ in edges: deg[a] = deg.get(a, 0) + 1; deg[b] = deg.get(b, 0) + 1
        spur = [i for i, (a, b, p) in enumerate(edges)
                if (deg[a] == 1) != (deg[b] == 1) and plen(p) < min_len]
        if not spur or len(edges) <= 1: return edges
        edges = [e for i, e in enumerate(edges) if i not in spur[:1]]
        # merge edges joined at a node of degree 2
        while True:
            deg = {}
            for a, b, _ in edges: deg[a] = deg.get(a, 0) + 1; deg[b] = deg.get(b, 0) + 1
            two = [n for n, d in deg.items() if d == 2 and sum(1 for a, b, _ in edges if a == n == b) == 0]
            if not two: break
            n = two[0]
            i, j = [k for k, (a, b, _) in enumerate(edges) if n in (a, b)][:2]
            (a1, b1, p1), (a2, b2, p2) = edges[i], edges[j]
            if b1 != n: a1, b1, p1 = b1, a1, p1[::-1]
            if a2 != n: a2, b2, p2 = b2, a2, p2[::-1]
            edges = [e for k, e in enumerate(edges) if k not in (i, j)] + [(a1, b2, p1 + p2[1:])]

def heading(path, at_start, span=12):
    p = np.array(path, np.float32)
    k = min(span, len(p) - 1)
    d = (p[k] - p[0]) if at_start else (p[-1 - k] - p[-1])
    return d / max(float(np.hypot(*d)), 1e-6)          # pointing away from the node, into the arm

def chains(edges):
    """Joins arms through forks: at every fork the straightest pair continues, the rest end there."""
    arms = {}
    for i, (a, b, p) in enumerate(edges):
        arms.setdefault(a, []).append((i, True)); arms.setdefault(b, []).append((i, False))
    link = {}
    for n, ends in arms.items():
        if len(ends) < 2: continue
        best, pair = 2.0, None
        for x in range(len(ends)):
            for y in range(x + 1, len(ends)):
                (i, si), (j, sj) = ends[x], ends[y]
                if i == j: continue
                c = float(np.dot(heading(edges[i][2], si), heading(edges[j][2], sj)))   # −1: straight on
                if c < best: best, pair = c, (ends[x], ends[y])
        if pair and best < -0.5:
            link[pair[0]] = pair[1]; link[pair[1]] = pair[0]
    used, out = set(), []
    for i in range(len(edges)):
        if i in used: continue
        # walk back to a free end, then forward
        cur, start_side = i, True
        visited = {i}
        while (cur, start_side) in link:
            j, sj = link[(cur, start_side)]
            if j in visited: break
            visited.add(j); cur, start_side = j, not sj
        path, e, side = [], cur, start_side
        while True:
            used.add(e)
            p = edges[e][2]
            seg = p if side else p[::-1]
            path += seg if not path else seg[1:]
            nxt = link.get((e, not side))
            if not nxt or nxt[0] in used: break
            e, side = nxt[0], nxt[1]
        out.append(path)
    return out

def rdp(pts, eps):
    if len(pts) < 3: return pts
    a, b = pts[0], pts[-1]
    ab = b - a; n = np.linalg.norm(ab) + 1e-9
    d = np.abs(ab[0] * (pts[:, 1] - a[1]) - ab[1] * (pts[:, 0] - a[0])) / n
    i = int(np.argmax(d))
    if d[i] > eps: return np.vstack([rdp(pts[:i + 1], eps)[:-1], rdp(pts[i:], eps)])
    return np.array([a, b])

def smooth(pts, rounds=2):
    """Chaikin corner cutting: the simplified centre line becomes a smooth curve, ends kept."""
    for _ in range(rounds):
        if len(pts) < 3: return pts
        q = [pts[0]]
        for a, b in zip(pts[:-1], pts[1:]):
            q += [0.75 * a + 0.25 * b, 0.25 * a + 0.75 * b]
        q.append(pts[-1])
        pts = np.array(q, np.float32)
    return pts

NEAR_WIDTH = 0.02 * H          # a stroke this wide reaching the bottom of the picture: a road painted edge to edge
near_mask = np.zeros((H, W), bool)
road_mask = np.zeros((H, W), bool)
roads = []
for kind, name in (('yellow', 'street'), ('orange', 'medium'), ('red', 'highway')):
    for sl, m in components(cls[kind], 40):
        y0, x0 = sl[0].start, sl[1].start
        mp = np.pad(m, 2)
        skel = skeletonize(mp)
        width = float(m.sum()) / max(float(skel.sum()), 1.0)
        if sl[0].stop < 0.3 * H: continue            # a speck in the sky is not a road
        near = width > NEAR_WIDTH and sl[0].stop > 0.85 * H
        if near: near_mask[sl] |= m
        road_mask[sl] |= m
        ys, xs = np.nonzero(m)
        pts = np.stack([xs, ys], 1).astype(np.float32)
        c = pts.mean(0)
        evals, evecs = np.linalg.eigh(np.cov((pts - c).T))
        paths = []
        if np.sqrt(evals[1] / max(evals[0], 1e-6)) > 1.8 and skel.sum() >= 8:
            edges = prune(skeleton_graph(skel), max(width * 1.2, 12))
            for path in chains(edges):
                arr = np.array([(x - 2, y - 2) for y, x in path], np.float32)
                if plen(arr) >= max(width, 10): paths.append(smooth(rdp(arr, 2.5)))
        if not paths:
            # a round dab: a short stretch of road along its longer axis
            ax = evecs[:, 1]; half = 1.6 * np.sqrt(evals[1])
            paths = [np.array([c - ax * half, c + ax * half], np.float32)]
        for path in paths:
            path = path + np.array([x0, y0], np.float32)
            if path[0, 1] > path[-1, 1]: path = path[::-1]          # far (higher up) → near
            roads.append(dict(kind=name, near=bool(near), width=width / H if near else 0.0,
                              points=[frac(x, y) for x, y in path]))
roads.sort(key=lambda r: ({'highway': 0, 'medium': 1, 'street': 2}[r['kind']], r['points'][0][1], r['points'][0][0]))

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

# ── traffic lights: every dab is a stop of its own ──────────────────────────
stops = []
for sl, m in components(cls['blue'], 3):
    full = np.zeros((H, W), bool); full[sl] = m
    cy, cx = ndi.center_of_mass(full)
    stops.append(dict(heads=[frac(cx, cy)]))
stops.sort(key=lambda s: (s['heads'][0][1], s['heads'][0][0]))

json.dump(dict(width=W, height=H, roads=roads, flickers=flickers, stops=stops),
          open(os.path.join(out, 'heatmaps.json'), 'w'), indent=1)
from PIL import Image, ImageDraw
Image.fromarray((ndi.binary_dilation(near_mask, iterations=6) * 255).astype(np.uint8)).save(os.path.join(out, 'near_roads.png'))
Image.fromarray((ndi.binary_dilation(road_mask, iterations=10) * 255).astype(np.uint8)).save(os.path.join(out, 'roads.png'))
count = lambda k: sum(r['kind'] == k for r in roads)
print(f"roads: {count('street')} streets, {count('medium')} medium, {count('highway')} highway "
      f"({sum(r['near'] for r in roads)} near); flicker sources: {len(flickers)}; stops: {len(stops)}")

v = np.clip(bg * 1.6, 0, 1)
v = np.where(v <= 0.0031308, 12.92 * v, 1.055 * np.power(v, 1 / 2.4) - 0.055)
im = Image.fromarray((v * 255).astype(np.uint8)).resize((1600, round(1600 * H / W)), Image.LANCZOS)
d = ImageDraw.Draw(im)
s = np.array([1600, round(1600 * H / W)])
colours = dict(highway=(255, 40, 40), medium=(255, 140, 0), street=(255, 230, 0))
for r in roads:
    p = [tuple(np.array(q) * s) for q in r['points']]
    d.line(p, fill=colours[r['kind']], width=3 if r['near'] else 2)
    d.ellipse([p[0][0] - 3, p[0][1] - 3, p[0][0] + 3, p[0][1] + 3], outline=(255, 255, 255))   # far end
for f in flickers:
    x, y = np.array(f['position']) * s
    d.ellipse([x - 4, y - 4, x + 4, y + 4], outline=(0, 255, 80), width=2)
for st in stops:
    for h in st['heads']:
        x, y = np.array(h) * s
        d.rectangle([x - 4, y - 4, x + 4, y + 4], outline=(60, 120, 255), width=2)
im.save(os.path.join(out, 'heatmaps.png'))
