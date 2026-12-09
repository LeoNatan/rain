# Photo scenes: generator (San Francisco, Golden Gate)

Builds a photo scene's data from a photograph, an optional out-of-focus reference of the same view,
and heatmaps painted over the photo. It grew out of `tools/plovdiv`, which still builds Plovdiv's
data. Plovdiv's runtime is shared with these scenes in `rain/PhotoCityWorld.swift`.

| Scene | Photograph | Reference | Heatmaps |
| --- | --- | --- | --- |
| San Francisco (`sanfrancisco.json`) | `sanfrancisco/bg.jxl`: HDR (BT.2100 PQ), 4653 × 3082, perspective corrected (horizon level), exposed darker than the first one | `sanfrancisco/reference.jxl`: HDR (BT.2100 PQ), 4490 × 2974, the same out-of-focus shot as before | `sanfrancisco/heat/`, rebased (`rebase.py`): the painted `lights1.jxl`, `lights2.jxl` are lost |
| Golden Gate (`goldengate.json`) | `goldengate/bg.heic`: SDR, 4928 × 3264, exposed darker than the first one | none | `goldengate/heat/`, rebased (`rebase.py`): the painted `lights1.jxl`, `lights2.jxl` are lost |

Outputs, in `rain/`: `SanFranciscoData.swift` / `GoldenGateData.swift` (lamps, flickering lamps,
roads, stops), and `SanFrancisco.bgh` / `GoldenGate.bgh` (the lens-blurred background, linear
half floats, LZFSE, the same format as `Plovdiv.bgh`).

## Rebase: `rebase.py <old Data.swift> <new bg.tiff> <out_dir> [<config.json>]`

San Francisco's photo was replaced by another of the same view: a shorter, darker exposure (no
light trails: one car caught on the hairpin), its perspective corrected so the horizon is level,
cropped. The heatmaps painted over the first photo are gone, so what the old scene's data kept of
them is moved onto the new photo:

1. **Registration.** The old scene's lamps are matched to the new photo's point lights (13 × 13
   top-hat peaks, the 4000 brightest): first a scale and a shift (both drawn as blobs at a quarter
   of the size, every scale from 1.0 to 1.25, the shift from an FFT cross-correlation), then a
   perspective transform (homography), refined on nearest neighbours closer and closer (RANSAC,
   3 px), and fitted at last by least squares on the 349 pairs within 1.5 px. Not every old lamp
   is a point of the new photo (many were discs found in the reference, or merged lamps): a third
   of them land within 2 px, and those that pair up leave no drift anywhere in the frame (mean
   residual under 0.2 px on either side). It comes out at a 1.12 magnification and a 1.5°
   rotation: the straightened horizon.
2. **The data, moved:** road centre lines (a near road's width scaled with the photo around it),
   the flickering lamps (those closer than 30 px make one group, as a painted patch did: 37 lamps
   in 15 groups), the 10 traffic lights. With the config, its landmark boxes are printed, moved.
3. **Written** as `heatmaps.py` writes them, so `scene.py` reads them as it always did:
   `heatmaps.json`, `near_roads.png` (near roads at their width, grown by 6 px) and `roads.png`
   (every road, a 12 px brush line, grown by 10 px). Check image: `rebase.png`.

The result is in `sanfrancisco/heat/`, and it is San Francisco's heatmaps from now on: the old data
it was taken from has been replaced.

Golden Gate's photo was replaced the same way, by a darker exposure of the same frame: it registers
at a 4 px shift with no scale or rotation (500 pairs, 77 % of the old lamps within 2 px), and
moves 16 roads, 18 flickering lamps in 5 groups and 8 stops. The result is in `goldengate/heat/`.

## Heatmaps: `heatmaps.py`

The heatmaps use the photo's framing and are transparent except for paint. Colours are classified
as painted, in gamma-encoded Display P3, normalized to their brightest channel. Classifying in
linear light doesn't work: an orange's green all but vanishes there (P3 (0.71, 0.17, 0) is linear
(0.46, 0.025, 0)).

| Paint | P3 test | Means |
| --- | --- | --- |
| green | G > 0.7, R and B < 0.3 | lamps that flicker now and then |
| yellow | R and G > 0.7, B < 0.3 | streets: occasional traffic |
| orange | R > 0.7, 0.12 < G < 0.65, B < 0.3 | medium traffic |
| red | R > 0.7, G < 0.1, B < 0.3 | highways: heavy traffic |
| blue | B > 0.7, R and G < 0.3 | traffic lights: each dab is a stop with its own signal |

Where two road colours meet, the soft brush blends them. Pixels within 4 px of both colours are
dropped, so the blend doesn't read as a third colour.

**Roads.** Each stroke becomes one or more centre lines:

- The stroke's skeleton becomes a graph of ends and forks, edges between them.
- Spurs shorter than the stroke's width are pruned.
- At every fork, the two arms that continue most nearly straight (more than 120° apart) stay one
  road; every other arm becomes a road of its own. So a T-shaped stroke gives a through road plus
  a branch.
- The lines are simplified (Ramer–Douglas–Peucker, 2.5 px) and smoothed (two rounds of Chaikin
  corner cutting), so a hairpin stays a curve and cars follow it.
- Each road runs far end (higher in the picture) first.
- A round dab becomes a short stretch along its long axis.
- Anything in the top 30 % of the frame is ignored.

**Near roads.** A stroke wider than 2 % of the photo's height that reaches the bottom 15 % is a
road painted edge to edge, close to the camera (the hairpin below Twin Peaks, the steep streets
in Golden Gate). Its width is kept, and its lanes sit 20 % of that width from the centre line.

**Flickering lamps and stops** work as in `tools/plovdiv`. Every blue dab is its own stop.

Outputs: `heatmaps.json`, `heatmaps.png` (for checking), plus two masks for trail clearing:
`near_roads.png` and `roads.png` (every road stroke, grown by 10 px).

## Scene: `scene.py <config.json>`

### 1. Long-exposure light trails

Both photos were long exposures, so the roads carry streaks of passing cars (San Francisco's new
photo has one car, on the hairpin, which goes the same way). The animated cars
replace them, so they come out of the photo.

- **Near roads:** everything on the road that burns well above its asphalt is trail. The
  threshold is 5× the road's darkest tenth, or `trail_level` (0.06; 0.012 for the darker San Francisco),
  whichever is higher. A trail pixel takes the median of the road's untouched pixels within
  about 100 px, so the road stays lit by its street lamps as it was.
- **Other roads:** only streaks go. A streak is a bright line (above 6× the local road surface,
  and above 0.08) that fits a 25 px line in one of 12 directions and is narrower than a 15 px
  disc. Round lamps and lit walls stay. A streak takes the road surface around it (a low
  percentile of the road's own pixels).

Check image: `work/cleared.png`, plus `work/trails.png` (what was taken out).

### 2. Lamps

Every point light in the sharp photo is found with a 13 × 13 top-hat. Its light is summed over a
radius-4 window: the flux that an out-of-focus lens spreads over a disc.

- **Colour:** from the pixels that did not clip. A clipped core is white whatever the lamp's
  colour.
- **SDR photo (Golden Gate):** the cores clip, so their brightness is rebuilt.
  - A lamp's image falls off like a Gaussian (σ ≈ 1.2 px), so a clipped core of A pixels means a
    peak of exp(A / πσ²) times the clip level.
  - Half the missing light is added back (the camera's shoulder already holds some), at most 4×.
  - That's what puts these lamps above SDR white on an HDR display.

**With a reference (San Francisco):**

- **Exposure:** the new photo is exposed darker than the first (its city's median is under a
  third of the old one's), on purpose: it is used as it is, and the lamps, measured against it,
  come out as dark as it is.
- **Disc:** first, in the reference alone. Isolated discs (nothing within 110 px) are fitted with
  a flat disc and a logistic edge over the residual of a 121 px grey opening; the clean ones (edge
  narrower than 2 px) give the radius: 31.2 px at 3200 (edge 1.3 px), 0.0147 of the height. The
  first version took the half-maximum radius over a 45 px opening, narrower than the disc, which
  ate the discs' edges: 20 px, 0.00947. The discs were a third too small.
- **Registration:** a scale and a shift first (every scale from 0.90 to 1.10 at 1/8 size, the
  shift from an FFT cross-correlation, refined at 1/4 and 1/2), then a perspective transform
  (homography, ECC on log luminance over the city at 1/4 size) against the sharp photo blurred by
  the reference's own disc, so both show the same discs. Here it comes out at a scale of 1.012 and
  a 0.17° rotation, ECC 0.93; the isolated discs' centres land a median 3.0 px from a sharp lamp.
  Check images: `work/registration.png` (a checkerboard of the two) and `work/registration.json`.
- **Lamps:** the reference's light, taken apart into its discs, as Plovdiv's `lamps.py`:
  - the light the reference has over the lamp-free, lens-blurred background (every point light of
    the sharp photo out of it), on the photo's pixels, at its exposure (the open sky's median
    ratio);
  - less the haze: wider than a disc (grey opening 3 disc radii, smoothed over 3.6);
  - deconvolved (Richardson–Lucy, 80 rounds) with the measured disc: one point for a lone lamp,
    several for a cluster, a scatter of faint ones over the far city;
  - cut into lamps: a watershed around each peak, 0.35 disc radii apart at least. A lamp's light
    is the sum in its basin, made the scene's intensity through the scene's own disc; its colour
    is the reference's under it.
  - Left alone: the top 30 % (sky), the near roads (a car was caught on the hairpin in the
    reference too), the landmark boxes, sky-blue light (most of it sky: the reference was taken
    at a brighter dusk), and lamps fainter than the city's background (its median: 0.0039 here;
    for Plovdiv the same rule gives its 0.03).
  - 504 lamps. The landmarks' intensity scale is measured against them: each lamp's light against
    the summed flux of the sharp lamps under it, median 0.79 × flux / disc area.

**Without a reference (Golden Gate):**

- Lamps closer than 0.6 disc radii merge into one disc, as the lens would show them.
- Intensity = `intensity_scale` × flux / disc area. The scale, 9.99, was measured on San
  Francisco. The measurement is loose: the two photos agree only weakly lamp by lamp (log
  correlation ~0.2, since they were taken at different moments), and reruns gave 10–13.
- The disc radius is San Francisco's first one, 0.00947 (same camera, same spot). It is the
  half-maximum radius that undersized San Francisco's discs, kept: Golden Gate has no reference to
  measure its own, and at San Francisco's 0.0147 its lamps merge into blobs and the bridge into 9
  discs.
- **Exposure:** the new photo is exposed darker than the first (its background a third as
  bright), used as it is. Fewer lamp cores clip in it, so the lamps measure nearly as bright as
  before (their total 14 % less) against a darker city.

**Landmarks** (config `landmarks`): inside the box, lamps give way to the lit structure itself.
The sharp photo's top-hat is sampled on a grid of 0.55 disc radii. Cells with at least a tenth of
the brightest cell's light become discs, with their colour saturated (`saturate`, an exponent) and
their light multiplied by `boost`.

- **City Hall** (pride lighting: a rainbow band under a blue dome): 6 discs, ×5.5, saturation 2.5.
  Its discs overlap heavily, so they need more saturation than they would alone.
- **Bay Bridge** (the western span's white towers and cables, behind downtown): 26 discs, ×1.6,
  saturation 1.
- **Golden Gate Bridge** (deck lamps and the floodlit towers): 28 discs, ×1.6, saturation 1.2.

**Light budget and background:**

- **San Francisco** draws its 504 lamps and 32 landmark discs. (Its first version drew 1,400: the
  reference's discs, then the sharp photo's brightest lamps to fill a budget.)
- **Golden Gate** draws its 700 brightest lamps.
- **Background:** loses the cores of every drawn lamp and of every other bright lamp (0.08 over
  its surroundings and 0.25 overall, as for Plovdiv), so the blur bakes no discs of its own into
  it. Only faint lamps stay, as glow. Landmark boxes keep their pixels. With a reference, every
  point light of the sharp photo goes: the reference's light is the lamps.
- **Per frame:** San Francisco draws about 650 lights with traffic, Golden Gate about 760; the
  renderer and scene emitter allow 2,048. San Francisco's discs are bigger now (a ~60 × 60 px
  quad on a 1800 px tall screen), but there are far fewer of them.

**Flickering lamps:** the drawn lamps within 1.3 disc radii of a green patch flicker (0.8 with a
reference: its lamps are dense). A patch with none gets its own lamp, from the sharp photo.

Check image: `work/lights.png`.

### 3. Background

The photo, with trails and drawn lamp cores removed, is clamped at 1.2 and lens-blurred with a
disc of the disc radius. It's then resampled to 1920 px and stored as half floats with the 3 low
mantissa bits dropped, as for Plovdiv.

## At runtime: `rain/PhotoCityWorld.swift`

As for Plovdiv (see `tools/plovdiv/README.md`), with these additions:

- **Per-scene settings** (`PhotoCity`): exposure (0.85 San Francisco, 0.8 Golden Gate), a lamp
  level on top of it for the photo's own lamps (1 everywhere; it was 0.75 in San Francisco while
  it drew 1,400 lamps), and
  horizon and depth span (0.50 and 0.55, span 0.35) for the perspective scale
  `s = max((y − horizon) / span, 0.08)`.
- **Medium roads:** cruise at 0.015 · s per second with lanes 0.003 · s apart. A new car comes
  every 8–30 s, or 2–6 s with **Increased traffic**.
- **Near roads:** lanes from their painted width, and 1.5× the speed and gap that their height in
  the picture gives (flat ground under the horizon understates how near they are). The Twin
  Peaks hairpin takes about 40 s to drive.
- **Stops:** each one stands at the nearest road within 0.05 photo heights and runs its own clock,
  starting at a random point of its city's 43 s cycle:
  - American (both SF scenes): red 24 s, green 16 s, yellow 3 s. No red-and-yellow stage before
    green.
  - European (Plovdiv): red 22 s, red and amber 2 s, green 16 s, amber 3 s.

  Cars stop at every red (or red and amber) line ahead of them, and at amber/yellow when they
  still can.
- **Plovdiv's two heads are one stop, sharing one signal.**
- **Green wave:**
  - **Stretches:** two stops are on the same stretch when the straight way between them runs
    along painted road, all but 3 of 17 sample points within 0.02 of a road (gaps between
    strokes are allowed).
  - **Order:** each stretch is ordered along its longer extent, and its wave runs one way,
    picked at random.
  - **Following:** each stop follows the one before it by the drive between them, at the
    slowest cruise speed along the way.
  - **Adjusting:** while a following stop shows red, its clock runs slower or faster by up to 35 %
    (error ÷ 6 s), so it converges on its target lag. Only red is stretched or cut. Green and
    amber always run their full time, and the phases never change order.
  - **Convergence:** from random starts, every wave is in step within 5 minutes.
- **Police:**
  - Plovdiv keeps its all-blue bar.
  - San Francisco's bar has red on the car's left and blue on its right, each a double flash in
    turn, plus a white flash from the middle of the bar between them (0.05 s, twice per 0.8 s).
  - San Francisco's strobes are 1.3× as bright as the others' (`strobeLevel`): its photo is darker,
    and they stand out more against it.
  - The bar lies across the car, with its depth foreshortened by half.
  - City patrols pick streets and medium roads, weighted by length.
  - Both SF scenes have `patrol` 1.6: every wait for the next police car is divided by it. A
    police car comes about every 46 s there (69 s in Plovdiv). In San Francisco each one spends
    about a minute on Market Street, so one is in view 86 % of the time.

## Checked headless

30 simulated minutes per scene:

- the signals never ran out of order;
- no car crossed a stop line on red or red and amber (about 3100 crossings in San Francisco,
  1300 in Golden Gate);
- every green wave converged within 5 minutes;
- at most 1,500 lights in a frame (San Francisco, as it was then).

## Run

```bash
W=$(mktemp -d); T=$PWD/tools/photocity; P=$PWD/tools/plovdiv
py() { uv run --no-project --with numpy --with scipy --with scikit-image --with tifffile --with imagecodecs --with pillow --with opencv-python-headless python -I "$@"; }
swiftc -O $P/convert.swift -o $W/convert && swiftc -O $P/pack.swift -o $W/pack
mkdir -p $W/sf1 $W/sf2
for f in bg reference; do $W/convert $T/sanfrancisco/$f.jxl $W/sf1/$f.tiff 3200 linear; done
cp -R $T/sanfrancisco/heat $W/sf1/heat
$W/convert $T/goldengate/bg.heic $W/sf2/bg.tiff 3200 linear
cp -R $T/goldengate/heat $W/sf2/heat
(cd $W && py $T/scene.py $T/sanfrancisco.json && py $T/scene.py $T/goldengate.json)
cp $W/sf1/SanFranciscoData.swift $W/sf2/GoldenGateData.swift rain/
$W/pack $W/sf1/sf1.raw rain/SanFrancisco.bgh && $W/pack $W/sf2/sf2.raw rain/GoldenGate.bgh
```

The heatmaps were made once, from each scene's old data, with
`py $T/rebase.py <old SanFranciscoData.swift> $W/sf1/bg.tiff $T/sanfrancisco/heat $T/sanfrancisco.json`
and `py $T/rebase.py <old GoldenGateData.swift> $W/sf2/bg.tiff $T/goldengate/heat $T/goldengate.json`.
Before that, they came from `heatmaps.py` and the painted layers:
`py $T/heatmaps.py <bg.tiff> <lights1.tiff> <lights2.tiff> <out_dir>`.

`convert.swift` (Core Image, `.expandToHDR`) reads JXL and HEIC alike. Its GPU decode isn't
bit-exact between runs, so a rebuilt background can differ from the committed one in its last
bits.
