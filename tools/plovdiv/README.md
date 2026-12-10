# Plovdiv scene

Dusk over Plovdiv from a wooded hillside. It is the one scene built from a photograph rather than
generated: the city is a real view, its lamps are bokeh discs where an out-of-focus shot of the
same view shows them, and heatmaps painted over the photo say what moves: lamps that flicker,
streets with a car now and then, a highway with heavy traffic, traffic lights, and police.

This folder holds the generator that turns the photographs and heatmaps into the scene's data.
The runtime side is `rain/PhotoCityWorld.swift` (shared with the San Francisco scenes since; their
generator, `tools/photocity`, grew out of this one).

## Inputs

The images share one framing, taken from the same spot:

| File | What it is |
| --- | --- |
| `bg.jxl` | **Background**: the sharp photo, HDR (Rec. 2100 PQ). Kept in this folder |
| `reference.jxl` | **Reference**: the same view thrown out of focus. It shows where the lamps are and what their bokeh discs look like. Kept in this folder |
| `lights1.jxl` | **Heatmap** (lost): the background's framing, transparent except for paint. Green on lamps that flicker now and then, yellow along streets with occasional traffic, red along the highway with heavy traffic |
| `lights2.jxl` | **Heatmap** (lost): blue on the traffic lights |

Any heatmap may hold any colour; the generator reads them all and merges them. The trees
(`trees.py`) need only the background.

**The heatmaps are lost.** What `heatmaps.py` made of them is kept in this folder instead, as
`heatmaps.json`, rebuilt from `PlovdivData.swift`: the roads, the traffic lights, and the
flickering lamps with their positions, colours and sharp-photo peaks. The patches the lamps were
painted in are gone, and with them how a patch's brightness was shared among its lamps, so each
lamp also carries its brightness as it was measured then (`intensity`), which `export.py` uses as
it is. Run on the old analysis, `export.py` with this file gives back the same `PlovdivData.swift`
(flickering lamps exactly, steady lamps within the decoding noise below).

## Outputs

All three go into `rain/`:

- **`PlovdivData.swift`**:
  - `lights`: the steady lamps (460, taken apart from the reference's light by `lamps.py`)
  - `flickers`: the flickering lamps (40)
  - `roads`: 25 streets and 1 highway, as centre lines
  - `trafficLights`: 2 heads
  - `photoAspect` and `discRadius`

  Positions are fractions of the photo (x right, y down). Intensities are linear, where 1 is SDR
  white.
- **`Plovdiv.bgh`**: the background without its two trees, with its lamp cores taken out and
  lens-blurred, 1920 × 1280. It is linear RGBA half floats behind a 12-byte header (`"RGBH"`,
  width, height, little endian), and the body is LZFSE-compressed. The 6.3 MB file is loaded
  straight into an `rgba16Float` texture.
- **`PlovdivTrees.bgh`**: the two trees, lens-blurred the same way, in the same format with
  premultiplied colour (2.6 MB: it is empty outside the trees).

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
holds only the lights. Peaks of the residual (local maxima over 17 px, above 0.018) are disc
centres. Three filters drop what isn't a lamp:

- sky-blue residue along the sharp branches against the sky (red < 0.45 × blue)
- anything too faint (luminance < 0.012)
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

(With the heatmaps lost, this step no longer runs: see Inputs.) The script writes `heatmaps.json`, plus `heatmaps.png`: the roads (far end circled), the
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
- Discs fainter than 0.012 are dropped.

The thresholds above were halved once (from 0.035, 0.03 and 0.02), which added 72 fainter lamps
the reference shows, mostly along the streets on the hillsides; the lamps found before stayed
where they were.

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

### 5. The trees: `trees.py`

The two bare trees framing the view are torn out of the sharp background, so the scene can sway
them. It works on the sharp photo, where a branch is a crisp line, not on the blurred one.

**The sky behind them.** A polynomial (cubic across, quartic down) is fitted to the sky above
0.405 of the height, refitted four times without the pixels darker than 93 % of the fit: branches
only darken the sky, so they drop out.

**The matte against the sky.** The bark colour is the median of the pixels darker than 12 % of
the sky. A pixel's alpha is how far it sits from the sky towards the bark (the projection of
sky − pixel onto sky − bark). The left tree may be left of 0.3 of the width, the right one
right of 0.6.

**Below the sky line.** The branches carry on over the haze and the city, down to where the
right tree's main limb leaves the frame. The city is full of dark lines too; three things tell a
branch from them:

- it is a dark ridge (Sato filter on log luminance, σ 2–15) at least 60 % darker than the 81 px
  around it; the thickest limbs, wider than that, are simply very dark (luminance < 0.03) and as
  much darker than their surroundings (a dark hill is not);
- it is soft: the trees are close to the lens and out of focus, while the city is sharp (fine
  gradient over coarse gradient, pooled over σ 6);
- it keeps 12 px away from anything lit (luminance > 0.5): the dark rims of windows and lamps
  look like ridges.

A branch is grown from the branches in the sky along the cheapest path through those cues
(geodesic distance at quarter resolution, cost 1 on a branch and up to 31 off it, budget 5000),
so a short weak stretch where a branch crosses something bright does not cut it off. At full
resolution, only what is still connected to the branches in the sky is kept. Below the sky the
left tree may be left of 0.12 of the width and above 0.68 of the height, the right one right of
0.74 and above 0.72. What is left out (the bushes along the bottom, a few twigs) stays in the
background; it is near the anchors, where the sway is small.

**The background without them.** Under the branches in the sky, the sky model plus the sky's own
drift around it (normalized convolution, σ 25); over the city, the surroundings filled in
(σ 6, or σ 30 inside the thickest limbs), from the pixels between the lights only, so no
window spreads into a limb's place. The matte, grown by 2 px, says where.

**The trees.** Photo − (1 − alpha) · tree-free background, so that the two composite back into
the photo exactly: premultiplied colour, with the alpha.

Both then go through what `analyze.py` and `export.py` do to the background: the lamp cores
taken out (of the tree-free photo), the same disc blur, area resampling to 1920 px, the 3 lowest
mantissa bits dropped. Composited, they give the old background back, except on the dense twigs
against the sky: there the old lamp removal mistook the bits of sky between the twigs for lamps
and darkened them. The trees are now as light as the photo has them.

The background's alpha (1 everywhere before, and unused) carries the trees' sharp matte, area
resampled but not blurred, for the lamps behind them (see the runtime section).

### 6. Lamps: `lamps.py`

`analyze.py` finds the lamps one disc at a time, as peaks, and that loses most of the city: where
lamps crowd (a lit facade, a row of street lights, the far suburbs) the reference's discs overlap
into one glowing patch, and the farther the lamps, the dimmer and the more of them there are. Its
steady lamps are replaced here by the reference's light, taken apart into discs:

- **The light.** The reference, lined up and at the photo's exposure, less the tree-free
  background (`trees.py`'s), less the haze: the reference's city is a little brighter all over, a
  light much wider than a disc (grey opening 25 px, smoothed over 31 px), which is not lamps.
- **Behind the trees.** Every lamp is behind them, and the reference shows them as a blurred veil
  over the lamps: the trees' colour and matte, blurred by the reference's disc, are taken back out
  (light = (reference − blurred trees) / (1 − blurred matte), the matte at most 0.7), so a lamp
  behind a branch comes out as bright as one in the open. The scene draws the branches over it.
- **Deconvolved** (Richardson–Lucy, 80 rounds) with the reference's own disc: flat, its edge at
  8.6 px of the 1280 px photo, 11 px wide, as measured on its isolated lamps. The light gathers
  into the lamps that drew it: one point for a lone lamp, several for a cluster, a scatter of
  faint ones over the far city.
- **Cut into lamps**: a watershed around each peak (3 px apart at least). A lamp's light is the
  sum in its basin, made the scene's intensity through the scene's disc (the same light in all);
  its colour is the reference's under it.
- **Left alone**: above 0.40 of the height (sky and haze), lamps fainter than 0.03 and sky-blue light
  (red < 0.45 × blue, as in `analyze.py`).
- **The floodlight** in the bushes at the bottom right, taken out of the background by `trees.py`,
  comes back as the few lamps the reference shows there. The reference clips there (about 17×
  white), so they are as bright as it can tell.
- **The flickering lamps** stay where `heatmaps.json` has them. The lamps found on them (within 0.8
  disc radius), or on a group of them (closer than 2 radii), are taken out, and the group's
  brightness is scaled to their light. A group behind the trees keeps its own.

An earlier version fitted discs of the scene's own shape into the light still missing, one at a
time. The reference's discs are wider and flatter than the scene's, so it left a ring of light
around every lamp and filled it with more discs, crowding every bright lamp: fitting with the
reference's disc avoids that.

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
- **Film colours** (an option, on by default, available in the photo scenes). On, the composite's
  filmic curve (the Narkowicz fit of ACES, per channel, after ×1.1) is applied. It lifts the
  mid-tones and compresses each channel on its own, so a strong blue gives way to its green: the
  dusk sky turns cyan and the colours flatten. Off, the photo keeps its colours as shot: the
  exposure is undone, everything up to 0.9 is left as it is, and above that the brightest channel
  rolls off toward white (0.9 + 0.1·tanh), the others scaled with it, so hues hold. The HDR
  shoulder above white works the same either way. The fogged glass still lifts the darks a
  little. The other scenes always use the film curve: they were made for it.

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
offset in that pattern, so two cars never flash in step. The strobes' blue is (0.06, 0.30, 1),
a blue LED as a camera's sensor sees it (San Francisco's red is (1, 0.10, 0.05)). They are drawn at
21× the brightness of a headlight at that spot (at least 12.6), so every channel clips in the
disc's core: it goes whitish and hides the lights behind it, as an overexposed light does in a
photo, and the colour stays in its rim and glow. Pure primaries at 7× let the lamps' discs show
through the strobe's (with Film colours on, the curve clips each channel on its own, and the
lamps were left the other two). On an HDR display the strobes go well above white. At the ends of
the road they fade out with the car, like its headlights.

### Test toggles

**Increased traffic** and **Increased patrol** in Options are for testing and are available only
when Plovdiv is selected. They shorten the waits shown above. Switching one on also cuts any long
wait already running down to a few seconds, so the effect shows at once.

### Trees: `TreeSway.swift`

The scene shader draws the tree layer over the tree-free photo, displaced; the displacement
comes from a physical model, stepped at 240 Hz:

- **Wind.** A mean speed, plus swells and lulls (Ornstein–Uhlenbeck, 5 s time scale, 30 % of the
  mean) and turbulence (0.7 s, 15 %). It blows from left to right: the right tree gets everything
  2 s after the left one. **Heavy rain** raises the mean by 15 % over about 8 s.
- **Gusts.** Sudden surges on top, arriving at random (a Poisson process): every 30 s on average,
  every 12 s in heavy rain. Each adds 30–60 % to the wind, comes in over 0.25–0.6 s, holds for
  0.4–2.5 s and dies away over 2–5 s. Gusts that overlap add up to at most 70 %. The trees take
  the push and rock back at their own pace.
- **Increased wind** (an option, available when the selected scene has trees): the mean 30 % higher
  on top of the rain's, gusts 30 % stronger (39–78 %) and twice as often (every 15 s, or 6 s in
  heavy rain), overlapping up to 100 %. It eases in and out over about 8 s, like the rain's.
- **Drag.** u·|u|, less the drag of the mean light wind, so in the photo's own wind the trees
  stand as the photo has them. Heavy rain therefore leans them a little and sways them about a
  third harder.
- **Modes.** Each tree is damped oscillators driven by that drag: the whole tree (left 0.45 Hz,
  right 0.38 Hz, damping 6 %: bare wood has little air damping), three limbs (0.9, 1.25,
  1.7 Hz) with turbulence of their own, and two twig modes (3.1 and 4.3 Hz) on fast turbulence.
- **Shape.** Every mode bends about the tree's anchor: the left tree beyond the left edge at
  (−0.02, 0.62), the right one where its main limb leaves the frame at (1, 0.70). The whole tree
  follows a cantilever's static deflection, s²(6 − 4s + s²)/3 with s the distance from the anchor
  over the tree's reach (0.68 and 0.85 photo heights); limbs bend from a quarter of the reach out,
  twigs as s³. The limbs share the crown by direction from the anchor; the twig modes by a fixed
  fine noise, so neighbouring twigs move out of step. Points move sideways about the anchor.

Every light in the scene (lamps, cars, police) is in the city, behind the trees: each bokeh disc
is darkened, pixel by pixel, by the trees' sharp matte (the background's alpha) where they have
swayed to. A branch cuts its own silhouette out of the disc, as the out-of-focus photo shows,
rather than the lens-blurred smudge the scene draws it as, and the cut moves as the branch sways.
About 25 lamps are behind the branches, 9 of them behind solid wood.

In light rain the right tree's crown moves about 4.5 px RMS (of the 1280 px photo), and a gust
pushes it about 25 px; in heavy rain about 6.5 px, and up to about 45 px when a gust lands on a
swell. With **Increased wind**, about 10 px and up to about 70 px in light rain; about 15 px and
up to about 75 px in heavy rain (the trees also lean 7 and 14 px further). The model runs 30 s
before the first frame,
so the trees are already moving when the screen saver appears.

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
$W/convert $T/bg.jxl $W/bg_lin.tiff 3200 linear
$W/convert $T/reference.jxl $W/ref_lin.tiff 3200 linear
py $T/analyze.py $W/bg_lin.tiff $W/ref_lin.tiff $W/out
py $T/export.py $W/out $W/ref_lin.tiff $W/bg_lin.tiff $T/heatmaps.json rain/PlovdivData.swift $W/plovdiv.raw 1920
py $T/trees.py $W/bg_lin.tiff $W/trees
$W/pack $W/trees/background.raw rain/Plovdiv.bgh
$W/pack $W/trees/trees.raw rain/PlovdivTrees.bgh
py $T/lamps.py $W/out $W/ref_lin.tiff $W/trees rain/PlovdivData.swift
```

`trees.py` needs only the background, so the trees can be rebuilt on their own (the first
`convert` and the last three lines). Its `background.raw` replaces `export.py`'s `plovdiv.raw`.

`py` is a shell function rather than a variable because zsh doesn't word-split variables.

Core Image decodes the JXLs on the GPU, which is not bit-exact from run to run. A rebuilt
`Plovdiv.bgh` can therefore differ from the committed one in its last bits, by about 0.1 % at
most, which is invisible. `PlovdivData.swift` comes out the same.
