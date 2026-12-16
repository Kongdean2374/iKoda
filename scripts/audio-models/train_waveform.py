#!/usr/bin/env python3
"""Train the on-device causal temporal residual from original procedural music."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from numpy.lib.stride_tricks import sliding_window_view
from scipy.signal import correlate, correlation_lags

ROOT = Path(__file__).resolve().parents[2]
RATES = (44100, 48000, 96000)
BITRATES = (48000, 64000, 96000, 128000)
WIDTH = 8
HIDDEN = 4


def compose(seed, rate):
    """Original chord, bass, lead and percussion arrangements in six styles."""
    rng = np.random.default_rng(seed)
    length = rate * 2
    audio = np.zeros((length, 2), dtype=np.float64)
    style = seed % 6
    beat = 60 / (75 + 14 * style + rng.integers(0, 14))
    root = int(rng.integers(39, 53))

    def add(start, duration, gain, pan, note=None, harmonics=1, decay=0.0, kick=False):
        start = int(start * rate)
        n = min(length - start, int(duration * rate))
        if n <= 0:
            return
        t = np.arange(n) / rate
        env = np.minimum(1, t / .003) * np.minimum(1, (duration - t) / .025)
        if kick:
            phase = 2 * np.pi * (48 * t + 3.3 * (1 - np.exp(-55 * t)))
            voice = np.sin(phase)
        elif note is None:
            noise = rng.standard_normal(n)
            voice = (noise - np.r_[0, noise[:-1]] * (0.45 + .08 * style)) / 2
        else:
            f = 440 * 2 ** ((note - 69) / 12)
            phase = 2 * np.pi * f * t
            voice = np.zeros(n)
            for h in range(1, harmonics + 1):
                voice += (rng.uniform(.75, 1.25) / h ** (0.72 + .12 * style)) * np.sin(h * phase + rng.uniform(-.7, .7))
        audio[start:start + n] += (env * np.exp(-decay * t) * voice * gain)[:, None] * np.sqrt([(1 - pan) / 2, (1 + pan) / 2])

    for bar, offset in enumerate((0, int(rng.choice((-2, 5, 7))))):
        start = bar * 2 * beat
        for i, chord in enumerate((0, 3 if style % 2 else 4, 7, 12)):
            add(start + i * .014, 2 * beat, .095, (i - 1.5) * .38, root + offset + chord, 3 + style, 1.6 - style * .2)
        for step in range(4):
            t = start + step * beat / 2
            add(t, .44 * beat, .17, 0, root - 12 + offset + (7 if step == 3 else 0), 3 + style, 4)
            add(t + .02, .39 * beat, .11 + style * .016, rng.uniform(-.58, .58),
                root + 12 + offset + int(rng.choice((0, 2, 4, 7, 9, 12))), 4 + style, 3 + style)
            add(t, .10, .04 + style * .008, (-1) ** step * .45, decay=39)
            if step % 2 == 0:
                add(t, .22, .23 + style * .018, 0, decay=17, kick=True)
            if step == 2:
                add(t, .19, .11, .15, decay=20)
    return np.asarray(audio * (.76 / max(.76, np.max(np.abs(audio)))), dtype="<f4")


def pair(seed, rate):
    reference = compose(seed, rate)
    bitrate = BITRATES[(seed // 6 + seed % 6) % len(BITRATES)]
    with tempfile.TemporaryDirectory() as tmp:
        path = str(Path(tmp) / "track.m4a")
        subprocess.run(["ffmpeg", "-v", "error", "-f", "f32le", "-ar", str(rate),
                        "-ac", "2", "-i", "pipe:0", "-c:a", "aac", "-b:a", str(bitrate), path],
                       input=reference.tobytes(), check=True)
        pcm = subprocess.check_output(["ffmpeg", "-v", "error", "-i", path, "-f", "f32le", "pipe:1"])
    decoded = np.frombuffer(pcm, dtype="<f4").reshape(-1, 2)
    if min(len(reference), len(decoded)) != len(reference):
        raise ValueError("Decoded length is shorter than the reference")
    decoded = decoded[:len(reference)]
    mono = reference.mean(axis=1)
    lag = correlation_lags(len(mono), len(mono))[np.argmax(correlate(mono, decoded.mean(axis=1), method="fft"))]
    # M4A edit lists remove AAC priming. Lossy phase changes can move the
    # cross-correlation maximum by a sample without a transport delay.
    if abs(lag) > 2:
        raise ValueError(f"M4A priming compensation mismatch: {lag} samples")
    return reference, decoded, bitrate


def features(x):
    w = sliding_window_view(x.T, WIDTH + 1, axis=1)
    return w[..., -1:] - w[..., -2::-1]


def activation(z):
    return z / (1 + np.abs(z))


def model(x, parameters):
    linear, kernels, readout = parameters
    return x @ linear + activation(x @ kernels) @ readout


def fit(rate):
    rng = np.random.default_rng(rate)
    pairs = []
    for seed in range(24):
        ref, dec, _ = pair(seed, rate)
        stride = 17 + seed % 4
        offset = seed % stride
        x = features(dec)[:, offset::stride].reshape(-1, WIDTH)
        e = (ref - dec)[WIDTH + offset::stride].T.reshape(-1)
        pairs.append((x, e))
    x = np.concatenate([p[0] for p in pairs])
    e = np.concatenate([p[1] for p in pairs])
    gram = x.T @ x
    linear = np.linalg.solve(gram + np.eye(WIDTH) * np.trace(gram) * .001, x.T @ e).astype("f4")
    kernels = rng.normal(0, 1.5, (WIDTH, HIDDEN)).astype("f4")
    readout = np.zeros(HIDDEN, dtype="f4")
    params = [linear, kernels, readout]
    m = [np.zeros_like(p) for p in params]
    v = [np.zeros_like(p) for p in params]
    steps = 0
    for epoch in range(18):
        order = rng.permutation(len(x))
        for start in range(0, len(order), 4096):
            idx = order[start:start + 4096]
            chunk, target = x[idx], e[idx]
            z = chunk @ kernels
            hidden = activation(z)
            err = (chunk @ linear + hidden @ readout - target) / len(chunk)
            gradients = (chunk.T @ err, chunk.T @ ((err[:, None] * readout) / (1 + np.abs(z)) ** 2), hidden.T @ err)
            steps += 1
            for p, g, first, second, lr in zip(params, gradients, m, v, (.0015, .02, .0015)):
                first[:] = .9 * first + .1 * g
                second[:] = .999 * second + .001 * g * g
                p -= lr * (0.985 ** epoch) * (first / (1 - .9 ** steps)) / (np.sqrt(second / (1 - .999 ** steps)) + 1e-7)
    linear *= .75
    readout *= .75
    return params


def signal_metrics(reference, decoded, restored, rate):
    def rms(x):
        return float(np.sqrt(np.mean(x.astype("f8") ** 2)))

    def spectral_error(x):
        blocks = x[:len(x) // 1024 * 1024].reshape(-1, 1024, 2)
        return 20 * np.log10(np.maximum(1e-5, np.abs(np.fft.rfft(blocks * np.hanning(1024)[None, :, None], axis=1)) / 512))

    def metrics(x):
        error = x - reference
        mask = np.zeros(len(reference), dtype=bool)
        for idx in np.argpartition(np.max(np.abs(np.diff(reference, axis=0)), axis=1), -12)[-12:]:
            mask[max(0, idx - rate // 200):idx + rate // 100] = True
        return dict(mse=rms(error) ** 2, spectral_mae_db=float(np.mean(np.abs(spectral_error(x) - spectral_error(reference)))),
                    transient_mse=rms(error[mask]) ** 2, peak=float(np.abs(x).max()), rms=rms(x))
    return dict(reference=metrics(reference), decoded=metrics(decoded), restored=metrics(restored))


def evaluate(rate, parameters):
    cases = []
    for seed in range(100, 112):
        ref, dec, bitrate = pair(seed, rate)
        correction = np.clip(model(features(dec), parameters), -.025, .025).T
        restored = dec.copy()
        restored[WIDTH:] += correction
        cases.append(dict(seed=seed, bitrate=bitrate, **signal_metrics(ref, dec, restored, rate)))
    baseline = sum(c["decoded"]["mse"] for c in cases)
    result = sum(c["restored"]["mse"] for c in cases)
    return dict(rate=rate, training_tracks=24, held_out_tracks=len(cases), mse_reduction=1 - result / baseline, cases=cases)


def write_swift(parameters, path):
    lines = ["// Generated by scripts/audio-models/train_waveform.py from original AAC pairs.",
             "enum AACWaveformWeights {", '    static let version = "aac-temporal-residual-v2"']
    for rate, (linear, kernels, readout) in parameters.items():
        def simd(row):
            return f"SIMD{len(row)}<Float>(" + ", ".join(f"{v:.9g}" for v in row) + ")"
        lines.append(f"    static let rate{rate} = AACWaveformRepair.Network(")
        lines.append(f"        linear: {simd(linear)},")
        for i in range(HIDDEN):
            lines.append(f"        kernel{i}: {simd(kernels[:, i])},")
        lines.append(f"        readout: {simd(readout)})")
    path.write_text("\n".join(lines + ["}", ""]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metrics", type=Path, default=Path(__file__).with_name("waveform-metrics.json"))
    parser.add_argument("--weights", type=Path, default=ROOT / "ChaiMusicCore/Sources/ChaiMusicCore/Playback/AACWaveformWeights.swift")
    args = parser.parse_args()
    parameters = {r: fit(r) for r in RATES}
    report = [evaluate(rate, weights) for rate, weights in parameters.items()]
    if any(rate["mse_reduction"] <= 0 for rate in report):
        raise RuntimeError([r["mse_reduction"] for r in report])
    write_swift(parameters, args.weights)
    args.metrics.write_text(json.dumps(report, indent=2) + "\n")
    for item in report:
        print(item["rate"], f'MSE reduction {item["mse_reduction"]:.4%}')
