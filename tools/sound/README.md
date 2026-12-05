# Rain sound: loops

`rain/RainHeavy.m4a` and `rain/RainLight.m4a` are one minute each, cut from long recordings of
heavy rain (10 hours) and light rain (3 hours). `RainSound.swift` plays the one that matches
**Heavy rain**.

1. **Scan** (`scan.py`): the whole recording, decoded to mono 11 kHz, gives per second its level,
   its loudest 10 ms, and its energy in three bands (20–300 Hz, 300–2000 Hz, 2–5.5 kHz).
2. **Pick** (`pick.py`): the 63 s window that changes least in level and spectral shape, sits
   closest to the recording's median level and shape, and has no burst well above the usual
   (thunder, a car, a voice, a big drip on the microphone). It skips the first and last 5 minutes.
   Picked: heavy rain from 5:02:55, light rain from 1:08:59.
3. **Loop** (`loop.py`): the first 60 s, with the 3 s after them crossfaded into its start
   (equal power: rain is noise, so the two overlapping halves are uncorrelated and the level holds),
   so the end runs straight into the beginning.
   - **Level:** heavy rain −23 dBFS RMS, light rain −29 dBFS (the light recording sat 14 dB
     lower).
   - **Peaks:** a soft limiter above −6 dBFS keeps them under −1 dBFS. It touched 0.003 % of
     the light loop's samples (the odd loud drip) and 0.0008 % of the heavy one's.
4. **Encode:** AAC at 160 kbps (`afconvert`), which records the encoder delay, so `AVAudioFile`
   decodes exactly 2,646,000 frames (60.000 s).

Checked after decoding: the sample step across the wrap is ordinary (83rd percentile of all steps
for heavy rain, 15th for light), and so is the loudness change across it.

```bash
S=tools/sound; py() { uv run --no-project --with numpy --with soundfile python -I "$@"; }
for n in heavy light; do ffmpeg -v error -i $n.m4a -ac 1 -ar 11025 -f s16le - | py $S/scan.py $n.npy; py $S/pick.py $n.npy; done
ffmpeg -v error -ss 18175 -t 63.5 -i heavy.m4a -ar 44100 -c:a pcm_f32le heavy_cut.wav
ffmpeg -v error -ss 4139 -t 63.5 -i light.m4a -ar 44100 -c:a pcm_f32le light_cut.wav
py $S/loop.py heavy_cut.wav heavy_loop.wav -23 && py $S/loop.py light_cut.wav light_loop.wav -29
afconvert -f m4af -d aac -b 160000 -s 3 heavy_loop.wav rain/RainHeavy.m4a
afconvert -f m4af -d aac -b 160000 -s 3 light_loop.wav rain/RainLight.m4a
```

## Playback (`rain/RainSound.swift`)

- **One player per process,** whatever the number of displays. It plays while any display
  shows the screen saver and **Sound** is on (the default), never from the thumbnail in
  System Settings. Turning **Sound** off while it plays fades it out.
- **Seamless repeat:** the loop is decoded once and scheduled on an `AVAudioEngine` as a looping
  buffer, which repeats sample-accurately (plain file playback can leave a gap at the repeat).
- **Fades:** in over 2 s and out over 0.8 s. Flipping **Heavy rain** crossfades the two loops
  over 1.5 s on an equal-power curve.
- **Device changes:** a new output device (headphones, AirPlay) restarts the engine on it.
