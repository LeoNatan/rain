# Plovdiv scene

Dusk over Plovdiv from a wooded hillside. It is the one scene built from a photograph rather than
generated: the city is a real view, its lamps are bokeh discs where an out-of-focus shot of the
same view shows them, and heatmaps painted over the photo say what moves: lamps that flicker,
streets with a car now and then, a highway with heavy traffic, traffic lights, and police.

This folder holds the generator that turns the photographs and heatmaps into the scene's data.
The runtime side is `rain/PhotoCityWorld.swift` (shared with the San Francisco scenes since; their
generator, `tools/photocity`, grew out of this one).

## Inputs

All four images share one framing, taken from the same spot:

| File | What it is |
| --- | --- |
| `bg.jxl` | **Background**: the sharp photo, 9092 × 6061, HDR (Rec. 2100 PQ) |
| `reference.jxl` | **Reference**: the same view thrown out of focus. It shows where the lamps are and what their bokeh discs look like |
| `lights1.jxl` | **Heatmap**: the background's framing, transparent except for paint. Green on lamps that flicker now and then, yellow along streets with occasional traffic, red along the highway with heavy traffic |
| `lights2.jxl` | **Heatmap**: blue on the traffic lights |

Any heatmap may hold any colour; the generator reads them all and merges them.

## Outputs

Both go into `rain/`:

- **`PlovdivData.swift`**:
  - `lights`: the steady lamps (325)
  - `flickers`: the flickering lamps (40)
  - `roads`: 25 streets and 1 highway, as centre lines
  - `trafficLights`: 2 heads
  - `photoAspect` and `discRadius`

  Positions are fractions of the photo (x right, y down). Intensities are linear, where 1 is SDR
  white.
- **`Plovdiv.bgh`**: the background with its lamp cores taken out and lens-blurred, 1920 × 1280.
  It is linear RGBA half floats behind a 12-byte header (`"RGBH"`, width, height, little endian),
  and the body is LZFSE-compressed. The 7.4 MB file is loaded straight into an `rgba16Float`
  texture.

## The pipeline

### 1. Decoding: `convert.swift`

Core Image decodes each JXL with `.expandToHDR`, so highlights above SDR white keep their values.
It scales the image to 3200 px wide with Lanczos and writes an extended-linear sRGB float TIFF.
Everything after this step works in linear light at 3200 × 2133.

`sips` is not used: it ignores the BT.2020 primaries and the result comes out washed out.

### 2. Lamps and background: `analyze.py`

**Registration.** The reference was taken out of focus, so it is very slightly zoomed and shifted
against the background. The registration compares log luminance at quarter resolution, with the
background Gaussian-blurred (σ 6) to look like the reference. It searches scale 0.985–1.015 and
shift ±10 px for the best normalized cross-correlation, then refines around the best match. The
result is scale 0.9955 and shift (−5, 5) px at 3200 px; every reference position is mapped onto
the background with it.

**Finding the discs.** A 45 × 45 grey opening (smoothed, σ 6) removes the discs from the
reference and leaves the sky and buildings behind them. Subtracting that gives a residual that
holds only the lights. Peaks of the residual (local maxima over 17 px, above 0.035) are disc
centres. Three filters drop what isn't a lamp:

- sky-blue residue along the sharp branches against the sky (red < 0.45 × blue)
- anything too faint (luminance < 0.03)
- anything in the top 38 % of the frame, which is only sky and branches

**Disc size.** The disc radius is the median half-maximum radius of bright, isolated discs: 14 px
at 3200, which is 0.00656 of the photo's height. Every light is drawn at that radius.

**Background.** The background has to show the city without its lamps, since the lamps come back
as discs:

1. Lamp cores are found with a 13 × 13 top-hat: brighter than the opening by more than 0.08, and
   brighter than 0.25.
2. They are dilated by 2 px and filled in from their surroundings (normalized convolution, σ 5),
   so no holes are left.
3. The result is clamped at 1.2 and blurred with an anti-aliased disc kernel of the reference's
   disc radius: a lens blur, not a Gaussian one.

The script also writes `overlay.png` (the detected discs on the reference) and
`bg_blurred_preview.png`.

### 3. Reading the heatmaps: `heatmaps.py`

**Colour classes.** Each pixel is un-premultiplied and normalized to its brightest channel. Pixels
with alpha > 0.35 are sorted into classes, where "high" means > 0.7 and "low" means < 0.3:

| Colour | High | Low | Means |
| --- | --- | --- | --- |
| green | G | R, B | flickering lamps |
| yellow | R, G | B | streets |
| red | R | G, B | highway |
| blue | B | R, G | traffic lights |

**Roads (yellow, red).** Each connected stroke of at least 40 px becomes a road:

- An elongated stroke (long axis more than 1.8× the short one) is skeletonized, and its centre
  line is the skeleton's longest path, found with two breadth-first searches. That path is
  simplified with Ramer–Douglas–Peucker (2.5 px).
- A round dab becomes a short straight stretch along its long axis, ±1.6 standard deviations
  from its centre.
- Each road is oriented far end first. The far end is the one higher in the picture, which is
  what "incoming" and "outgoing" are measured from at runtime.

**Flickering lamps (green).** In each painted patch (grown by 4 px):

- Candidates are local maxima of the sharp photo's luminance over 9 px. A candidate is kept when
  it is brighter than both 0.25 and 1.8× the median of the 25 × 25 px around it, and is not
  sky-coloured (red < 0.5 × blue counts as sky).
- At most 6 lamps per patch are kept, the brightest first, at least 8 px apart.
- A lamp's colour is its own 3 × 3 pixels, normalized to the brightest channel, so it is never
  the sky's.
- A patch with no lamp under the paint takes the brightest non-sky pixel within 20 px of its
  centre.

**Traffic lights (blue).** Each blue dab of at least 3 px is one signal head, at its centroid.

The script writes `heatmaps.json`, plus `heatmaps.png`: the roads (far end circled), the
flickering lamps and the signals, drawn on the background for checking.

### 4. Measuring and writing: `export.py`

**Exposure match.** The reference was exposed a little darker than the background. The ratio
between them is the median over a patch of open sky, and every disc is brought to the
background's scale with it.

**Light intensity and colour.** A light must look, when drawn on the blurred background, like the
reference does at that spot. So each light is the reference's disc core (radius 6 px) minus the
blurred background under it:

- **Colour:** that difference, normalized to its brightest channel. Colour sampled from the sky
  or the sharp photo came out wrong; this doesn't.
- **Intensity:** its peak ÷ 0.72, since the bokeh shader's core is 0.72 × intensity × colour.
- Discs fainter than 0.02 are dropped.

**Flickering lamps.** The discs within 1.3 disc radii of a patch's lamps become those lamps, so
nothing is drawn twice. Their total brightness is shared among the patch's lamps in proportion to
each lamp's peak in the sharp photo, so a cluster stays as bright as the reference shows it.

A patch with no disc on it gets its brightness from its pixels instead, scaled the way the lights
with both a disc and a pixel peak are (the median ratio). It is capped at the 90th percentile of
all discs, so no stray pixel becomes the brightest lamp in town.

**Background file.** The blurred background is area-resampled to 1920 px wide and stored as half
floats. The 3 lowest mantissa bits are rounded away: they are noise, nearly incompressible, and
steps of 1/128 are invisible in a lens blur. `pack.swift` then LZFSE-compresses everything after
the header.

## At runtime: `PhotoCityWorld.swift`

### Placement and look

- **Framing.** The photo covers the screen, cropped to fit, and is zoomed like the other scenes'
  far-street layer (`RainRenderer.photoLayerZoom`).
- **Parallax lock.** The renderer moves the light layer by exactly the photo layer's parallax, so
  every disc stays on its own building.
- **Static camera.** The camera never drifts in this scene, whatever **Still camera** says.
- **Exposure.** The photo and every light are multiplied by `exposure` (0.85).
- **HDR.** The layer is `rgba16Float` in extended-linear sRGB with EDR on. The display's current
  headroom is read every frame. The composite keeps the usual filmic tone curve up to paper
  white, then adds a hue-preserving shoulder up to the headroom. On an HDR display, lamps,
  headlights and police strobes therefore shine above the scene's white. On an SDR display the
  scene looks as it always did.

### Flickering lamps

Each lamp shines steadily for 8–70 s (2–60 s for the first wait), then has a bad-contact burst
of 0.25–1.6 s. During a burst it drops to 0–30 % and catches again, holding each level for
0.03–0.14 s. Every lamp runs on its own timer.

### Roads and perspective

Everything on the ground is scaled by its depth: `s = max((y − 0.43) / 0.35, 0.08)`, where y is
the height in the photo and 0.43 is where the ground meets the far haze. Each road takes `s` at
its mean height, and sets its traffic from it (in photo heights):

| | Highway | Street |
| --- | --- | --- |
| Cruise speed | 0.020 · s per second | 0.011 · s per second |
| Lane offset from the centre line | 0.0035 · s | 0.0025 · s |
| Gap, bumper to bumper | 0.016 · s | 0.016 · s |

Each car cruises at its road's speed × 0.85–1.15.

**Driving side.** Traffic keeps to the right. Looking along a road away from the camera, incoming
cars (coming towards us: headlights) drive on its left, and outgoing cars (going away: tail
lights) on its right.

### Traffic lights

Each signal head belongs to the nearest road within 0.03 photo heights. A road's heads mark a
crossing, and its stop lines sit just before the first head each direction meets (0.6 gap
before it).

The cycle is red (22 s) → red and amber (2 s) → green (16 s) → amber (3 s) → red, 43 s in all.
It starts at a random point of the cycle. The heads are drawn red on top, amber, then green, with
intensity 1.7 · s.

### Spawning

Cars enter at both ends of every road: incoming at the far end, outgoing at the near end. After
each car the next one waits:

| | Highway | Street |
| --- | --- | --- |
| Normally | 0.8–3 s | 25–110 s |
| **Increased traffic** | 0.4–1.2 s | 4–15 s |

If a car is still within 1.5 gaps of the entry, the new one tries again 0.5 s later.

### Driving

Every frame, each car works out its **room**, the free distance ahead. It is the smaller of:

- the distance to the car ahead in its lane, minus the gap;
- the distance to its stop line, when it must stop. It must stop at red and at red and amber. At
  amber it stops only if its braking distance (v² / 2·decel) is within the line plus 0.2 gap, so
  a car too close to stop goes through.

Then:

- **Speed limit:** `limit = min(cruise, √(2 · decel · room))`, with decel = cruise / 2.5 per second
  and accel = cruise / 4 per second. A car accelerates towards the limit and drops to it at once
  when it falls. The result is smooth braking that ends exactly at the line or behind the car
  ahead.
- **Never past the line.** A car moves by `min(speed · dt, room)`, so it can't creep over the line
  or into the car ahead. When the room is gone, it stands still.
- **Brake lights.** A car is braking when it slows down or is nearly stopped. Its tail lights
  then rise from 0.4 to 0.9 of full, easing in and out over about an eighth of a second.

### Drawing the cars

Each car is a single disc, 0.9 of the lamp radius: headlights (1, 0.86, 0.66) or tail lights
(1, 0.04, 0.02). Its brightness is `2.4 · max(s, 0.25)^1.2 · power`, where power is 0.8–1.2 per
car, so nearer cars are brighter. Cars fade in and out over one gap at the ends of the road,
where the road goes behind something.

### Police

Police cars are ordinary cars and obey the same rules, including red lights. A police car:

- cruises at 1.15–1.3 × its road's speed;
- has a light bar of two blue strobes on the roof, beside each other;
- runs on its own timer, independent of the normal traffic.

**How often:**

| | Highway | City |
| --- | --- | --- |
| Normally | every 45–150 s | every 120–360 s |
| **Increased patrol** | every 8–25 s | every 15–40 s |

- **First appearance:** the first highway police car comes 10–120 s after start, the first city
  one 30–300 s after.
- **Street choice:** in the city, the street is picked at random, weighted by length, so long
  streets see more patrols.
- **Direction:** incoming or outgoing at even odds.
- **Blocked entry:** if the entry is blocked, it tries again in 1 s.

**Strobes.** The light bar runs a 0.8 s pattern. One side gives a double flash (0.07 s on, 0.06 s
off, 0.07 s on), then the other side does the same 0.4 s later. Each police car has its own
offset in that pattern, so two cars never flash in step. The strobes are pure blue
(0, 0.045, 1): even a little green or red turns a blue this bright cyan or white once the tone
curve clips it. They are drawn at 7× the brightness of a headlight at that spot (at least 4.2), so they
outshine everything around them, and on an HDR display they go well above white. At the ends of
the road they fade out with the car, like its headlights.

### Test toggles

**Increased traffic** and **Increased patrol** in Options are for testing and are available only
when Plovdiv is selected. They shorten the waits shown above. Switching one on also cuts any long
wait already running down to a few seconds, so the effect shows at once.

### Start-up

Before the first frame, the world runs 60 s of traffic in 0.1 s steps, so the roads are already
busy when the screen saver appears. Each run starts from its own random seed, which gives
different cars, signal phase and flicker timing every time.

## Run

Needs Xcode's `swiftc` and [`uv`](https://docs.astral.sh/uv/) (for numpy, scipy, scikit-image,
tifffile, Pillow).

```bash
W=$(mktemp -d); T=tools/plovdiv
py() { uv run --no-project --with numpy --with scipy --with scikit-image --with tifffile --with imagecodecs --with pillow python -I "$@"; }
swiftc -O $T/convert.swift -o $W/convert && swiftc -O $T/pack.swift -o $W/pack
$W/convert bg.jxl $W/bg_lin.tiff 3200 linear
$W/convert reference.jxl $W/ref_lin.tiff 3200 linear
$W/convert lights1.jxl $W/lights1_lin.tiff 3200 linear
$W/convert lights2.jxl $W/lights2_lin.tiff 3200 linear
py $T/analyze.py $W/bg_lin.tiff $W/ref_lin.tiff $W/out
py $T/heatmaps.py $W/bg_lin.tiff $W/lights1_lin.tiff $W/lights2_lin.tiff $W/out/heatmaps.json $W/out/heatmaps.png
py $T/export.py $W/out $W/ref_lin.tiff $W/bg_lin.tiff $W/out/heatmaps.json rain/PlovdivData.swift $W/plovdiv.raw 1920
$W/pack $W/plovdiv.raw rain/Plovdiv.bgh
```

`py` is a shell function rather than a variable because zsh doesn't word-split variables.

Core Image decodes the JXLs on the GPU, which is not bit-exact from run to run. A rebuilt
`Plovdiv.bgh` can therefore differ from the committed one in its last bits, by about 0.1 % at
most, which is invisible. `PlovdivData.swift` comes out the same.
