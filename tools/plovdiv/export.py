"""
export.py <analysis_dir> <reference_linear.tiff> <background_linear.tiff> <heatmaps.json> <swift_out> <raw_out> <width>

Writes the Plovdiv scene's data:
  • <swift_out>: the lights found in the reference (photo fractions, linear intensity, colour), and
                 from the heatmaps (heatmaps.py): the flickering lamps, the roads, the traffic lights
  • <raw_out>:   the blurred, light-free background as linear half floats (RGBA), with a
                 12-byte header ("RGBH", width, height; little endian), uncompressed
"""
import json, sys, struct
import numpy as np, tifffile
from PIL import Image

out, ref_path, sharp_path, heat_path, swift_out, raw_out = sys.argv[1:7]
width = int(sys.argv[7])
LUM = np.array([0.2126, 0.7152, 0.0722], np.float32)
meta = json.load(open(f"{out}/lights.json"))
bg = np.load(f"{out}/bg_blurred.npy")
H, W = bg.shape[:2]

# the reference was exposed a little darker than the background: bring its lights to the same scale
ref = tifffile.imread(ref_path)[..., :3].astype(np.float32)
mid = (slice(int(H * 0.05), int(H * 0.4)), slice(int(W * 0.25), int(W * 0.7)))    # open sky
ratio = float(np.median((bg[mid] @ LUM) / np.maximum(ref[mid] @ LUM, 1e-4)))
print(f"background / reference exposure: {ratio:.3f}")

# Each light = the reference's disc core minus the background it will be drawn on
# (the blurred, light-free photo, at the reference's exposure): background + disc = reference.
reg = meta['registration']
yy, xx = np.mgrid[-6:7, -6:7]
core = np.hypot(xx, yy) <= 6
def disc(u, v):
    bx, by = u * W, v * H
    rx = (bx - reg['dx'] - W / 2) / reg['scale'] + W / 2       # back to the reference's pixels
    ry = (by - reg['dy'] - H / 2) / reg['scale'] + H / 2
    x, y, X, Y = int(round(rx)), int(round(ry)), int(round(bx)), int(round(by))
    if min(x, y, X, Y) < 6 or max(x, X) > W - 7 or max(y, Y) > H - 7: return None
    d = ref[y - 6:y + 7, x - 6:x + 7][core].mean(0) - bg[Y - 6:Y + 7, X - 6:X + 7][core].mean(0) / ratio
    return np.clip(d, 0, None)

# A floodlight in the bushes at the bottom right glares straight at the camera. The reference
# shows it as several overlapping discs, which one disc here can't be: it is left out, and
# lamps.py finds those discs (trees.py takes it out of the background).
# lamps.py then replaces these steady lamps altogether, and sets the flickering ones' brightness.
FLOODLIGHT = (0.9443, 0.8994)

rows = []
for l in meta['lights']:
    if np.hypot((l['u'] - FLOODLIGHT[0]) * W / H, l['v'] - FLOODLIGHT[1]) < 0.02: continue
    d = disc(l['u'], l['v'])
    if d is None or float(d @ LUM) < 0.012: continue
    c = d / float(d.max())
    inten = float(d.max()) * ratio / 0.72                  # bokehFragment: core = 0.72 × intensity × colour
    rows.append((l['u'], l['v'], inten, *c))
rows.sort(key=lambda r: (r[1], r[0]))
disc = meta['disc_radius_px'] / H

# Flickering lamps (green in the heatmaps), one painted patch at a time. The discs found on a
# patch's lamps become those lamps: their total brightness, as the reference shows it, is shared
# among the lamps in proportion to their pixels in the sharp photo (so nothing shows twice, and a
# cluster stays as bright as it was). A patch without a disc gets brightness from its pixels,
# scaled like the discs that have both, but never brighter than most discs. Colour: the lamp's own.
heat = json.load(open(heat_path))
sharp = tifffile.imread(sharp_path)[..., :3].astype(np.float32) @ LUM
def sharp_peak(u, v):
    x, y = int(round(u * W)), int(round(v * H))
    return float(sharp[max(y - 3, 0):y + 4, max(x - 3, 0):x + 4].max())
k = float(np.median([r[2] / max(sharp_peak(r[0], r[1]), 1e-3) for r in rows]))
cap = float(np.percentile([r[2] for r in rows], 90))
reach = 1.3 * meta['disc_radius_px']
taken, flickers = set(), []
groups = {}
for fl in heat['flickers']: groups.setdefault(fl['group'], []).append(fl)
for lamps in groups.values():
    mine = {i for i, r in enumerate(rows) if i not in taken
            and any(np.hypot((r[0] - fl['position'][0]) * W, (r[1] - fl['position'][1]) * H) <= reach for fl in lamps)}
    taken |= mine
    total = sum(rows[i][2] for i in mine)
    peaks = np.array([max(fl['peak'], 1e-3) for fl in lamps])
    for fl, pk in zip(lamps, peaks):
        inten = total * pk / peaks.sum() if mine else min(k * pk, cap)
        # heatmaps.json, as rebuilt once the painted heatmaps were lost, keeps each lamp's
        # brightness as it was measured then: the patches it was shared by are gone with them
        inten = fl.get('intensity', inten)
        flickers.append((*fl['position'], float(inten), *fl['color']))
rows = [r for i, r in enumerate(rows) if i not in taken]
flickers.sort(key=lambda r: (r[1], r[0]))
print(f"lights: {len(rows)} steady, {len(flickers)} flickering ({len(taken)} of them on a disc)  "
      f"disc radius {disc:.5f} of height  intensity max {max(r[2] for r in rows):.2f}")

with open(swift_out, 'w') as f:
    f.write("""//
//  PlovdivData.swift
//  rain
//
//  Generated from two photographs of Plovdiv at dusk, one sharp and one out of focus:
//  every light below is a bokeh disc found in the out-of-focus one, placed on the sharp one.
//  The flickering lamps, roads and traffic lights come from heatmaps painted over the sharp one.
//  Do not edit by hand.
//

import simd

enum PlovdivData {

    struct Light {
        /// Position as fractions of the photo (x right, y down).
        let position: SIMD2<Float>
        /// Linear brightness of the disc's core (1 = SDR white, before the scene's exposure).
        let intensity: Float
        let color: SIMD3<Float>

        init(_ x: Float, _ y: Float, _ intensity: Float, _ r: Float, _ g: Float, _ b: Float) {
            position = SIMD2(x, y)
            self.intensity = intensity
            color = SIMD3(r, g, b)
        }
    }

""")
    f.write(f"    /// Aspect ratio (width / height) of the background photo.\n")
    f.write(f"    static let photoAspect: Float = {W / H:.5f}\n\n")
    f.write(f"    /// Out-of-focus radius of a light, as a fraction of the photo's height.\n")
    f.write(f"    static let discRadius: Float = {disc:.5f}\n\n")
    f.write("    /// Steady lamps.\n")
    f.write("    static let lights: [Light] = [\n")
    for r in rows:
        f.write("        Light({:.5f}, {:.5f}, {:.3f}, {:.3f}, {:.3f}, {:.3f}),\n".format(*r))
    f.write("    ]\n\n")
    f.write("    /// Lamps that flicker now and then.\n")
    f.write("    static let flickers: [Light] = [\n")
    for r in flickers:
        f.write("        Light({:.5f}, {:.5f}, {:.3f}, {:.3f}, {:.3f}, {:.3f}),\n".format(*r))
    f.write("    ]\n\n")
    f.write("    struct Road {\n")
    f.write("        let highway: Bool\n")
    f.write("        /// Centre line, photo fractions, from the far end (higher in the picture) to the near end.\n")
    f.write("        let points: [SIMD2<Float>]\n")
    f.write("    }\n\n")
    f.write("    static let roads: [Road] = [\n")
    for r in heat['roads']:
        pts = ", ".join("SIMD2({:.5f}, {:.5f})".format(*p) for p in r['points'])
        f.write(f"        Road(highway: {'true' if r['kind'] == 'highway' else 'false'}, points: [{pts}]),\n")
    f.write("    ]\n\n")
    f.write("    /// Traffic light heads, photo fractions.\n")
    f.write("    static let trafficLights: [SIMD2<Float>] = [\n")
    for g in heat['signals']:
        f.write("        SIMD2({:.5f}, {:.5f}),\n".format(*g['position']))
    f.write("    ]\n}\n")

# background: area-resample to <width>, RGBA half floats
h = round(width * H / W)
chans = [np.asarray(Image.fromarray(bg[..., c]).resize((width, h), Image.BOX), np.float32) for c in range(3)]
rgba = np.stack(chans + [np.ones_like(chans[0])], -1).astype(np.float16)
# drop the 3 lowest mantissa bits (noise, and incompressible): steps of 1/128, invisible in a lens blur
bits = rgba.view(np.uint16)
rgba = (((bits.astype(np.uint32) + 4) & 0xFFF8).astype(np.uint16)).view(np.float16)
with open(raw_out, 'wb') as f:
    f.write(b"RGBH" + struct.pack("<II", width, h))
    f.write(rgba.tobytes())
print(f"background {width}x{h}, {rgba.nbytes / 1e6:.1f} MB raw, max {float(rgba[..., :3].max()):.3f}")
