# loop.py <in.wav 63 s float> <out.wav> <target rms dBFS>
# A 60 s loop with the last 3 s crossfaded into its start (equal power: rain is noise, its two
# halves uncorrelated), so the end runs straight on into the beginning.
import sys, numpy as np, wave, struct
import soundfile as sf
x, sr = sf.read(sys.argv[1], dtype='float32')
L, X = 60 * sr, 3 * sr
assert len(x) >= L + X, len(x)
loop = x[:L].copy()
t = np.linspace(0, np.pi / 2, X, dtype=np.float32)[:, None]
loop[:X] = x[:X] * np.sin(t) + x[L:L + X] * np.cos(t)
rms = np.sqrt(np.mean(loop ** 2))
gain = 10 ** (float(sys.argv[3]) / 20) / rms
loop *= gain
# soft limiter: untouched below −6 dBFS, eased towards −1 dBFS above (only the odd loud drip)
k, c = 0.5, 0.89
a = np.abs(loop)
over = a > k
touched = float(over.mean())
loop[over] = np.sign(loop[over]) * (k + (c - k) * np.tanh((a[over] - k) / (c - k)))
print(f"limited {touched * 100:.4f} % of samples; ", end="")
print(f"{sys.argv[2]}: gain {20 * np.log10(gain):+.1f} dB, peak {20 * np.log10(np.abs(loop).max()):.1f} dBFS")
sf.write(sys.argv[2], loop, sr, subtype='PCM_24')
