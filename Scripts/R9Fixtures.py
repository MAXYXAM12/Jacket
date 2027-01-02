"""Subset of the Jacket Next Lab R9 synthetic test generator. Only six held-out cases. GPL-3.0-or-later."""
import numpy as np
from scipy.signal import butter,sosfilt
SR=48000
def gains(pan):
    """Equal-power gain vectors. -1 is hard left, +1 hard right."""
    t = (np.asarray(pan) + 1.0) * (np.pi / 4.0)
    return np.stack([np.cos(t), np.sin(t)], axis=-1).astype(np.float32)

def ratio(a, b):
    return float(np.linalg.norm(a) / max(1.0e-15, np.linalg.norm(b)))

def gen(c, seed, duration=3.2):
    assert c in ("same_turn","same_band","turn","cross")
    rng = np.random.default_rng(seed)
    n = int(duration * SR)
    t = np.arange(n) / n
    slope = np.clip((t - rng.uniform(0.42, 0.58)) * rng.uniform(2.4, 3.1), -1, 1)
    center = rng.uniform(-0.11, 0.11)
    p = slope * rng.uniform(0.55, 0.84)
    if c in ("turn", "same_turn", "voice_turn"):
        p = -abs(p)
    pans = [center + p, center - p * rng.uniform(0.85, 1.03)]
    pans = np.array(pans).T.clip(-0.99, 0.99)
    k = len(pans.T)
    ids = rng.permutation(k)
    def noise(lo, hi):
        v = sosfilt(
            butter(5, [lo, hi], fs=SR, btype="bandpass", output="sos"),
            rng.normal(size=n),
        )
        return v / v.std()

    stems = []
    for i, j in enumerate(ids):
        e = np.interp(t, np.linspace(0, 1, 14), rng.uniform(0.4, 1, 14))
        if c in ("same_band", "same_turn"):
            v = noise(200, 6000)
        else:
            # Two disconnected bands per source with separately changing energy.
            bands = np.linspace(280, 8700, 2 * k + 1)

            def band(b):
                return noise(
                    bands[b] + rng.uniform(0, 140),
                    bands[b + 1] - rng.uniform(0, 140),
                )

            a = np.interp(t, np.linspace(0, 1, 11), rng.uniform(0.05, 0.95, 11))
            a = 0.24 + 0.52 * a
            v = band(j) * a + band(2 * k - 1 - j) * (1 - a)
        v *= e
        stems.append(
            (
                v[:, None] * gains(pans[:, i]) * rng.uniform(0.028, 0.047) / v.std()
            ).astype("f")
        )
    d = sum(stems)
    bg = rng.normal(size=d.shape)
    return (d + bg * rng.uniform(0.09, 0.22) / ratio(bg, d)).astype("f"), pans, stems

def sample(case, seed):
    if case.startswith("drift"):
        turn = case.endswith("turn")
        x, p, s = gen("same_turn" if turn else "same_band", seed, 3.85)
        r = np.random.default_rng(seed + 904)
        t = np.arange(len(x)) / len(x)
        drift = r.uniform(0.08, 0.17) * np.sin(r.uniform(4, 8) * t + r.uniform(-3, 3))
        pos = (p + drift[:, None]).clip(-1, 1)
        stems = [
            (a * gains(p[:, i])).sum(1, keepdims=True) * gains(pos[:, i])
            for i, a in enumerate(s)
        ]
        return x - sum(s) + sum(stems), pos, stems
    return gen(case, seed)

if __name__ == "__main__":
    import json
    import sys
    from pathlib import Path

    directory = Path(sys.argv[1])
    directory.mkdir(exist_ok=True)
    cases = json.loads(Path(__file__).with_name("R9Reference.json").read_text())
    for row in cases:
        x, pan, stems = sample(row["name"], row["seed"])
        x.astype("<f4").tofile(directory / f"{row['name']}-{row['seed']}.pcm")
        # Separate file for the independent scorer. Never passed to analyze().
        with (directory / f"{row['name']}-{row['seed']}.truth").open("wb") as reference:
            for stem in stems:
                stem.astype("<f4").tofile(reference)
            pan[::2560].astype("<f4").tofile(reference)
