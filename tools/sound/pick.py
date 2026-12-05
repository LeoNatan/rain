# pick.py <features.npy>  (from scan.py)
# Picks the steadiest 63 s (a 60 s loop + 3 s of crossfade) near the recording's typical sound:
# least change in level and in spectral shape, closest to the recording's median level and shape,
# and no transient (a 10 ms burst) well above the usual. Skips the first and last 5 minutes.
import sys, numpy as np
a = np.maximum(np.load(sys.argv[1]), 1e-9); L = 63
rms, pk = np.log(a[:, 0]), np.log(a[:, 1] / a[:, 0])
tilt = np.log(a[:, 2:5] / a[:, 2:5].sum(1, keepdims=True))     # spectral shape
med_r, med_t, med_p = np.median(rms), np.median(tilt, 0), np.median(pk)
n = len(a); best = []
for s in range(300, n - L - 300):
    w = slice(s, s + L)
    score = (np.std(rms[w]) * 3 + np.std(tilt[w], 0).sum()
             + abs(rms[w].mean() - med_r) * 2 + np.abs(tilt[w].mean(0) - med_t).sum()
             + max(pk[w].max() - med_p - 0.35, 0) * 6)               # no transients
    best.append((score, s))
best.sort()
for sc, s in best[:5]:
    w = slice(s, s + L)
    print(f"{sys.argv[1]}: start {s // 3600}:{s % 3600 // 60:02d}:{s % 60:02d} ({s} s) score {sc:.3f} "
          f"level {20 * np.log10(np.exp(rms[w].mean())):.1f} dBFS (median {20 * np.log10(np.exp(med_r)):.1f}), "
          f"peak/rms max {np.exp(pk[w].max()):.2f} (median {np.exp(med_p):.2f})")
