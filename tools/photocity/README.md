# Photo scenes: generator (San Francisco, Golden Gate)

Builds a photo scene's data from a photograph, an optional out-of-focus reference of the same view,
and heatmaps painted over the photo. It grew out of `tools/plovdiv`, which still builds Plovdiv's
data. Plovdiv's runtime is shared with these scenes in `rain/PhotoCityWorld.swift`.

| Scene | Photograph | Reference | Heatmaps |
| --- | --- | --- | --- |
| San Francisco (`sanfrancisco.json`) | `SF1/bg.jxl`: HDR (P3, PQ), 4928 × 3264 | `SF1/reference.heic`: SDR, zoomed ~4.5 % against the photo | `SF1/lights1.jxl`, `lights2.jxl` |
| Golden Gate (`goldengate.json`) | `SF2/bg.heic`: SDR, 4928 × 3264 | none | `SF2/lights1.jxl`, `lights2.jxl` |

Outputs, in `rain/`: `SanFranciscoData.swift` / `GoldenGateData.swift` (lamps, flickering lamps,
roads, stops), and `SanFrancisco.bgh` / `GoldenGate.bgh` (the lens-blurred background, linear
half floats, LZFSE, the same format as `Plovdiv.bgh`).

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

Both photos are long exposures, so the roads carry streaks of passing cars. The animated cars
replace them, so they come out of the photo.

- **Near roads:** everything on the road that burns well above its asphalt is trail. The
  threshold is 5× the road's darkest tenth, or `trail_level` (0.06; 0.012 for the darker SF1),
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

- **Registration:** the reference is lined up with the photo by scale and shift. Every scale from
  0.90 to 1.10 is tried at 1/8 size, with the shift taken from an FFT cross-correlation, then
  refined at 1/4 and 1/2. Here it comes out at scale 0.955, shift (51, 23) px at 3200 px.
  Check image: `work/registration.png`, a checkerboard of the two.
- **Discs:** found in the reference as for Plovdiv. Each one's intensity is the reference core
  minus the background it will be drawn on.
- **Disc radius:** 20 px at 3200, 0.00947 of the height.
- **Dropped discs:** those on near roads. A passing car was caught on the hairpin in the
  reference.
- **Clipped discs:** the reference is SDR, so about 55 of ~715 discs clip. Those take the sharp
  photo's flux × the median intensity/flux ratio of the unclipped discs, and their colour.

**Without a reference (Golden Gate):**

- Lamps closer than 0.6 disc radii merge into one disc, as the lens would show them.
- Intensity = `intensity_scale` × flux / disc area. The scale, 9.99, was measured on San
  Francisco. The measurement is loose: the two photos agree only weakly lamp by lamp (log
  correlation ~0.2, since they were taken at different moments), and reruns gave 10–13.
- The disc radius is San Francisco's (same camera, same spot).

**Landmarks** (config `landmarks`): inside the box, lamps give way to the lit structure itself.
The sharp photo's top-hat is sampled on a grid of 0.55 disc radii. Cells with at least a tenth of
the brightest cell's light become discs, with their colour saturated (`saturate`, an exponent) and
their light multiplied by `boost`.

- **City Hall** (pride lighting, cyan and magenta here): 11 discs, ×2.5, saturation 1.6.
- **Golden Gate Bridge** (deck lamps and the floodlit towers): 24 discs, ×1.6, saturation 1.2.

**Light budget and background:**

- **San Francisco** draws up to 1,400 lamps: the reference's ~715 discs first, then the sharp
  photo's brightest lamps away from them (lamps within 0.6 disc radii merged, intensity = the
  same flux scale).
- **Golden Gate** draws its 700 brightest lamps.
- **Background:** loses the cores of every drawn lamp and of every other bright lamp (0.08 over
  its surroundings and 0.25 overall, as for Plovdiv), so the blur bakes no discs of its own into
  it. Only faint lamps stay, as glow. Landmark boxes keep their pixels.
- **Per frame:** San Francisco draws about 1,500 lights with traffic, Golden Gate about 760, so
  the renderer and scene emitter allow 2,048 (each disc is a ~40 × 40 px quad on a 1800 px tall
  screen).

**Flickering lamps:** the drawn lamps within 1.3 disc radii of a green patch flicker. A patch with
none gets its own lamp, from the sharp photo.

Check image: `work/lights.png`.

### 3. Background

The photo, with trails and drawn lamp cores removed, is clamped at 1.2 and lens-blurred with a
disc of the disc radius. It's then resampled to 1920 px and stored as half floats with the 3 low
mantissa bits dropped, as for Plovdiv.

## At runtime: `rain/PhotoCityWorld.swift`

As for Plovdiv (see `tools/plovdiv/README.md`), with these additions:

- **Per-scene settings** (`PhotoCity`): exposure (0.85 San Francisco, 0.8 Golden Gate), a lamp
  level on top of it for the photo's own lamps (0.75 in San Francisco, whose 1,400 lamps read too
  bright at full level; 1 elsewhere), and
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
- at most 1,500 lights in a frame (San Francisco).

## Run

```bash
W=$(mktemp -d); T=$PWD/tools/photocity; P=$PWD/tools/plovdiv
py() { uv run --no-project --with numpy --with scipy --with scikit-image --with tifffile --with imagecodecs --with pillow python -I "$@"; }
swiftc -O $P/convert.swift -o $W/convert && swiftc -O $P/pack.swift -o $W/pack
mkdir -p $W/sf1 $W/sf2
for f in bg reference lights1 lights2; do $W/convert SF1/$f.* $W/sf1/$f.tiff 3200 linear; done
for f in bg lights1 lights2; do $W/convert SF2/$f.* $W/sf2/$f.tiff 3200 linear; done
py $T/heatmaps.py $W/sf1/bg.tiff $W/sf1/lights1.tiff $W/sf1/lights2.tiff $W/sf1/heat
py $T/heatmaps.py $W/sf2/bg.tiff $W/sf2/lights1.tiff $W/sf2/lights2.tiff $W/sf2/heat
(cd $W && py $T/scene.py $T/sanfrancisco.json && py $T/scene.py $T/goldengate.json)
cp $W/sf1/SanFranciscoData.swift $W/sf2/GoldenGateData.swift rain/
$W/pack $W/sf1/sf1.raw rain/SanFrancisco.bgh && $W/pack $W/sf2/sf2.raw rain/GoldenGate.bgh
```

`convert.swift` (Core Image, `.expandToHDR`) reads JXL and HEIC alike. Its GPU decode isn't
bit-exact between runs, so a rebuilt background can differ from the committed one in its last
bits.
