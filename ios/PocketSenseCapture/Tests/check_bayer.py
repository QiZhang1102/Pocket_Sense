"""Optional macOS DNG integration test. Needs NumPy, tifffile and Swift."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

import numpy as np
from tifffile import imwrite


def render_bayer_files(directory):
    # An approximate XYZ-to-linear-sRGB sensor matrix, stored as TIFF SRATIONALs.
    matrix = [3240, -1537, -498, -969, 1876, 42, 56, -204, 1057]
    coefficients = tuple(n for value in matrix for n in (value, 1000))
    tags = [
        (254, "I", 1, 0), (271, "s", 0, "PocketSense"), (272, "s", 0, "Synthetic Bayer"),
        (274, "H", 1, 1), (33421, "H", 2, (2, 2)), (33422, "B", 4, (0, 1, 1, 2)),
        (50706, "B", 4, (1, 4, 0, 0)), (50707, "B", 4, (1, 1, 0, 0)),
        (50708, "s", 0, "PocketSense Simulated Sensor"),
        (50710, "B", 3, (0, 1, 2)), (50711, "H", 1, 1),
        (50713, "H", 2, (1, 1)), (50714, "H", 1, 64), (50717, "I", 1, 4095),
        (50718, "2I", 2, (1, 1, 1, 1)), (50719, "I", 2, (0, 0)), (50720, "I", 2, (1024, 768)),
        (50721, "2i", 9, coefficients), (50722, "2i", 9, coefficients),
        (50728, "2I", 3, (1, 1, 1, 1, 1, 1)),
        (50778, "H", 1, 21), (50779, "H", 1, 17), (50829, "I", 4, (0, 0, 768, 1024)),
    ]
    y, x = np.indices((768, 1024))
    mosaic = y % 2 + x % 2  # RGGB
    patches = np.empty((768, 1024, 3))
    patches[:] = (0.10, 0.12, 0.11)
    patches[130:636, 124:910] = (0.035, 0.031, 0.022)
    patches[140:594, 140:290] = (0.17, 0.15, 0.11)
    patches[164:520, 655:836] = (0.045, 0.070, 0.18)
    lights = {"cool": (.18, .24, .32), "warm": (.7, .5, .3), "bright": (1.4, 1, .6)}
    rng = np.random.default_rng(9239)
    for light, ambient in lights.items():
        exposure = .5 if light == "bright" else 1
        # Measured times 0, 0.3 and 1 correspond to this small linear drift.
        for phase, ramp in [("before", .994), ("torch", 1), ("after", 1.014)]:
            illumination = np.array(ambient) * ramp + int(phase == "torch")
            signal = (patches * illumination)[y, x, mosaic] * exposure * (4095 - 64)
            counts = np.rint(np.clip(64 + signal + rng.normal(0, 1.5, signal.shape), 0, 4095))
            imwrite(directory / f"{light}-{phase}.dng", counts.astype("uint16"),
                    photometric=32803, metadata=None, extratags=[(*t, False) for t in tags])


if __name__ == "__main__":
    base = Path(__file__).resolve().parent.parent
    sources = [base / "App" / (name + ".swift") for name in
               ["CameraModels", "ObjectColorReading", "ObjectColorEstimator"]]
    with TemporaryDirectory() as tmp:
        folder = Path(tmp)
        render_bayer_files(folder)
        exe = folder / "check"
        run(["swiftc", "-O", "-swift-version", "5", "-module-cache-path", folder / "modules",
             *sources, base / "Tests/BayerChecks.swift", "-o", exe], check=True)
        run([exe, folder], check=True)
