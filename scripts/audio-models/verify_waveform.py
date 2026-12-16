#!/usr/bin/env python3
"""Replay the held-out PCM through the exact Swift temporal repair in the app."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

import numpy as np

from train_waveform import RATES, ROOT, pair

REPLAY = """
import Foundation

guard let rate = Double(CommandLine.arguments[1]) else { fatalError("Invalid sample rate") }
let input = FileHandle.standardInput.readDataToEndOfFile()
var stereo = input.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
var dsp = AACWaveformRepair(rate: rate, stereo: true)
for i in stride(from: 0, to: stereo.count, by: 2) {
    let residual = dsp.run(stereo[i], stereo[i + 1], enabled: true, strength: 1)
    stereo[i] += residual[0]
    stereo[i + 1] += residual[1]
}
FileHandle.standardOutput.write(stereo.withUnsafeBytes { Data($0) })
"""


def verify(swiftc):
    core = ROOT / "ChaiMusicCore/Sources/ChaiMusicCore/Playback"
    results = []
    with tempfile.TemporaryDirectory() as tmp:
        temporary = Path(tmp)
        main = temporary / "main.swift"
        main.write_text(REPLAY)
        replay = temporary / "replay"
        subprocess.run([swiftc, "-O", "-module-cache-path", str(temporary / "modules"),
                        str(core / "AACWaveformRepair.swift"), str(core / "AACWaveformWeights.swift"),
                        str(main), "-o", str(replay)], check=True)
        for rate in RATES:
            rows = []
            for seed in range(100, 112):
                original, decoded, bitrate = pair(seed, rate)
                output = subprocess.check_output([str(replay), str(rate)], input=decoded.tobytes())
                restored = np.frombuffer(output, dtype="<f4").reshape(-1, 2)
                if restored.shape != decoded.shape or not np.isfinite(restored).all():
                    raise ValueError(f"Invalid Swift PCM at {rate} Hz, fixture {seed}")
                if np.max(np.abs(restored - decoded)) >= 0.025001:
                    raise ValueError(f"Residual exceeded the sample bound at {rate} Hz, fixture {seed}")
                rows.append(dict(seed=seed, bitrate=bitrate,
                                 decoded_mse=float(np.mean((original - decoded) ** 2)),
                                 restored_mse=float(np.mean((original - restored) ** 2))))
            before = sum(c["decoded_mse"] for c in rows)
            after = sum(c["restored_mse"] for c in rows)
            if after >= before:
                raise ValueError(f"Holdout regression at {rate} Hz")
            results.append(dict(rate=rate, mse_reduction=1 - after / before,
                                improved_tracks=sum(c["decoded_mse"] > c["restored_mse"] for c in rows),
                                cases=rows))
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--swiftc", default=os.environ.get("SWIFTC", "swiftc"))
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    observations = verify(args.swiftc)
    for item in observations:
        print(f'{item["rate"]} Hz: MSE reduction {item["mse_reduction"]:.4%}; '
              f'{item["improved_tracks"]}/{len(item["cases"])} holdout tracks improved')
    if args.output:
        args.output.write_text(json.dumps(observations, indent=2) + "\n")
