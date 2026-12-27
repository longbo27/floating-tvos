#!/usr/bin/env python3
"""Rebuild ProjectionWeights.swift with Python 3 and NumPy (tested with 2.3.5).

Only analytic, procedural grayscale fields are used. A 24x24 lattice spans 4x4 LR
pixels, with sample spacing 1/6 LR pixel. The central 12x12 region represents the
same area as both 2x2 LR pixels and 3x3 HR pixels. LR and HR values integrate the
same field with different box apertures. No images, network or pretrained weights.
"""
import os
from pathlib import Path

for setting in ("VECLIB_MAXIMUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS"):
    os.environ[setting] = "1"

import numpy as np


def scene(rng, kind, n):
    """Continuous edges, line pairs, corners and texture at random angles/phases."""
    def draw(a, b):
        return rng.uniform(a, b, (n, 1, 1)).astype("f")

    axis = (np.arange(24, dtype="f") + 0.5) / 6 - 2
    theta = draw(0, 2 * np.pi)
    x = np.cos(theta) * axis - np.sin(theta) * axis[:, None]
    y = np.sin(theta) * axis + np.cos(theta) * axis[:, None]
    width = np.exp(draw(np.log(0.055), np.log(0.86)))
    u = x - draw(-1.35, 1.35)
    v = y - draw(-1.35, 1.35)

    def edge(distance):
        return 0.5 + 0.5 * np.tanh(distance / width)

    if kind < 2:
        field = edge(u + draw(-0.22, 0.22) * y * y)
    elif kind < 4:
        half = draw(0.18, 1.07)
        field = edge(u + half) - edge(u - half)
    elif kind == 4:
        field = edge(u) * edge(v)
    elif kind == 5:
        field = edge(draw(0.32, 1.6) - np.sqrt(u * u + v * v))
    elif kind == 6:
        field = 0.5 + 0.5 * np.sin(x * draw(0.4, 2.7) + draw(0, 2 * np.pi))
    elif kind == 7:
        field = 0.5 + 0.5 * np.sin(u * draw(0.4, 2.2)) * np.cos(v * draw(0.4, 2.2))
    elif kind == 8:  # The following shapes are reserved for a separate stress test.
        field = edge(u + 0.28 * np.sin(1.95 * v))
    elif kind == 9:
        field = 0.5 + 0.5 * np.cos(1.65 * np.sqrt(u * u + v * v) + draw(0, 6.28))
    elif kind == 10:
        field = 0.5 + 2 * (edge(u) - 0.5) * (edge(v) - 0.5)
    else:
        field = edge(draw(0.35, 1.3) - np.maximum(np.abs(u), np.abs(v)))

    field = draw(0.23, 0.77) + draw(0.12, 0.96) * (field - 0.5)
    field += draw(-0.065, 0.065) * np.sin(v * draw(0.6, 2.9) + draw(0, 6.28))
    field += draw(-0.055, 0.055) * x
    np.clip(field, 0, 1, out=field)
    low = field.reshape(n, 4, 6, 4, 6).mean(axis=(2, 4))
    high = field[:, 6:18, 6:18].reshape(n, 3, 4, 3, 4).mean(axis=(2, 4))
    # Mild uncorrelated luma noise on the decoded LR side discourages noise amplification.
    low += draw(0, 1.6 / 219) * rng.standard_normal(low.shape, dtype="f")
    low = np.rint(219 * np.clip(low, 0, 1)) / 219
    return low, high


def dataset(seed, groups, stress=False):
    rng = np.random.default_rng(seed)
    batches = [scene(rng, 8 + group % 4 if stress else group % 8, 1024) for group in range(groups)]
    low, high = (np.concatenate(arrays) for arrays in zip(*batches))
    # LR coordinates relative to the 2x2 block are -1/6, 1/2 and 7/6.
    taps = np.array([[1, 5, 0, 0], [0, 3, 3, 0], [0, 0, 5, 1]], dtype="f") / 6
    baseline = taps @ low @ taps.T
    inputs = low - low[:, 1:3, 1:3].mean(axis=(1, 2), keepdims=True)
    cells = np.lib.stride_tricks.sliding_window_view(low, (2, 2), axis=(1, 2))
    lower = cells.min(axis=(-1, -2)) - baseline
    upper = cells.max(axis=(-1, -2)) - baseline
    return tuple(a.reshape(len(low), -1) for a in (inputs, high - baseline, lower, upper, baseline))


def train():
    rng = np.random.default_rng(317)
    x, target, lower, upper, _ = dataset(7163, 96)
    # Matrix rows match the dot products in the GPU kernel. No biases or input scaling.
    w1 = rng.normal(0, 0.18, (24, 16)).astype("f")
    w2 = rng.normal(0, 0.015, (9, 24)).astype("f")
    adam = [(np.zeros_like(w), np.zeros_like(w)) for w in (w1, w2)]
    steps = 6000
    for step in range(1, steps + 1):
        indices = rng.integers(len(x), size=512)
        batch = x[indices]
        hidden = np.maximum(0, batch @ w1.T)
        residual = hidden @ w2.T
        # Restore conservatively. Add a squared penalty for ringing beyond the local
        # bilinear support, allowing two 8-bit video-range code values of headroom.
        excess = residual - np.clip(residual, lower[indices] - 2 / 219, upper[indices] + 2 / 219)
        delta = (residual - 0.88 * target[indices] + 1.25 * excess) / len(batch)
        g1 = ((delta @ w2) * (hidden > 0)).T @ batch
        g2 = delta.T @ hidden
        rate = 0.00008 + 0.0035 * (1 + np.cos(np.pi * step / steps))
        rate *= np.sqrt(1 - 0.999 ** step) / (1 - 0.9 ** step)
        for w, g, (m, v) in zip((w1, w2), (g1, g2), adam):
            m *= 0.9
            m += 0.1 * g
            v *= 0.999
            v += 0.001 * g * g
            w -= rate * m / (np.sqrt(v) + 1e-8)
    return w1, w2


def evaluate(w1, w2, seed, groups, stress=False):
    x, target, lower, upper, baseline = dataset(seed, groups, stress)
    residual = np.maximum(0, x @ w1.T) @ w2.T
    baseline_mse = np.mean(target ** 2, dtype="d")
    model_mse = np.mean((target - residual) ** 2, dtype="d")
    overshoot = np.abs(residual - np.clip(residual, lower, upper)) * 219
    print(f"{'unseen shapes' if stress else 'holdout'} patches={len(x)} pixels={target.size} "
          f"bilinearMSE={baseline_mse:.9f} "
          f"modelMSE={model_mse:.9f} reduction={100 * (1 - model_mse / baseline_mse):.2f}%")
    print(f"outside 2x2 support by >2 codes={100 * np.mean(overshoot > 2):.3f}% "
          f"p99.9={np.percentile(overshoot, 99.9):.3f} codes max={overshoot.max():.3f}")

    # Approximate ProjectionScaler's bounded GPU path, with half-quantized weights,
    # float32 accumulation and 8-bit output. Not a bit-exact emulation of Metal.
    # Demeaning and zero biases make the network homogeneous. To run the R8Unorm
    # clamps in [0,1] video luma, rescale their constants from 255 to 219 levels.
    hidden = np.maximum(0, x @ w1.astype("e").astype("f").T)
    limit = 0.045 * 255 / 219
    headroom = 0.0078 * 255 / 219
    correction = np.clip(hidden @ w2.astype("e").astype("f").T, -limit, limit)
    bounded = baseline + np.clip(correction, lower - headroom, upper + headroom)
    reference = target + baseline
    baseline8 = np.rint(baseline * 219) / 219
    result8 = np.rint(np.clip(bounded, 0, 1) * 219) / 219
    mse_b = np.mean((reference - baseline8) ** 2, dtype="d")
    mse_e = np.mean((reference - result8) ** 2, dtype="d")
    deviation = result8 - baseline
    peak = np.max(np.abs(deviation - np.clip(deviation, lower, upper))) * 219
    print(f"bounded CPU estimate: bilinear8MSE={mse_b:.9f} model8MSE={mse_e:.9f} "
          f"reduction={100 * (1 - mse_e / mse_b):.2f}% maxOvershoot={peak:.2f} codes")
    if not (0 < model_mse < baseline_mse and 0 < mse_e < mse_b and peak < 2.01):
        raise RuntimeError("Refusing to export a non-improving model")


def export(w1, w2):
    path = Path(__file__).resolve().parents[1] / "App/Playback/ProjectionWeights.swift"
    lines = ["// Generated by Tools/TrainProjection.py using only synthetic grayscale fields.",
             "// Each row is one neuron's weights. Subtract the central 2×2 mean before inference.",
             "enum ProjectionWeights {"]
    for name, weights in (("hidden", w1), ("output", w2)):
        lines.append(f"    static let {name}: [Float] = [")
        for row in weights:
            lines.append("        " + ", ".join(f"{w:.9g}" for w in row) + ",")
        lines.append("    ]")
    lines.append("}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    model = train()
    evaluate(*model, seed=94181, groups=16)
    evaluate(*model, seed=53867, groups=8, stress=True)
    export(*model)
