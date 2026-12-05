# scan.py <out.npy>  (mono 11025 Hz s16 on stdin)
# per-second features from mono 11025 Hz s16 on stdin: rms, and energies in 3 bands; plus the
# loudest 10 ms within the second (transients: thunder, cars, voices, drips on a mic)
import sys, numpy as np
SR = 11025
out = []
while True:
    b = sys.stdin.buffer.read(SR * 2)
    if len(b) < SR * 2: break
    x = np.frombuffer(b, np.int16).astype(np.float32) / 32768
    rms = float(np.sqrt(np.mean(x * x)) + 1e-9)
    peak10 = float(np.sqrt((x[:SR // 100 * 100].reshape(-1, SR // 100) ** 2).mean(1)).max())
    f = np.abs(np.fft.rfft(x * np.hanning(len(x)))) ** 2
    fr = np.fft.rfftfreq(len(x), 1 / SR)
    bands = [float(f[(fr >= a) & (fr < b)].sum()) for a, b in ((20, 300), (300, 2000), (2000, 5500))]
    out.append([rms, peak10] + bands)
np.save(sys.argv[1], np.array(out, np.float32))
print(len(out), "seconds")
